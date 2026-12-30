#!/usr/bin/env bash
# Provision a freshly installed Ubuntu LTS homelab host from macOS over SSH.
#
# Automates post-install setup without ever writing the decrypted hiera-eyaml
# private key to your Mac's disk or sending it over plaintext HTTP:
#   1. Opens a single multiplexed SSH connection to the new host
#   2. Streams keys/private_key.pkcs7.pem.gpg (decrypted in-flight via gpg) and
#      keys/public_key.pkcs7.pem into /etc/puppetlabs/puppet/eyaml/ (0400/0644)
#   3. Ensures /etc/puppetlabs/puppet/deploy_key exists, registers it on GitHub
#      (automatically via `gh` CLI if approved, or prompts you to paste it), and
#      clones /opt/puppet-homelab
#   4. Bootstraps OpenVox 8 + hiera-eyaml if not already installed (Path B)
#   5. Runs scripts/apply.sh and homelab-smoke-test
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO_DIR="$(cd "${SCRIPT_DIR}/.." && pwd)"

SSH_USER="${USER:-admin}"
SSH_KEY=""
REPO_URL="$(git -C "${REPO_DIR}" remote get-url origin 2>/dev/null || true)"
GH_REPO=""
CONFIG_DIR="${HOMELAB_CONFIG_DIR:-}"
BRANCH="main"
NOOP=false
SKIP_APPLY=false
SKIP_SMOKE=false
SKIP_EXTERNAL=false
FORCE_EYAML=false
TARGET_ARG=""

usage() {
  cat <<'EOF'
Usage: ./scripts/provision-host.sh [options] <host-or-user@host>

Provisions a freshly installed Ubuntu LTS mini PC from your Mac over SSH:
deploys the hiera-eyaml keys (decrypted via GPG in memory, never written to
your Mac's disk), sets up the read-only GitHub deploy key, clones
/opt/puppet-homelab, runs scripts/bootstrap.sh if needed, applies Puppet,
and executes homelab-smoke-test.

Options:
  --user USER          SSH username if omitted from target (default: current user)
  --ssh-key PATH       Explicit SSH private key for connecting to the new host
  --repo-url URL       Git URL to clone (default: local origin remote)
  --config-dir PATH    Local private site-config directory containing keys/
  --branch BRANCH      Git branch to check out (default: main)
  --noop               Run `scripts/apply.sh --noop` only (skips smoke test)
  --skip-apply         Deploy keys, clone repo, and bootstrap only (no puppet apply)
  --skip-smoke-test    Skip homelab-smoke-test after puppet apply
  --skip-external      Pass --skip-external to homelab-smoke-test
  --force-eyaml-key    Overwrite existing /etc/puppetlabs/puppet/eyaml/private_key.pkcs7.pem
  -h, --help           Show this help

Examples:
  ./scripts/provision-host.sh 192.168.1.50
  ./scripts/provision-host.sh --noop 192.168.1.10
  ./scripts/provision-host.sh --skip-external admin@192.168.1.50
EOF
}

while [[ $# -gt 0 ]]; do
  case "$1" in
    --user)            SSH_USER="$2"; shift 2 ;;
    --ssh-key)         SSH_KEY="$2"; shift 2 ;;
    --repo-url)        REPO_URL="$2"; shift 2 ;;
    --config-dir)      CONFIG_DIR="$2"; shift 2 ;;
    --branch)          BRANCH="$2"; shift 2 ;;
    --noop)            NOOP=true; shift ;;
    --skip-apply)      SKIP_APPLY=true; shift ;;
    --skip-smoke-test) SKIP_SMOKE=true; shift ;;
    --skip-external)   SKIP_EXTERNAL=true; shift ;;
    --force-eyaml-key) FORCE_EYAML=true; shift ;;
    -h|--help)         usage; exit 0 ;;
    -*)
      echo "Unknown option: $1" >&2
      usage >&2
      exit 2
      ;;
    *)
      if [[ -n "${TARGET_ARG}" ]]; then
        echo "Unexpected extra argument: $1" >&2
        usage >&2
        exit 2
      fi
      TARGET_ARG="$1"
      shift
      ;;
  esac
done

if [[ -z "${TARGET_ARG}" ]]; then
  echo "ERROR: Missing target host (e.g., ./scripts/provision-host.sh 192.168.1.10)" >&2
  usage >&2
  exit 2
fi

if [[ -z "${REPO_URL}" ]]; then
  echo "ERROR: Could not detect Git origin URL. Pass --repo-url URL." >&2
  exit 2
fi

if [[ "${TARGET_ARG}" == *@* ]]; then
  TARGET="${TARGET_ARG}"
  TARGET_HOST="${TARGET_ARG#*@}"
else
  TARGET="${SSH_USER}@${TARGET_ARG}"
  TARGET_HOST="${TARGET_ARG}"
fi

# Derive owner/repo from git@github.com:owner/repo.git if overridden.
if [[ "${REPO_URL}" =~ github\.com[:/]([^/]+/[^/.]+)(\.git)?$ ]]; then
  GH_REPO="${BASH_REMATCH[1]}"
fi

KEY_BASE="${CONFIG_DIR:-${REPO_DIR}}"
PUB_KEY_FILE="${KEY_BASE}/keys/public_key.pkcs7.pem"
PRIV_KEY_GPG="${KEY_BASE}/keys/private_key.pkcs7.pem.gpg"

for bin in ssh gpg; do
  if ! command -v "${bin}" >/dev/null 2>&1; then
    echo "ERROR: Required local tool '${bin}' not found in PATH." >&2
    exit 1
  fi
done

for req_file in "${PUB_KEY_FILE}" "${PRIV_KEY_GPG}"; do
  if [[ ! -f "${req_file}" ]]; then
    echo "ERROR: Expected key file missing: ${req_file}" >&2
    exit 1
  fi
done

CTL_DIR="$(mktemp -d /tmp/homelab-provision.XXXXXX)"
CTL_SOCKET="${CTL_DIR}/ssh.sock"

SSH_BASE_OPTS=(
  -o "ControlPath=${CTL_SOCKET}"
  -o "ServerAliveInterval=30"
  -o "ConnectTimeout=15"
)
if [[ -n "${SSH_KEY}" ]]; then
  SSH_BASE_OPTS+=(-i "${SSH_KEY}" -o "IdentitiesOnly=yes")
fi

# shellcheck disable=SC2317
cleanup() {
  ssh "${SSH_BASE_OPTS[@]}" -O exit "${TARGET}" >/dev/null 2>&1 || true
  rm -rf "${CTL_DIR}"
}
trap cleanup EXIT

run_ssh() {
  # shellcheck disable=SC2029
  ssh "${SSH_BASE_OPTS[@]}" "${TARGET}" "$@"
}

echo "==> 1. Opening multiplexed SSH connection to ${TARGET}..."
ssh "${SSH_BASE_OPTS[@]}" -M -N -f "${TARGET}"

REMOTE_HOSTNAME="$(run_ssh 'hostname -s')"
echo "    Connected to ${REMOTE_HOSTNAME} (${TARGET_HOST})."

if ! run_ssh 'sudo -n true' >/dev/null 2>&1; then
  echo "    Passwordless sudo is not yet configured (expected on manual Path B installs)."
  echo "    Configuring /etc/sudoers.d/${TARGET%@*} (you will be prompted once for your sudo password)..."
  ssh -t "${SSH_BASE_OPTS[@]}" "${TARGET}" '
    set -eu
    u="$(id -un)"
    printf "%s ALL=(ALL) NOPASSWD:ALL\n" "${u}" | sudo tee "/etc/sudoers.d/${u}" >/dev/null
    sudo chmod 0440 "/etc/sudoers.d/${u}"
    sudo visudo -cf "/etc/sudoers.d/${u}" >/dev/null
  '
  run_ssh 'sudo -n true'
fi

echo "==> 2. Deploying hiera-eyaml public & GPG-decrypted private key over SSH..."
run_ssh 'sudo install -d -m 0700 -o root -g root /etc/puppetlabs/puppet/eyaml'
run_ssh 'sudo sh -eu -c '\''umask 0133; trap "rm -f /etc/puppetlabs/puppet/eyaml/public_key.pkcs7.pem.tmp" EXIT; cat > /etc/puppetlabs/puppet/eyaml/public_key.pkcs7.pem.tmp; test -s /etc/puppetlabs/puppet/eyaml/public_key.pkcs7.pem.tmp; chown root:root /etc/puppetlabs/puppet/eyaml/public_key.pkcs7.pem.tmp; chmod 0644 /etc/puppetlabs/puppet/eyaml/public_key.pkcs7.pem.tmp; mv /etc/puppetlabs/puppet/eyaml/public_key.pkcs7.pem.tmp /etc/puppetlabs/puppet/eyaml/public_key.pkcs7.pem; trap - EXIT'\''' < "${PUB_KEY_FILE}"

HAS_PRIV_KEY=false
if run_ssh 'sudo test -s /etc/puppetlabs/puppet/eyaml/private_key.pkcs7.pem'; then
  HAS_PRIV_KEY=true
fi

if [[ "${HAS_PRIV_KEY}" == "true" && "${FORCE_EYAML}" == "false" ]]; then
  echo "    /etc/puppetlabs/puppet/eyaml/private_key.pkcs7.pem already exists (use --force-eyaml-key to overwrite)."
else
  echo "    Decrypting keys/private_key.pkcs7.pem.gpg with GPG and streaming directly to remote host..."
  gpg --decrypt --quiet "${PRIV_KEY_GPG}" | run_ssh 'sudo sh -eu -c '\''umask 0377; trap "rm -f /etc/puppetlabs/puppet/eyaml/private_key.pkcs7.pem.tmp" EXIT; cat > /etc/puppetlabs/puppet/eyaml/private_key.pkcs7.pem.tmp; test -s /etc/puppetlabs/puppet/eyaml/private_key.pkcs7.pem.tmp; chown root:root /etc/puppetlabs/puppet/eyaml/private_key.pkcs7.pem.tmp; chmod 0400 /etc/puppetlabs/puppet/eyaml/private_key.pkcs7.pem.tmp; mv /etc/puppetlabs/puppet/eyaml/private_key.pkcs7.pem.tmp /etc/puppetlabs/puppet/eyaml/private_key.pkcs7.pem; trap - EXIT'\'''
  echo "    Installed /etc/puppetlabs/puppet/eyaml/private_key.pkcs7.pem (0400 root:root)."
fi

echo "==> 3. Ensuring GitHub read-only deploy key & cloning /opt/puppet-homelab..."
run_ssh 'sudo bash -s' <<'REMOTE'
set -eu
if ! command -v git >/dev/null 2>&1 || ! command -v ssh-keygen >/dev/null 2>&1; then
  export DEBIAN_FRONTEND=noninteractive
  apt-get update
  apt-get install -y git openssh-client ca-certificates curl
fi
install -d -m 0755 -o root -g root /etc/puppetlabs/puppet
if [ ! -f /etc/puppetlabs/puppet/deploy_key ]; then
  ssh-keygen -t ed25519 -N '' -f /etc/puppetlabs/puppet/deploy_key -C "puppet-homelab-ro@$(hostname -s)" >/dev/null
  chmod 0600 /etc/puppetlabs/puppet/deploy_key
fi
install -d -m 0700 -o root -g root /root/.ssh
if ! grep -q '^github\.com ' /root/.ssh/known_hosts 2>/dev/null; then
  ssh-keyscan -t ed25519,ecdsa,rsa github.com >> /root/.ssh/known_hosts 2>/dev/null || true
  chmod 0644 /root/.ssh/known_hosts
fi
REMOTE

github_key_authorized() {
  local out=""
  out="$(run_ssh 'sudo ssh -i /etc/puppetlabs/puppet/deploy_key -o IdentitiesOnly=yes -o BatchMode=yes -o StrictHostKeyChecking=accept-new -T git@github.com 2>&1 || true')"
  [[ "${out}" == *"successfully authenticated"* ]]
}

if ! github_key_authorized; then
  DEPLOY_PUB="$(run_ssh 'sudo cat /etc/puppetlabs/puppet/deploy_key.pub')"
  REGISTERED_VIA_GH=false

  if command -v gh >/dev/null 2>&1 && gh auth status >/dev/null 2>&1; then
    echo "    Deploy key is not yet registered on GitHub (${GH_REPO})."
    read -r -p "    Register it automatically as a read-only deploy key via 'gh' CLI? [y/N] " ans
    if [[ "${ans}" =~ ^[Yy]$ ]]; then
      printf '%s\n' "${DEPLOY_PUB}" | gh repo deploy-key add - \
        --repo "${GH_REPO}" \
        --title "puppet-homelab-ro (${REMOTE_HOSTNAME} $(date +%Y-%m-%d))"
      REGISTERED_VIA_GH=true
    fi
  fi

  if [[ "${REGISTERED_VIA_GH}" == "false" ]]; then
    echo ""
    echo "    Add this READ-ONLY deploy key to GitHub:"
    echo "      https://github.com/${GH_REPO}/settings/keys"
    echo "      (Leave 'Allow write access' UNCHECKED)"
    echo ""
    echo "    ${DEPLOY_PUB}"
    echo ""
    while ! github_key_authorized; do
      read -r -p "    Press Enter once added on GitHub (or Ctrl+C to abort)... " _
    done
  else
    if ! github_key_authorized; then
      echo "ERROR: GitHub SSH authentication still failing after registering deploy key." >&2
      exit 1
    fi
  fi
fi
echo "    GitHub deploy key authenticated."

QUOTED_REPO_URL="$(printf '%q' "${REPO_URL}")"
QUOTED_BRANCH="$(printf '%q' "${BRANCH}")"
run_ssh "sudo bash -s -- ${QUOTED_REPO_URL} ${QUOTED_BRANCH}" <<'REMOTE'
set -eu
repo_url="$1"
branch="$2"
export GIT_SSH_COMMAND="ssh -i /etc/puppetlabs/puppet/deploy_key -o IdentitiesOnly=yes -o StrictHostKeyChecking=accept-new"
if [ -d /opt/puppet-homelab/.git ]; then
  git -C /opt/puppet-homelab fetch --prune origin
  git -C /opt/puppet-homelab checkout "${branch}"
  git -C /opt/puppet-homelab pull --ff-only origin "${branch}"
else
  git clone --branch "${branch}" "${repo_url}" /opt/puppet-homelab
fi
REMOTE

echo "==> 4. Verifying OpenVox 8 & hiera-eyaml installation..."
if run_ssh 'sudo test -x /opt/puppetlabs/bin/puppet && sudo /opt/puppetlabs/puppet/bin/gem list -i "^hiera-eyaml$" >/dev/null 2>&1'; then
  PUPPET_VER="$(run_ssh 'sudo /opt/puppetlabs/bin/puppet --version')"
  echo "    OpenVox ${PUPPET_VER} and hiera-eyaml already installed — skipping bootstrap."
else
  echo "    Running /opt/puppet-homelab/scripts/bootstrap.sh..."
  run_ssh 'sudo /opt/puppet-homelab/scripts/bootstrap.sh'
fi

if [[ "${SKIP_APPLY}" == "true" ]]; then
  echo "==> Done (--skip-apply). Next on ${TARGET}: sudo /opt/puppet-homelab/scripts/apply.sh"
  exit 0
fi

if [[ "${NOOP}" == "true" ]]; then
  echo "==> 5. Running Puppet dry run (scripts/apply.sh --noop)..."
  run_ssh 'sudo /opt/puppet-homelab/scripts/apply.sh --noop'
  echo "==> Dry run complete. Re-run without --noop to apply."
  exit 0
fi

echo "==> 5. Applying Puppet configuration (scripts/apply.sh)..."
run_ssh 'sudo /opt/puppet-homelab/scripts/apply.sh'

if [[ "${SKIP_SMOKE}" == "true" ]]; then
  echo "==> Provisioning complete (--skip-smoke-test)."
  exit 0
fi

echo "==> 6. Running end-to-end smoke test (homelab-smoke-test)..."
if [[ "${SKIP_EXTERNAL}" == "true" ]]; then
  run_ssh 'sudo /usr/local/sbin/homelab-smoke-test --skip-external'
else
  run_ssh 'sudo /usr/local/sbin/homelab-smoke-test'
fi

echo "==> Host ${REMOTE_HOSTNAME} (${TARGET_HOST}) provisioned and verified!"
