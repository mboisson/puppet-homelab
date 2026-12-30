#!/usr/bin/env bash
set -euo pipefail

# Opt-in installer for a local Git pre-push hook that runs ./scripts/validate.sh
# before pushing changes to GitHub.
#
# Usage:
#   ./scripts/install-git-hooks.sh           # install .git/hooks/pre-push
#   ./scripts/install-git-hooks.sh --remove  # remove the installed hook

REPO_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
HOOK_PATH="${REPO_DIR}/.git/hooks/pre-push"
MARKER="# Managed by puppet-homelab/scripts/install-git-hooks.sh"

if [[ "${1:-}" == "--remove" ]]; then
  if [[ -f "${HOOK_PATH}" ]] && grep -qF "${MARKER}" "${HOOK_PATH}"; then
    rm -f "${HOOK_PATH}"
    echo "Removed ${HOOK_PATH}."
  else
    echo "No puppet-homelab pre-push hook found at ${HOOK_PATH}."
  fi
  exit 0
fi

if [[ ! -d "${REPO_DIR}/.git/hooks" ]]; then
  echo "ERROR: ${REPO_DIR}/.git/hooks not found." >&2
  exit 1
fi

if [[ -f "${HOOK_PATH}" ]] && ! grep -qF "${MARKER}" "${HOOK_PATH}"; then
  echo "ERROR: Existing custom hook at ${HOOK_PATH}; refusing to overwrite." >&2
  exit 1
fi

cat > "${HOOK_PATH}" <<EOF
#!/usr/bin/env bash
set -euo pipefail
${MARKER}
# Skip temporarily with: git push --no-verify
REPO_ROOT="\$(git rev-parse --show-toplevel)"
exec "\${REPO_ROOT}/scripts/validate.sh"
EOF

chmod 0755 "${HOOK_PATH}"
echo "Installed pre-push validation hook at ${HOOK_PATH}."
echo "It will run ./scripts/validate.sh before every push (bypass with: git push --no-verify)."
