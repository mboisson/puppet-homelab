#!/usr/bin/env bash
set -euo pipefail

# Runs masterless `puppet apply` against this repository.
# Supports an optional external private site-config overlay via --config-dir
# (or HOMELAB_CONFIG_DIR, default /opt/puppet-homelab-config).
# Extra flags (such as --noop or --debug) are forwarded to `puppet apply`.

if [[ $EUID -ne 0 ]]; then
  echo "Please run as root (e.g. sudo $0 $*)" >&2
  exit 1
fi

REPO_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
PUPPET_BIN="/opt/puppetlabs/bin/puppet"
CONFIG_DIR="${HOMELAB_CONFIG_DIR:-/opt/puppet-homelab-config}"
ALLOW_NO_CONFIG="false"
PUPPET_ARGS=()

while [[ $# -gt 0 ]]; do
  case "$1" in
    --config-dir)
      CONFIG_DIR="$2"
      shift 2
      ;;
    --allow-no-config)
      ALLOW_NO_CONFIG="true"
      shift
      ;;
    *)
      PUPPET_ARGS+=("$1")
      shift
      ;;
  esac
done

if [[ ! -x "${PUPPET_BIN}" ]]; then
  echo "Puppet/OpenVox not found at ${PUPPET_BIN}. Run sudo ./scripts/bootstrap.sh first." >&2
  exit 1
fi

# Safety guardrail: prevent accidental SSH lockout from applying bare public
# defaults (admin_users: {}, ssh_password_auth: false) when no site config exists.
if [[ "${ALLOW_NO_CONFIG}" != "true" && ! -d "${CONFIG_DIR}/data" && ! -d "${REPO_DIR}/data/site" ]]; then
  echo "ERROR: No site configuration found at ${CONFIG_DIR}/data or ${REPO_DIR}/data/site." >&2
  echo "       Clone your private config repo to ${CONFIG_DIR}, pass --config-dir PATH," >&2
  echo "       or pass --allow-no-config to apply bare public defaults." >&2
  exit 1
fi

# Serialize manual apply.sh runs with puppet-homelab-sync.timer so two Puppet
# runs never race for /var/lib/dpkg/lock-frontend during first-boot provisioning.
APPLY_LOCK="/run/lock/puppet-homelab-apply.lock"
mkdir -p "$(dirname "${APPLY_LOCK}")"
exec 8>"${APPLY_LOCK}"
if ! flock -w 900 8; then
  echo "ERROR: Timed out waiting for another puppet apply run to finish (${APPLY_LOCK})." >&2
  exit 1
fi

HIERA_CONFIG="${REPO_DIR}/hiera.yaml"
TMP_HIERA=""
# Invoked indirectly via `trap cleanup EXIT` below.
# shellcheck disable=SC2317
cleanup() {
  if [[ -n "${TMP_HIERA}" && -f "${TMP_HIERA}" ]]; then
    rm -f "${TMP_HIERA}"
  fi
}
trap cleanup EXIT

if [[ "${CONFIG_DIR}" != "/opt/puppet-homelab-config" ]]; then
  TMP_HIERA="$(mktemp /tmp/puppet-homelab-hiera.XXXXXX.yaml)"
  sed "s#/opt/puppet-homelab-config/data#${CONFIG_DIR}/data#g" \
    "${REPO_DIR}/hiera.yaml" > "${TMP_HIERA}"
  HIERA_CONFIG="${TMP_HIERA}"
fi

set +e
"${PUPPET_BIN}" apply \
  --detailed-exitcodes \
  --hiera_config="${HIERA_CONFIG}" \
  --modulepath="${REPO_DIR}/site-modules" \
  "${REPO_DIR}/manifests/site.pp" \
  "${PUPPET_ARGS[@]}"
rc=$?
set -e

# Puppet --detailed-exitcodes: 0 = no changes, 2 = changes applied cleanly;
# 1/4/6 indicate catalog or resource failures and must propagate non-zero.
if [[ "${rc}" -eq 0 || "${rc}" -eq 2 ]]; then
  exit 0
fi
exit "${rc}"
