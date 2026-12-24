#!/usr/bin/env bash
set -euo pipefail

PROJECT_ROOT=$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)
TEST_ROOT=$(mktemp -d)

cleanup() {
  rm -rf -- "$TEST_ROOT"
}
trap cleanup EXIT

FAKE_CERTBOT="$TEST_ROOT/fake-certbot"
printf '%s\n' \
  '#!/usr/bin/env bash' \
  'set -euo pipefail' \
  'if [[ "${FAKE_CERTBOT_RUN_AUTH_HOOK:-false}" == "true" ]]; then' \
  '  auth_output=$(CERTBOT_DOMAIN=registry.example.test CERTBOT_VALIDATION=test "$TEST_PROJECT_ROOT/hooks/auth.sh" 2>&1)' \
  '  printf "%s\n" "$auth_output"' \
  'fi' \
  'if [[ "${FAKE_CERTBOT_RUN_DEPLOY_HOOK:-false}" == "true" ]]; then' \
  '  "$TEST_PROJECT_ROOT/hooks/deploy.sh"' \
  'fi' \
  'exit "${FAKE_CERTBOT_EXIT_CODE:-0}"' > "$FAKE_CERTBOT"
chmod +x "$FAKE_CERTBOT"
touch "$TEST_ROOT/oci_api_key.pem"
mkdir -p "$TEST_ROOT/source"
printf '%s\n' certificate > "$TEST_ROOT/source/fullchain.pem"
printf '%s\n' private-key > "$TEST_ROOT/source/privkey.pem"

run_entrypoint() {
  CERT_DOMAINS=registry.example.test \
  CERTBOT_EMAIL=admin@example.test \
  OCI_AUTH_USER=user \
  OCI_AUTH_TENANCY=tenancy \
  OCI_AUTH_FINGERPRINT=fingerprint \
  OCI_AUTH_REGION=eu-frankfurt-1 \
  OCI_AUTH_COMPARTMENT=compartment \
  OCI_AUTH_KEY_FILE="$TEST_ROOT/oci_api_key.pem" \
  CERTBOT_CONFIG_DIR="$TEST_ROOT/etc" \
  CERTBOT_WORK_DIR="$TEST_ROOT/work" \
  CERTBOT_LOG_DIR="$TEST_ROOT/log" \
  CERT_EXPORT_PATH="$TEST_ROOT/export" \
  CERTBOT_FULLCHAIN_PATH="$TEST_ROOT/source/fullchain.pem" \
  CERTBOT_PRIVKEY_PATH="$TEST_ROOT/source/privkey.pem" \
  TEST_PROJECT_ROOT="$PROJECT_ROOT" \
  CERTBOT_BIN="$FAKE_CERTBOT" \
  "$PROJECT_ROOT/entrypoint.sh"
}

mkdir -p "$TEST_ROOT/export"
DRY_RUN_OUTPUT=$(CERTBOT_DRY_RUN=true CERT_EXPORT_ENABLED=true run_entrypoint 2>&1)
[[ "$DRY_RUN_OUTPUT" == *"Certbot dry-run completed successfully; no staging certificate was stored."* ]]
[[ "$DRY_RUN_OUTPUT" == *"No certificate export was performed in this run."* ]]
[[ "$DRY_RUN_OUTPUT" != *"Certificate material is available"* ]]
[[ "$DRY_RUN_OUTPUT" != *"Deploy hook exported"* ]]
[[ "$DRY_RUN_OUTPUT" == *"[run] Completed successfully in"* ]]

REAL_RUN_OUTPUT=$(CERTBOT_DRY_RUN=false CERT_EXPORT_ENABLED=true run_entrypoint 2>&1)
[[ "$REAL_RUN_OUTPUT" == *"no certificate files are present"* ]]
[[ "$REAL_RUN_OUTPUT" == *"No certificate export was performed in this run."* ]]
[[ "$REAL_RUN_OUTPUT" != *"Certificate material is available"* ]]
[[ "$REAL_RUN_OUTPUT" != *"Deploy hook exported"* ]]

DEPLOY_DRY_RUN_OUTPUT=$( \
  CERTBOT_DRY_RUN=true \
  CERTBOT_RUN_DEPLOY_HOOKS=true \
  CERT_EXPORT_ENABLED=true \
  FAKE_CERTBOT_RUN_DEPLOY_HOOK=true \
  run_entrypoint 2>&1
)
[[ "$DEPLOY_DRY_RUN_OUTPUT" == *"Certbot dry-run completed successfully; no staging certificate was stored."* ]]
[[ "$DEPLOY_DRY_RUN_OUTPUT" == *"Deploy hook exported certificate files"* ]]
[[ -f "$TEST_ROOT/export/public.crt" ]]
[[ -f "$TEST_ROOT/export/private.key" ]]
[[ -f "$TEST_ROOT/export/.oci-dns-certbot-deployed" ]]

set +e
FAILURE_OUTPUT=$(FAKE_CERTBOT_EXIT_CODE=7 run_entrypoint 2>&1)
FAILURE_CODE=$?
set -e
[[ "$FAILURE_CODE" -eq 7 ]]
[[ "$FAILURE_OUTPUT" == *"[run] FAILED after"* ]]
[[ "$FAILURE_OUTPUT" == *"Certbot exit code 7"* ]]
[[ "$FAILURE_OUTPUT" != *"Completed successfully"* ]]
[[ -z "$(find "$TEST_ROOT/work" -name '.oci-dns-certbot-deploy-*' -print)" ]]

# Exercise a real auth hook with a fake OCI CLI and shortened propagation wait.
mkdir -p "$TEST_ROOT/bin"
printf '%s\n' '#!/usr/bin/env bash' 'echo "RESULT ------ True"' > "$TEST_ROOT/bin/lexicon"
chmod +x "$TEST_ROOT/bin/lexicon"
PROGRESS_OUTPUT=$(
  PATH="$TEST_ROOT/bin:$PATH" \
  CERTBOT_PROGRESS_INTERVAL_SECONDS=1 \
  CERTBOT_MANUAL_PROPAGATION_SECONDS=3 \
  FAKE_CERTBOT_RUN_AUTH_HOOK=true \
  run_entrypoint 2>&1
)
[[ "$PROGRESS_OUTPUT" == *"[progress]"* ]]
[[ "$PROGRESS_OUTPUT" == *"[progress]"*"RESULT ------ True"* ]]
[[ "$PROGRESS_OUTPUT" == *"waiting 3s for propagation"* ]]
[[ "$PROGRESS_OUTPUT" == *"DNS propagation wait finished"* ]]
[[ "$PROGRESS_OUTPUT" == *"[run] Completed successfully in"* ]]
[[ -z "$(find "$TEST_ROOT/work" -name '.oci-dns-certbot-deploy-*' -print)" ]]

printf '%s\n' 'entrypoint message regression tests passed'
