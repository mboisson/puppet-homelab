# GitOps Auto-Deploy

Polls the public code repository (`puppet-homelab`) and optional private site-config repository (`puppet-homelab-config`) on a systemd timer, verifies GPG commit signatures in **isolated per-repository GnuPG keyrings** before merging, runs pre-merge YAML/PKCS7/ERB/Puppet/EPP validation in detached worktrees, applies masterless Puppet, exports Prometheus sync metrics, and pushes Alertmanager alerts on failure.

## Quick Reference

- **Puppet class(es):** [`homelab::autodeploy`](../../site-modules/homelab/manifests/autodeploy.pp)
- **Default Hiera file(s):** [`data/services/autodeploy.yaml`](../../data/services/autodeploy.yaml)
- **Enabled by default:** `false` (opt-in)
- **External project page(s):** [GnuPG](https://gnupg.org/) · [Git](https://git-scm.com/)

## Main Configuration Options

- **`homelab::autodeploy::enabled`:** Enable the `puppet-homelab-sync.timer` GitOps loop.
- **`homelab::autodeploy::repo_url` / `config_repo_url`:** Git URLs for the public code repo (HTTPS or SSH) and optional private site-config repo (SSH).
- **`homelab::autodeploy::gpg_pubkey_file` / `allowed_gpg_fingerprints`:** Code repository signing key file (pre-wired to `keys/upstream-signers.asc`) and trusted 40-char GPG fingerprints.
- **`homelab::autodeploy::config_gpg_pubkey_file` / `config_allowed_gpg_fingerprints`:** Isolated private config repository signing key file and trusted fingerprints (cannot cross-sign the code repo).

### Example Site Override

```yaml
homelab::autodeploy::enabled: true
homelab::autodeploy::repo_url: 'https://github.com/youruser/puppet-homelab.git'
homelab::autodeploy::config_repo_url: 'git@github.com:youruser/puppet-homelab-config.git'
homelab::autodeploy::config_gpg_pubkey_file: '/opt/puppet-homelab-config/keys/allowed-signers.asc'
homelab::autodeploy::config_allowed_gpg_fingerprints:
  - '0123456789ABCDEF0123456789ABCDEF01234567'
```

## All Configuration Options

| Hiera Key | Puppet Type | Default | Description |
| :--- | :--- | :--- | :--- |
| `homelab::autodeploy::enabled` | `Boolean` | `false` | Enable pull-based GitOps auto-deployment. |
| `homelab::autodeploy::repo_dir` | `String[1]` | `'/opt/puppet-homelab'` | Local path of the code repository checkout. |
| `homelab::autodeploy::repo_url` | `Optional[String[1]]` | `undef` | Remote Git URL for the code repository (HTTPS or SSH). |
| `homelab::autodeploy::branch` | `String[1]` | `'main'` | Git branch tracked in the code repository. |
| `homelab::autodeploy::config_repo_url` | `Optional[String[1]]` | `undef` | Optional remote Git URL for a separate private site-config repository. |
| `homelab::autodeploy::config_repo_dir` | `String[1]` | `'/opt/puppet-homelab-config'` | Local checkout directory for the private site-config repository. |
| `homelab::autodeploy::config_repo_branch` | `String[1]` | `'main'` | Git branch tracked in the private site-config repository. |
| `homelab::autodeploy::interval` | `String[1]` | `'5min'` | Systemd timer polling interval. |
| `homelab::autodeploy::deploy_key_path` | `String[1]` | `'/etc/puppetlabs/puppet/deploy_key'` | Path to the SSH deploy key used when `repo_url` is SSH. |
| `homelab::autodeploy::deploy_key_content` | `Optional[String[1]]` | `undef` | Optional encrypted SSH private key content managed via `secrets.eyaml`. |
| `homelab::autodeploy::config_deploy_key_path` | `String[1]` | `'/etc/puppetlabs/puppet/config_deploy_key'` | Path to the SSH deploy key used for `config_repo_url`. |
| `homelab::autodeploy::config_deploy_key_content` | `Optional[String[1]]` | `undef` | Optional encrypted SSH private key content for `config_repo_url`. |
| `homelab::autodeploy::verify_signature` | `Boolean` | `true` | Require valid GPG signatures before merging code repository commits. |
| `homelab::autodeploy::trust_github_webflow` | `Boolean` | `false` | Auto-import GitHub's `web-flow` GPG key into the code keyring. |
| `homelab::autodeploy::pre_merge_validate` | `Boolean` | `true` | Validate YAML, PKCS7, ERB, Puppet, and EPP syntax in a detached worktree before merging. |
| `homelab::autodeploy::gpg_pubkey_file` | `String[1]` | `'/opt/puppet-homelab/keys/upstream-signers.asc'` | ASCII-armored GPG public key file imported into `/etc/puppetlabs/puppet/gnupg` for code commits. |
| `homelab::autodeploy::allowed_gpg_fingerprints` | `Array[String[1]]` | `[]` | 40-char uppercase hex GPG fingerprints trusted to sign code repository commits. |
| `homelab::autodeploy::config_verify_signature` | `Optional[Boolean]` | `undef` | Require valid GPG signatures on the private config repo (defaults to `verify_signature`). |
| `homelab::autodeploy::config_trust_github_webflow` | `Optional[Boolean]` | `undef` | Auto-import GitHub's `web-flow` GPG key into `/etc/puppetlabs/puppet/gnupg-config` (defaults to `trust_github_webflow`). |
| `homelab::autodeploy::config_gpg_pubkey_file` | `Optional[String[1]]` | `undef` | ASCII-armored GPG public key file for the private config repo (defaults to `<config_repo_dir>/keys/allowed-signers.asc`). |
| `homelab::autodeploy::config_allowed_gpg_fingerprints` | `Optional[Array[String[1]]]` | `undef` | 40-char GPG fingerprints trusted to sign config repo commits (falls back to `allowed_gpg_fingerprints` if unset). |
| `homelab::autodeploy::ssh_known_hosts` | `Array[String[1]]` | `[...]` | Pinned SSH host keys written to `/etc/puppetlabs/puppet/git_known_hosts`. |

## Related Documentation

[`../AUTODEPLOY.md`](../AUTODEPLOY.md) · [`../SECRETS.md`](../SECRETS.md)
