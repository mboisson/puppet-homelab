# Automatic Deployment & Git Sync

Three independent Git sync loops keep the server configuration, Hubitat scraper code, and Grafana dashboards in sync automatically without manual SSH logins.

---

## 1. Puppet Configuration Auto-Deploy (`homelab::autodeploy`)

Managed by [`homelab::autodeploy`](../site-modules/homelab/manifests/autodeploy.pp). A systemd timer (`puppet-homelab-sync.timer`) polls the public code repository (`puppet-homelab`, via HTTPS or SSH) and your optional private site-config repository (`puppet-homelab-config`, via SSH deploy key) every **5 minutes** using pinned SSH host keys (`/etc/puppetlabs/puppet/git_known_hosts`).

### How It Works

1. Fetches `origin/main`. If `origin/main` already matches `HEAD` and was already applied cleanly, it exits immediately without running Puppet.
2. When new commits exist, `/usr/local/sbin/puppet-homelab-sync` verifies the **GPG signature** of `origin/main` against the isolated keyring `/etc/puppetlabs/puppet/gnupg` and `homelab::autodeploy::allowed_gpg_fingerprints` **before** checking out or running Puppet.
3. **Pre-merge validation guard (`homelab::autodeploy::pre_merge_validate: true`):** Checks out the candidate commit into a temporary `git worktree` and validates YAML (`hiera.yaml`, `data/homelab.yaml` / `data/services/*.yaml`, `data/secrets.eyaml`), PKCS7 envelopes, ERB template syntax, `puppet parser validate`, and `puppet epp validate` without executing any code from the candidate commit. If a typo is introduced (for example, when editing `data/homelab.yaml` / `data/services/*.yaml` from the GitHub mobile app while traveling), the merge is aborted so `/opt/puppet-homelab` remains on the last known-good commit and `homelab-update-check` / Alertmanager alerts you on the failed unit.
4. Trusted signing keys (configured in [`data/services/autodeploy.yaml`](../data/services/autodeploy.yaml), with **isolated GnuPG keyrings** for the code repo vs. the private config repo):
   * **Code repo (`puppet-homelab`):** verified in `/etc/puppetlabs/puppet/gnupg` against `gpg_pubkey_file` (default [`keys/upstream-signers.asc`](../keys/upstream-signers.asc)) and `allowed_gpg_fingerprints`.
   * **Private config repo (`puppet-homelab-config`):** verified in `/etc/puppetlabs/puppet/gnupg-config` against `config_gpg_pubkey_file` (default `/opt/puppet-homelab-config/keys/allowed-signers.asc`) and `config_allowed_gpg_fingerprints` (falling back to the code-repo settings only if unset).
   * Optionally, GitHub's official `web-flow` key (`968479A1AFF927E37D1A566BB5690EEEBB952194`, automatically imported from `https://github.com/web-flow.gpg` when `trust_github_webflow` / `config_trust_github_webflow` is `true`) can be added for GitHub web UI / mobile edits (for example, toggling `homelab::remote_access` while traveling), while unsigned commits are always rejected.

### CI & Local Pre-Push Validation

Every push and pull request to `main` runs [`.github/workflows/ci.yml`](../.github/workflows/ci.yml) on Ubuntu 24.04 with OpenVox 8 installed, executing [`scripts/validate.sh`](../scripts/validate.sh) and [`scripts/ci-compile-catalog.sh`](../scripts/ci-compile-catalog.sh) to check:

* Puppet manifest syntax (`puppet parser validate`), EPP template syntax (`puppet epp validate`), and reserved/metaparameter collisions
* **Full Puppet catalog compilation & real daemon config validation** (`--strict=error`, both `remote_access: false` and `remote_access: true` scenarios) using synthetic dummy secrets derived from `data/secrets.eyaml`: verifies all 20 `homelab::*` classes, validates JSON/YAML syntax on all 17 rendered config files, and runs real `caddy validate`, `amtool check-config`, `unbound-checkconf`, `visudo -cf`, and `sshd -t` against the rendered outputs before the mini PC ever pulls a commit
* ERB template Ruby syntax, Python AST (`*.py.epp`), stdlib Python unit tests ([`tests/test_homelab_scripts.py`](../tests/test_homelab_scripts.py)), Bash syntax (`scripts/*.sh`, `*.sh.epp`), and ShellCheck
* YAML syntax, single-line `hiera-eyaml` PKCS7 envelopes, and ensuring no plaintext private keys are tracked
* EPP parameter matching across manifests and relative Markdown links

You can run the same script locally on macOS before committing/pushing:

```bash
./scripts/validate.sh
```

### Useful Commands

```bash
systemctl status puppet-homelab-sync.timer
journalctl -u puppet-homelab-sync.service -n 50
sudo systemctl start puppet-homelab-sync.service   # trigger a sync now
sudo /usr/local/sbin/puppet-homelab-sync --force   # force puppet apply even if unchanged
```

---

## 2. `hubitat2prometheus` Auto-Deploy (`app.py` + `.env`)

Managed by [`homelab::hubitat2prom`](../site-modules/homelab/manifests/hubitat2prom.pp). Your customized `app.py` and shared `HE_METRICS` (`.env`) live in a separate config repository (e.g., `git@github.com:youruser/hubitat2prometheus.git`), allowing collaborators or household members to add metrics or mappings without touching `puppet-homelab`.

The read-only SSH deploy key is encrypted in [`data/secrets.eyaml`](../examples/site-config/data/secrets.eyaml.example) as `homelab::hubitat2prom::config_deploy_key_content` (see [`SECRETS.md`](SECRETS.md) to rotate it).

### How It Works

`hubitat2prom-sync.timer` polls `origin/main` every **5 minutes**:

1. Validates `app.py` syntax via Python's `ast.parse` (without executing it as root) and verifies `.env` only contains `HE_METRICS=...`.
2. If validation fails, the running scrapers stay up untouched and the error is logged to `journalctl`.
3. Copies `app.py` and `.env` into `/opt/hubitat2prom-runtime/` (paired with `templates/` from `youruser/hubitat2prom`) and restarts every configured `hubitat2prom@<name>` instance (all running strictly as the unprivileged `homelab` user).

### Useful Commands

```bash
systemctl status hubitat2prom-sync.timer
journalctl -u hubitat2prom-sync.service -n 50
sudo systemctl start hubitat2prom-sync.service
```

---

## 3. Pre-Shipped Dashboards & Grafana 12 Native Git Sync (`homelab::grafana`)

Managed by [`homelab::grafana`](../site-modules/homelab/manifests/grafana.pp). Grafana supports **both** built-in general-interest dashboards shipped in `puppet-homelab` **and** your own site-specific dashboards via Grafana 12's native bidirectional **Git Sync** simultaneously:

* **Built-in dashboards (`homelab::grafana::provision_builtin_dashboards: true`):** File-provisioned into `/var/lib/grafana/dashboards/homelab` (folder `Infrastructure` by default) covering **Homelab Overview**, **Network — Router, WAN & VPN**, **DNS & AdGuard Home**, **Logs, Alerts & Security**, **Hubitat — Hub Health**, and **Apple Health**. Optional dashboards are gated automatically by enabled services, and LAN links are rewritten to your `local_scheme` / `local_domain`. To replace any built-in dashboard with a customized fork in your Git Sync repo without UID conflicts, list its slug in `homelab::grafana::builtin_dashboards_exclude`.
* **Custom Git Sync dashboards (`homelab::grafana::git_sync_enabled: true`):** Grafana 12's bidirectional **Git Sync** (`GF_FEATURE_TOGGLES_ENABLE=provisioning,kubernetesDashboards`) lets configured Grafana users edit custom/site-specific dashboards (e.g., per-room sensors, energy, weather) in the Grafana UI and commit changes directly back to GitHub, while GitHub pushes sync into Grafana every 60 seconds (works even when `homelab::remote_access: false`).
  * **Repository:** `https://github.com/youruser/grafana-dashboards` (private repo, branch `main`, path `dashboards/`)
  * **Token (private repo auth):** Encrypted in [`data/secrets.eyaml`](../examples/site-config/data/secrets.eyaml.example) as `homelab::grafana::git_sync_github_token` (see [`SECRETS.md`](SECRETS.md) to rotate). A GitHub Fine-Grained PAT scoped to your custom dashboards repo with **Contents: Read and write** (plus **Pull requests: Read and write** for the `branch` workflow) handles private repository authentication automatically — no SSH deploy key is needed.
  * **Reconciliation:** Puppet automatically provisions the Git Sync repository via `/usr/local/sbin/grafana-provision-gitsync`. Synced dashboards appear under **Dashboards** and **Administration → Provisioning → Repositories**.
