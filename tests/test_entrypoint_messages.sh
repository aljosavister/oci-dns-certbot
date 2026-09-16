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
  'if [[ "${FAKE_CERTBOT_RUN_DEPLOY_HOOK:-false}" == "true" ]]; then' \
  '  "$TEST_PROJECT_ROOT/hooks/deploy.sh"' \
  'fi' \
  'exit 0' > "$FAKE_CERTBOT"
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

printf '%s\n' 'entrypoint message regression tests passed'
