#!/usr/bin/env bash
set -euo pipefail

: "${CERTBOT_DOMAIN:?CERTBOT_DOMAIN missing}"
: "${CERTBOT_VALIDATION:?CERTBOT_VALIDATION missing}"
LEXICON_CONFIG_DIR=${LEXICON_CONFIG_DIR:-/etc/letsencrypt}

echo "[cleanup] Removing DNS TXT record for ${CERTBOT_DOMAIN}." >&2
if [[ -n "${CERTBOT_PROGRESS_FILE:-}" ]]; then
  printf 'Removing DNS TXT record for %s.\n' "$CERTBOT_DOMAIN" > "$CERTBOT_PROGRESS_FILE"
fi
lexicon --config-dir "$LEXICON_CONFIG_DIR" oci delete "$CERTBOT_DOMAIN" TXT \
  --name "_acme-challenge.${CERTBOT_DOMAIN}" \
  --content "$CERTBOT_VALIDATION"
if [[ -n "${CERTBOT_PROGRESS_FILE:-}" ]]; then
  printf '%s\n' 'DNS cleanup finished; waiting for Certbot to finish.' > "$CERTBOT_PROGRESS_FILE"
fi
