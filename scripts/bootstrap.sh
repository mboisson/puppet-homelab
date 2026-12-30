#!/usr/bin/env bash
set -euo pipefail

# Installs OpenVox 8 (the Vox Pupuli open-source continuation of Puppet 8) and
# hiera-eyaml on Ubuntu 22.04 / 24.04 / 26.04 LTS for masterless `puppet apply`.

if [[ $EUID -ne 0 ]]; then
  echo "Please run as root (e.g. sudo $0)" >&2
  exit 1
fi

REPO_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
CONFIG_DIR="${HOMELAB_CONFIG_DIR:-/opt/puppet-homelab-config}"
EYAML_DIR="/etc/puppetlabs/puppet/eyaml"

# shellcheck source=/dev/null
source /etc/os-release
if [[ "${ID:-}" != "ubuntu" || -z "${VERSION_ID:-}" ]]; then
  echo "Expected Ubuntu LTS, detected: ${ID:-unknown}" >&2
  exit 1
fi

DEB_URL="https://apt.voxpupuli.org/openvox8-release-ubuntu${VERSION_ID}.deb"
TMP_DEB="$(mktemp /tmp/openvox8-release-XXXXXX.deb)"
trap 'rm -f "${TMP_DEB}"' EXIT

echo "==> Installing prerequisites..."
apt-get update
apt-get install -y ca-certificates curl git

echo "==> Downloading ${DEB_URL}..."
curl -fsSL "${DEB_URL}" -o "${TMP_DEB}"
dpkg -i "${TMP_DEB}"

echo "==> Installing openvox-agent..."
apt-get update
apt-get install -y openvox-agent

# Disable the background agent daemon (we use masterless `puppet apply`).
systemctl disable --now puppet 2>/dev/null || true

echo "==> Installing hiera-eyaml into OpenVox embedded Ruby..."
/opt/puppetlabs/puppet/bin/gem install --no-document hiera-eyaml

echo "==> Preparing ${EYAML_DIR}..."
install -d -m 0700 -o root -g root "${EYAML_DIR}"
for key_src in "${CONFIG_DIR}/keys/public_key.pkcs7.pem" "${REPO_DIR}/keys/public_key.pkcs7.pem"; do
  if [[ -f "${key_src}" ]]; then
    install -m 0644 -o root -g root "${key_src}" "${EYAML_DIR}/public_key.pkcs7.pem"
    break
  fi
done

echo "==> OpenVox installed: $(/opt/puppetlabs/bin/puppet --version)"
echo "Next:"
if [[ ! -f "${EYAML_DIR}/private_key.pkcs7.pem" ]]; then
  echo "  1. Copy your eyaml private key to ${EYAML_DIR}/private_key.pkcs7.pem (chmod 0400)"
  echo "     (Or generate a new keypair: see docs/SECRETS.md)"
fi
echo "  2. Verify encrypted values in ${CONFIG_DIR}/data/secrets.eyaml (or data/site/secrets.eyaml)"
echo "  3. sudo ./scripts/apply.sh --noop && sudo ./scripts/apply.sh"
