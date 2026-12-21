#!/usr/bin/env bash
set -euo pipefail

: "${CERTBOT_DOMAIN:?CERTBOT_DOMAIN missing}"
: "${CERTBOT_VALIDATION:?CERTBOT_VALIDATION missing}"
LEXICON_CONFIG_DIR=${LEXICON_CONFIG_DIR:-/etc/letsencrypt}
PROPAGATION_SECONDS=${CERTBOT_MANUAL_PROPAGATION_SECONDS:-60}

if [[ ! "$PROPAGATION_SECONDS" =~ ^[0-9]+([.][0-9]+)?$ ]]; then
  echo "[auth] CERTBOT_MANUAL_PROPAGATION_SECONDS must be a non-negative number" >&2
  exit 1
fi

progress() {
  echo "[auth] $*" >&2
  if [[ -n "${CERTBOT_PROGRESS_FILE:-}" ]]; then
    printf '%s\n' "$*" > "$CERTBOT_PROGRESS_FILE"
  fi
}

progress "Creating DNS TXT record for ${CERTBOT_DOMAIN}."
lexicon --config-dir "$LEXICON_CONFIG_DIR" oci create "$CERTBOT_DOMAIN" TXT \
  --name "_acme-challenge.${CERTBOT_DOMAIN}" \
  --content "$CERTBOT_VALIDATION" \
  --ttl "${LEXICON_TTL:-60}"

# Give OCI DNS time to propagate before validation
progress "DNS record created for ${CERTBOT_DOMAIN}; waiting ${PROPAGATION_SECONDS}s for propagation before validation."
sleep "$PROPAGATION_SECONDS"
progress "DNS propagation wait finished for ${CERTBOT_DOMAIN}; awaiting Certbot validation/next challenge."
