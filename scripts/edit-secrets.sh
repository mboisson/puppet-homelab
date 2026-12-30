#!/usr/bin/env bash
set -euo pipefail

# Decrypts keys/private_key.pkcs7.pem.gpg into memory only and opens
# secrets.eyaml (in --config-dir, data/site/, or an explicit target path)
# in Vim via `eyaml edit`, disabling Vim swap, backup, undo, and viminfo files.

REPO_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
CONFIG_DIR="${HOMELAB_CONFIG_DIR:-}"
TARGET=""

while [[ $# -gt 0 ]]; do
  case "$1" in
    --config-dir)
      CONFIG_DIR="$2"
      shift 2
      ;;
    *)
      TARGET="$1"
      shift
      ;;
  esac
done

if [[ -n "${CONFIG_DIR}" ]]; then
  KEY_DIR="${CONFIG_DIR}/keys"
  DEFAULT_TARGET="${CONFIG_DIR}/data/secrets.eyaml"
elif [[ -f "${REPO_DIR}/data/site/secrets.eyaml" ]]; then
  KEY_DIR="${REPO_DIR}/keys"
  DEFAULT_TARGET="${REPO_DIR}/data/site/secrets.eyaml"
elif [[ -f "/opt/puppet-homelab-config/data/secrets.eyaml" ]]; then
  KEY_DIR="/opt/puppet-homelab-config/keys"
  DEFAULT_TARGET="/opt/puppet-homelab-config/data/secrets.eyaml"
else
  KEY_DIR="${REPO_DIR}/keys"
  DEFAULT_TARGET="${REPO_DIR}/data/secrets.eyaml"
fi

TARGET="${TARGET:-${DEFAULT_TARGET}}"
PUB_KEY="${KEY_DIR}/public_key.pkcs7.pem"
ENC_PRIV_KEY="${KEY_DIR}/private_key.pkcs7.pem.gpg"

for cmd in gpg eyaml vim; do
  if ! command -v "${cmd}" >/dev/null 2>&1; then
    echo "ERROR: Required command not found in PATH: ${cmd}" >&2
    exit 1
  fi
done

if [[ ! -f "${PUB_KEY}" || ! -f "${ENC_PRIV_KEY}" ]]; then
  echo "ERROR: Missing eyaml keys in ${KEY_DIR}/." >&2
  exit 1
fi

if [[ ! -f "${TARGET}" ]]; then
  echo "ERROR: Target file not found: ${TARGET}" >&2
  exit 1
fi

EYAML_PRIVKEY="$(gpg --quiet --decrypt "${ENC_PRIV_KEY}")"
export EYAML_PRIVKEY
trap 'unset EYAML_PRIVKEY' EXIT

EDITOR="vim -n -i NONE -c 'set nobackup nowritebackup noundofile'" \
  eyaml edit \
    --pkcs7-public-key="${PUB_KEY}" \
    --pkcs7-private-key-env-var=EYAML_PRIVKEY \
    "${TARGET}"
