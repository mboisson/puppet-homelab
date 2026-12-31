# Hubitat Elevation (Inventory, Metrics & Git Export)

Integrates any number of **Hubitat Elevation** hubs through a single shared `homelab::hubitat_hubs` inventory (automatically driving nightly `.lzf` Restic backups, Caddy reverse proxies, VictoriaLogs live log shippers, and daily Git config exports), paired with **Hubitat2Prom** (`hubitat2prom@<name>`) Prometheus metric scrapers, daily **Hubitat Git Export** (`homelab-hubitat-export`) for versioned Groovy code, Rule Machine configs, and Zigbee/Z-Wave tables, and an optional **Hubitat Diagnostics** runner (`homelab::hubitat_diagnostics`) that audits exported rules against local VictoriaMetrics & VictoriaLogs with Prometheus metrics, Alertmanager alerts, and `homelab test` / `homelab hubitat-diag` integration.

## Quick Reference

- **Puppet class(es):** [`homelab::hubitat2prom`](../../site-modules/homelab/manifests/hubitat2prom.pp), [`homelab::hubitat_export`](../../site-modules/homelab/manifests/hubitat_export.pp), [`homelab::hubitat_diagnostics`](../../site-modules/homelab/manifests/hubitat_diagnostics.pp)
- **Default Hiera file(s):** [`data/services/hubitat.yaml`](../../data/services/hubitat.yaml)
- **Enabled by default:** `false` (opt-in)
- **External project page(s):** [Hubitat Elevation](https://hubitat.com/) · [Hubitat Maker API Docs](https://docs2.hubitat.com/en/apps/maker-api)

## Main Configuration Options

- **`homelab::hubitat_hubs`:** Single hub inventory (`url`, `local_host`, `remote_enabled`, `backup_enabled`, `export_enabled`, `export_branch`, `logs_enabled`, `stats_enabled`, plus optional Hub Login Security `username`/`password` in `secrets.eyaml`).
- **`homelab::hubitat2prom::enabled` / `repo_url` / `config_repo_url` / `instances`:** Enable Prometheus metrics exporters (fully swappable repo URLs) for any number of hubs.
- **`homelab::hubitat_export::enabled` / `repo_url` / `deploy_key_content`:** Enable daily secret-redacted Git backup of apps, drivers, rules, and devices per hub branch.
- **`homelab::hubitat_diagnostics::enabled` / `repo_url` / `config_branch` / `ignored_checks`:** Run an external static & live behavioral diagnostics suite on a timer (default every 6h), publishing `homelab_hubitat_diag_*` metrics, Alertmanager failure alerts, and `homelab test` health checks.

### Example Site Override

```yaml
homelab::hubitat_hubs:
  primary:
    enabled: true
    url: 'http://192.0.2.33'
    local_host: 'hubitat'
    export_branch: 'primary'
homelab::hubitat2prom::enabled: true
homelab::hubitat2prom::repo_url: 'https://github.com/youruser/hubitat2prom.git'
homelab::hubitat_export::enabled: true
homelab::hubitat_export::repo_url: 'git@github.com:youruser/hubitat-config.git'
```

## All Configuration Options

| Hiera Key | Puppet Type | Default | Description |
| :--- | :--- | :--- | :--- |
| `homelab::hubitat2prom::enabled` | `Boolean` | `false` | Enable `hubitat2prom@<name>` Prometheus exporter services. |
| `homelab::hubitat2prom::repo_url` | `Optional[String[1]]` | `undef` | Git URL for the `hubitat2prom` application repository. |
| `homelab::hubitat2prom::repo_branch` | `String[1]` | `'main'` | Git branch of `hubitat2prom` to deploy. |
| `homelab::hubitat2prom::install_dir` | `String[1]` | `'/opt/hubitat2prom'` | Installation directory for `hubitat2prom` and its virtualenv. |
| `homelab::hubitat2prom::config_repo_url` | `Optional[String[1]]` | `undef` | Optional Git URL for custom `app.py` / `.env` overlay repository. |
| `homelab::hubitat2prom::config_repo_branch` | `String[1]` | `'main'` | Git branch of the overlay repository. |
| `homelab::hubitat2prom::config_repo_dir` | `String[1]` | `'/opt/hubitat2prometheus'` | Local checkout directory of the overlay repository. |
| `homelab::hubitat2prom::config_deploy_key_path` | `String[1]` | `'/etc/hubitat2prom/deploy_key'` | SSH deploy key path for `config_repo_url`. |
| `homelab::hubitat2prom::config_deploy_key_content` | `Optional[String[1]]` | `undef` | Read-only SSH deploy key content (encrypted in `secrets.eyaml`). |
| `homelab::hubitat2prom::config_autodeploy` | `Boolean` | `false` | Poll and validate overlay config updates on a timer. |
| `homelab::hubitat2prom::config_sync_interval` | `String[1]` | `'5min'` | Overlay polling interval. |
| `homelab::hubitat2prom::runtime_dir` | `String[1]` | `'/opt/hubitat2prom-runtime'` | Merged runtime directory served by Gunicorn. |
| `homelab::hubitat2prom::bind_addr` | `String[1]` | `'127.0.0.1'` | HTTP bind address (`127.0.0.1` recommended for local VictoriaMetrics scraping). |
| `homelab::hubitat2prom::workers` | `Integer[1, 16]` | `2` | Gunicorn worker count per hub instance. |
| `homelab::hubitat2prom::runtime_stats_ttl` | `Integer[60, 3600]` | `300` | Cache TTL (seconds) for per-app/per-device `/logs/json` and OS memory stats fetched by `hubitat2prom` when `stats_enabled: true` is set on a hub in `homelab::hubitat_hubs` (or `runtime_stats_enabled: true` on an instance). |
| `homelab::hubitat2prom::instances` | `Hash[String[1], Hash]` | `{}` | Hash of hub scraper instances (`port`, `job_name`, `instance_label`, `scrape_interval`, `uri`, `token`, `metrics`, `allowed_cidrs`, plus optional `runtime_stats_enabled`, `runtime_stats_ttl`, `hub_url`, `username`, `password`). |
| `homelab::hubitat2prom::ssh_known_hosts` | `Array[String[1]]` | `[...]` | Pinned SSH host keys for Git pulls. |
| `homelab::hubitat_export::enabled` | `Boolean` | `false` | Enable nightly Hubitat -> Git config/code export. |
| `homelab::hubitat_export::run_schedule` | `String[1]` | `'*-*-* 03:00:00'` | Systemd `OnCalendar` schedule for daily export. |
| `homelab::hubitat_export::repo_url` | `Optional[String[1]]` | `undef` | Private Git repository URL where hub branches are pushed. |
| `homelab::hubitat_export::repo_branch` | `String[1]` | `'main'` | Default Git branch if a hub omits `export_branch`. |
| `homelab::hubitat_export::deploy_key_path` | `String[1]` | `'/etc/homelab/hubitat-export/deploy_key'` | SSH write deploy key path. |
| `homelab::hubitat_export::deploy_key_content` | `Optional[String[1]]` | `undef` | SSH deploy key with write access (encrypted in `secrets.eyaml`). |
| `homelab::hubitat_export::git_author_name` | `String[1]` | `'Homelab Hubitat Exporter'` | Git commit author name for exports. |
| `homelab::hubitat_export::git_author_email` | `String[1]` | `"homelab@${homelab::local_domain}"` | Git commit author email for exports. |
| `homelab::hubitat_export::export_apps_code` | `Boolean` | `true` | Export user Groovy app source code. |
| `homelab::hubitat_export::export_drivers_code` | `Boolean` | `true` | Export user Groovy driver source code. |
| `homelab::hubitat_export::export_installed_apps` | `Boolean` | `true` | Export installed app and Rule Machine settings. |
| `homelab::hubitat_export::export_devices` | `Boolean` | `true` | Export device inventories and Zigbee/Z-Wave tables. |
| `homelab::hubitat_export::export_hub_details` | `Boolean` | `true` | Export hub metadata, modes, and hub variables. |
| `homelab::hubitat_export::redact_secrets` | `Boolean` | `true` | Redact tokens/passwords/keys from exported JSON. |
| `homelab::hubitat_export::max_age_hours` | `Integer[1]` | `36` | Staleness threshold (hours) before `HomelabHubitatExportIssue` alerts. |
| `homelab::hubitat_export::hubs` | `Hash[String[1], Hash]` | `{}` | Optional per-hub export overrides (hubs are inherited automatically from `homelab::hubitat_hubs`). |
| `homelab::hubitat_export::ssh_known_hosts` | `Array[String[1]]` | `[...]` | Pinned SSH host keys for Git push. |
| `homelab::hubitat_diagnostics::enabled` | `Boolean` | `false` | Enable periodic Hubitat static & live behavioral diagnostics runner. |
| `homelab::hubitat_diagnostics::repo_url` | `Optional[String[1]]` | `undef` | Git repository URL (SSH or HTTPS) containing your diagnostics suite. |
| `homelab::hubitat_diagnostics::repo_branch` | `String[1]` | `'main'` | Git branch of the diagnostics repository to sync. |
| `homelab::hubitat_diagnostics::install_dir` | `String[1]` | `'/opt/hubitat-diagnostics'` | Local checkout directory of the diagnostics repository. |
| `homelab::hubitat_diagnostics::entrypoint` | `String[1]` | `'run_diagnostics.py'` | Relative script path inside `install_dir` invoked by the runner. |
| `homelab::hubitat_diagnostics::deploy_key_path` | `String[1]` | `'/etc/homelab/hubitat-diagnostics/deploy_key'` | SSH read-only deploy key path for private diagnostics repos. |
| `homelab::hubitat_diagnostics::deploy_key_content` | `Optional[String[1]]` | `undef` | SSH read-only deploy key content (encrypted in `secrets.eyaml`). |
| `homelab::hubitat_diagnostics::auto_pull` | `Boolean` | `true` | Fetch & reset `install_dir` to `origin/<repo_branch>` before each scheduled run. |
| `homelab::hubitat_diagnostics::run_schedule` | `String[1]` | `'*-*-* 03,09,15,21:30:00'` | Systemd `OnCalendar` schedule (default every 6h). |
| `homelab::hubitat_diagnostics::config_dir` | `String[1]` | `'/var/lib/homelab-hubitat-export/repo'` | Path to the Hubitat config export directory or Git repo. |
| `homelab::hubitat_diagnostics::config_branch` | `Optional[String[1]]` | `undef` | Optional Git branch inside `config_dir` to extract via `git archive` (read-only snapshot). |
| `homelab::hubitat_diagnostics::mode` | `Enum['all', 'static', 'behavioral']` | `'all'` | Check layers to run (`all`, `static`, or `behavioral`). |
| `homelab::hubitat_diagnostics::window` | `String[1]` | `'48h'` | Lookback window passed to live behavioral checks. |
| `homelab::hubitat_diagnostics::step` | `String[1]` | `'2m'` | VictoriaMetrics `query_range` step passed to live behavioral checks. |
| `homelab::hubitat_diagnostics::max_age_hours` | `Integer[1]` | `12` | Staleness threshold (hours) for Grafana alerts and `homelab test`. |
| `homelab::hubitat_diagnostics::alert_on_fail` | `Boolean` | `true` | Push detailed per-check failure alerts (and immediate resolves) to Alertmanager. |
| `homelab::hubitat_diagnostics::alert_severity` | `Enum['critical', 'warning', 'info']` | `'warning'` | Alertmanager severity label for `HomelabHubitatDiagnosticsIssue`. |
| `homelab::hubitat_diagnostics::ignored_checks` | `Array[String[1]]` | `[]` | List of `check_id` strings to downgrade to `IGNORED` and exclude from failure alerts. |
| `homelab::hubitat_diagnostics::ssh_known_hosts` | `Array[String[1]]` | `[...]` | Pinned SSH host keys for pulling the diagnostics repository. |

## Related Documentation

[`victoriametrics.md`](victoriametrics.md) · [`victorialogs.md`](victorialogs.md) · [`backup.md`](backup.md) · [`../AUTODEPLOY.md`](../AUTODEPLOY.md)
