#!/usr/bin/env bash
set -euo pipefail

# The generated Lexicon configuration contains OCI identifiers and must not be
# readable by other users in the container or on a bind-mounted host directory.
umask 077

# Default directories (override with env vars if needed)
CERTBOT_CONFIG_DIR=${CERTBOT_CONFIG_DIR:-/etc/letsencrypt}
CERTBOT_WORK_DIR=${CERTBOT_WORK_DIR:-/var/lib/letsencrypt}
CERTBOT_LOG_DIR=${CERTBOT_LOG_DIR:-/var/log/letsencrypt}
HOOK_DIR=/opt/certbot/hooks
LEXICON_CONFIG_PATH=${LEXICON_CONFIG_PATH:-${CERTBOT_CONFIG_DIR}/lexicon_oci.yml}
CERT_EXPORT_PATH=${CERT_EXPORT_PATH:-/export}

mkdir -p "$CERTBOT_CONFIG_DIR" "$CERTBOT_WORK_DIR" "$CERTBOT_LOG_DIR"

# deploy.sh writes this run-specific status file only after the exported pair
# and its marker exist.  Do not infer deployment from Certbot's exit status or
# from a marker left by an earlier invocation.
DEPLOY_STATUS_FILE="${CERTBOT_WORK_DIR}/.oci-dns-certbot-deploy-${$}.status"
rm -f -- "$DEPLOY_STATUS_FILE"
export CERTBOT_DEPLOY_STATUS_FILE="$DEPLOY_STATUS_FILE"
PROGRESS_FILE="${DEPLOY_STATUS_FILE}.progress"
export CERTBOT_PROGRESS_FILE="$PROGRESS_FILE"
PROGRESS_PID=

stop_progress() {
  if [[ -n "$PROGRESS_PID" ]]; then
    kill "$PROGRESS_PID" 2>/dev/null || true
    wait "$PROGRESS_PID" 2>/dev/null || true
    PROGRESS_PID=
  fi
}

cleanup_run() {
  stop_progress
  rm -f -- "$DEPLOY_STATUS_FILE" "$PROGRESS_FILE"
}
trap cleanup_run EXIT

if [[ -d "$CERT_EXPORT_PATH" ]]; then
  export CERT_EXPORT_PATH
fi

# Helper for env validation
require_env() {
  local name="$1"
  if [[ -z "${!name:-}" ]]; then
    echo "Environment variable $name is required" >&2
    exit 1
  fi
}

# Parse domains from CERT_DOMAINS (comma/space separated)
require_env CERT_DOMAINS
DOMAIN_INPUT=${CERT_DOMAINS//,/ }
read -r -a DOMAINS <<< "$DOMAIN_INPUT"

if [[ ${#DOMAINS[@]} -eq 0 ]]; then
  echo "CERT_DOMAINS did not contain any valid domains" >&2
  exit 1
fi
PRIMARY_DOMAIN=${CERT_PRIMARY_DOMAIN:-${DOMAINS[0]}}

require_env CERTBOT_EMAIL

# OCI credential templating (unless the user supplied the file themselves)
if [[ ! -f "$LEXICON_CONFIG_PATH" || "${LEXICON_CONFIG_FORCE_OVERWRITE:-false}" == "true" ]]; then
  require_env OCI_AUTH_USER
  require_env OCI_AUTH_TENANCY
  require_env OCI_AUTH_FINGERPRINT
  require_env OCI_AUTH_REGION
  require_env OCI_AUTH_COMPARTMENT
  OCI_AUTH_KEY_FILE=${OCI_AUTH_KEY_FILE:-/secrets/oci_api_key.pem}
  if [[ ! -f "$OCI_AUTH_KEY_FILE" ]]; then
    echo "OCI API key file $OCI_AUTH_KEY_FILE does not exist" >&2
    exit 1
  fi
  cat > "$LEXICON_CONFIG_PATH" <<EOF_CONF
auth_user: ${OCI_AUTH_USER}
auth_tenancy: ${OCI_AUTH_TENANCY}
auth_fingerprint: ${OCI_AUTH_FINGERPRINT}
auth_region: ${OCI_AUTH_REGION}
auth_compartment: ${OCI_AUTH_COMPARTMENT}
auth_key_file: ${OCI_AUTH_KEY_FILE}
ttl: ${LEXICON_TTL:-60}
EOF_CONF
  chmod 0600 "$LEXICON_CONFIG_PATH"
fi

export LEXICON_CONFIG_DIR="$(dirname "$LEXICON_CONFIG_PATH")"
export CERTBOT_MANUAL_PROPAGATION_SECONDS=${CERTBOT_MANUAL_PROPAGATION_SECONDS:-60}

DOMAIN_FLAGS=()
for domain in "${DOMAINS[@]}"; do
  DOMAIN_FLAGS+=("-d" "$domain")
done

CERTBOT_BIN=${CERTBOT_BIN:-certbot}

CMD=("$CERTBOT_BIN" certonly \
  --manual \
  --preferred-challenges dns \
  --manual-auth-hook "$HOOK_DIR/auth.sh" \
  --manual-cleanup-hook "$HOOK_DIR/cleanup.sh" \
  --deploy-hook "$HOOK_DIR/deploy.sh" \
  --agree-tos \
  --non-interactive \
  --keep-until-expiring \
  --config-dir "$CERTBOT_CONFIG_DIR" \
  --work-dir "$CERTBOT_WORK_DIR" \
  --logs-dir "$CERTBOT_LOG_DIR" \
  --cert-name "$PRIMARY_DOMAIN" \
  --email "$CERTBOT_EMAIL"
)

if [[ "${CERTBOT_STAGING:-false}" == "true" ]]; then
  CMD+=(--staging)
fi

if [[ "${CERTBOT_FORCE_RENEWAL:-false}" == "true" ]]; then
  CMD+=(--force-renewal)
fi

if [[ "${CERTBOT_DRY_RUN:-false}" == "true" ]]; then
  CMD+=(--dry-run)
fi

# Certbot deliberately skips deploy hooks during --dry-run unless this flag is
# supplied. Keep it opt-in because the hook copies the active certificate.
if [[ "${CERTBOT_RUN_DEPLOY_HOOKS:-false}" == "true" ]]; then
  CMD+=(--run-deploy-hooks)
fi

if [[ -n "${CERTBOT_EXTRA_ARGS:-}" ]]; then
  # shellcheck disable=SC2206
  EXTRA_ARGS=( ${CERTBOT_EXTRA_ARGS} )
  CMD+=("${EXTRA_ARGS[@]}")
fi

CMD+=("${DOMAIN_FLAGS[@]}")

PROGRESS_INTERVAL=${CERTBOT_PROGRESS_INTERVAL_SECONDS:-30}
if [[ ! "$PROGRESS_INTERVAL" =~ ^[1-9][0-9]*$ ]]; then
  echo "CERTBOT_PROGRESS_INTERVAL_SECONDS must be a positive integer" >&2
  exit 1
fi

report_progress() {
  local timer_pid= phase
  trap 'if [[ -n "$timer_pid" ]]; then kill "$timer_pid" 2>/dev/null || true; fi; exit 0' TERM INT
  while true; do
    sleep "$PROGRESS_INTERVAL" &
    timer_pid=$!
    wait "$timer_pid" || return 0
    timer_pid=
    phase=$(cat "$PROGRESS_FILE" 2>/dev/null) || phase=
    echo "[progress] ${SECONDS}s elapsed: ${phase:-Certbot is running; waiting for its next result.}" >&2
  done
}

SECONDS=0
echo "[run] Starting Certbot for ${DOMAINS[*]}; progress every ${PROGRESS_INTERVAL}s."
printf '%s\n' 'Requesting/checking certificate with Certbot.' > "$PROGRESS_FILE"
report_progress &
PROGRESS_PID=$!
EXIT_CODE=0
"${CMD[@]}" || EXIT_CODE=$?
stop_progress

if [[ $EXIT_CODE -eq 0 ]]; then
  echo ""
  FULLCHAIN_PATH="${CERTBOT_CONFIG_DIR}/live/${PRIMARY_DOMAIN}/fullchain.pem"
  PRIVKEY_PATH="${CERTBOT_CONFIG_DIR}/live/${PRIMARY_DOMAIN}/privkey.pem"

  if [[ "${CERTBOT_DRY_RUN:-false}" == "true" ]]; then
    echo "Certbot dry-run completed successfully; no staging certificate was stored."
  elif [[ -s "$FULLCHAIN_PATH" && -s "$PRIVKEY_PATH" ]]; then
    echo "Certificate material is available inside the container at: ${CERTBOT_CONFIG_DIR}/live/${PRIMARY_DOMAIN}"
    echo "This directory maps to the host path you mounted to ${CERTBOT_CONFIG_DIR}."
  else
    echo "Certbot completed successfully, but no certificate files are present at: ${CERTBOT_CONFIG_DIR}/live/${PRIMARY_DOMAIN}"
  fi

  if [[ -f "$DEPLOY_STATUS_FILE" ]]; then
    PUBLIC_NAME=${CERT_EXPORT_PUBLIC_NAME:-public.crt}
    PRIVATE_NAME=${CERT_EXPORT_PRIVATE_NAME:-private.key}
    echo "Deploy hook exported certificate files to: ${CERT_EXPORT_PATH:-/export}/${PUBLIC_NAME} and ${CERT_EXPORT_PATH:-/export}/${PRIVATE_NAME}"
    echo "Those paths align with the host directory you mounted to ${CERT_EXPORT_PATH:-/export}."
  elif [[ "${CERT_EXPORT_ENABLED:-true}" == "true" ]]; then
    echo "No certificate export was performed in this run."
  fi
  echo "[run] Completed successfully in ${SECONDS}s."
else
  echo "[run] FAILED after ${SECONDS}s (Certbot exit code $EXIT_CODE). Check ${CERTBOT_LOG_DIR}/letsencrypt.log for details." >&2
fi

exit $EXIT_CODE
