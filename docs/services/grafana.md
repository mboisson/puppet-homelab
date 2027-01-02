# Grafana OSS, Alert Rules & Dashboard Provisioning

Installs Grafana OSS from `apt.grafana.com`, auto-provisions VictoriaMetrics, Alertmanager, and VictoriaLogs datasources, provisions local users, ships 25+ Hiera-driven declarative alert rules (`data/services/alerts.yaml`) routed to Alertmanager, **provisions 6 curated built-in general-interest dashboards** (automatically feature-gated and rewritten with your site's `local_domain` URLs), and supports **Grafana 12 native bidirectional Git Sync** simultaneously for your own custom/personal dashboards.

## Quick Reference

- **Puppet class(es):** [`homelab::grafana`](../../site-modules/homelab/manifests/grafana.pp)
- **Default Hiera file(s):** [`data/services/grafana.yaml`](../../data/services/grafana.yaml), [`data/services/alerts.yaml`](../../data/services/alerts.yaml)
- **Enabled by default:** `true`
- **External project page(s):** [Grafana OSS](https://grafana.com/oss/grafana/) · [Grafana Alerting Docs](https://grafana.com/docs/grafana/latest/alerting/) · [Grafana Git Sync](https://grafana.com/docs/grafana/latest/as-code/git-sync/)

## Main Configuration Options

- **`homelab::grafana::admin_user` / `admin_password` / `users`:** Local Grafana admin account and additional provisioned users.
- **`homelab::grafana::provision_builtin_dashboards` / `builtin_dashboards_folder` / `builtin_dashboards_exclude`:** Pre-shipped general-interest dashboards (`homelab-overview`, `network`, `dns`, `logs`, `hubitat-health`, `reolink`, `apple-health`), automatically gated by enabled services and served alongside Git Sync custom dashboards.
- **`homelab::grafana::provision_alert_rules` / `alert_groups`:** Declarative PromQL alert rules deep-merged from `data/services/alerts.yaml` with automatic feature gating and customizable thresholds.
- **`homelab::grafana::git_sync_enabled` / `git_sync_github_url`:** Enable bidirectional Git Sync with your own custom/site-specific dashboards repository (coexists cleanly with pre-shipped dashboards).
- **`homelab::grafana::enable_smtp`:** Reuses shared `homelab::notifications` SMTP credentials automatically.

### Example Site Override

```yaml
homelab::grafana::git_sync_enabled: true
homelab::grafana::git_sync_github_url: 'https://github.com/youruser/grafana-dashboards'
homelab::grafana::alert_cpu_temp_celsius: 85
homelab::grafana::alert_disk_percent: 85
```

## All Configuration Options

| Hiera Key | Puppet Type | Default | Description |
| :--- | :--- | :--- | :--- |
| `homelab::grafana::enabled` | `Boolean` | `true` | Enable Grafana OSS. |
| `homelab::grafana::listen_addr` | `String[1]` | `'127.0.0.1'` | HTTP bind address (`127.0.0.1` recommended behind Caddy). |
| `homelab::grafana::port` | `Integer[1, 65535]` | `3000` | Grafana HTTP port. |
| `homelab::grafana::local_host` | `String[1]` | `'grafana'` | Caddy subdomain under `homelab::local_domain` (default `grafana`). |
| `homelab::grafana::log_level` | `Enum['debug', 'info', 'warn', 'error']` | `'warn'` | Grafana server log verbosity (`debug`, `info`, `warn`, `error`). |
| `homelab::grafana::root_url` | `String[1]` | `"https://grafana.${homelab::domain}"` | External root URL set when `homelab::remote_access` is `true` and `git_sync_enabled` is `false` (omitted with Git Sync so Grafana uses outbound polling instead of attempting GitHub webhook registration). |
| `homelab::grafana::admin_user` | `String[1]` | `'admin'` | Initial Grafana admin username. |
| `homelab::grafana::admin_password` | `Optional[String[1]]` | `undef` | Initial Grafana admin password (encrypted in `secrets.eyaml`). |
| `homelab::grafana::users` | `Hash[String[1], Hash]` | `{}` | Hash of additional Grafana users (`name`, `email`, `role`, `is_grafana_admin`, `password`). |
| `homelab::grafana::provision_builtin_dashboards` | `Boolean` | `true` | Provision pre-shipped general-interest dashboards (`homelab-overview`, `network`, `dns`, `logs`, `hubitat-health`, `reolink`, `apple-health`) into `/var/lib/grafana/dashboards/homelab`, gated by enabled services. |
| `homelab::grafana::builtin_dashboards_folder` | `String[1]` | `'Infrastructure'` | Target Grafana folder for pre-shipped built-in dashboards. |
| `homelab::grafana::builtin_dashboards_exclude` | `Array[String[1]]` | `[]` | Built-in dashboard slugs to omit (e.g., if managing a customized fork of that dashboard via Git Sync). |
| `homelab::grafana::git_sync_enabled` | `Boolean` | `false` | Enable Grafana 12 native bidirectional Git Sync. |
| `homelab::grafana::git_sync_repo_name` | `String[1]` | `'homelab-dashboards'` | Internal Grafana provisioning repository name. |
| `homelab::grafana::git_sync_title` | `String[1]` | `'Homelab Dashboards'` | Display title shown in Grafana Git Sync UI. |
| `homelab::grafana::git_sync_github_url` | `Optional[String[1]]` | `undef` | GitHub repository URL for bidirectional dashboard sync. |
| `homelab::grafana::git_sync_branch` | `String[1]` | `'main'` | Git branch synced by Grafana. |
| `homelab::grafana::git_sync_path` | `String` | `'dashboards'` | Subdirectory inside the Git repo containing dashboard JSON files. |
| `homelab::grafana::git_sync_interval_seconds` | `Integer[30]` | `60` | Git Sync polling interval in seconds. |
| `homelab::grafana::git_sync_workflows` | `Array[String[1]]` | `['write', 'branch']` | Enabled Git Sync workflows (e.g., `['write', 'branch']`). |
| `homelab::grafana::git_sync_github_token` | `Optional[String[1]]` | `undef` | Fine-grained GitHub PAT (`Contents` + `Pull requests` R/W, encrypted in `secrets.eyaml`). |
| `homelab::grafana::enable_smtp` | `Boolean` | `true` | Configure Grafana SMTP using shared `homelab::notifications` credentials. |
| `homelab::grafana::smtp_from_name` | `String[1]` | `'Grafana'` | Sender display name (`GF_SMTP_FROM_NAME`). |
| `homelab::grafana::provision_alert_rules` | `Boolean` | `true` | Render declarative Grafana alert rules into `/etc/grafana/provisioning/alerting/homelab-rules.yml`. |
| `homelab::grafana::alert_rules_folder` | `Optional[String[1]]` | `undef` | Target Grafana folder for provisioned alert rule groups (defaults to `builtin_dashboards_folder`, i.e. `'Infrastructure'`, so alert rules share the folder without creating an empty alert-only folder in Dashboards). |
| `homelab::grafana::alert_cpu_temp_celsius` | `Integer[50, 110]` | `85` | Default threshold (C) for `HomelabHostTempHigh`. |
| `homelab::grafana::alert_memory_percent` | `Integer[50, 99]` | `90` | Default threshold (%) for `HomelabMemoryUsageHigh`. |
| `homelab::grafana::alert_disk_percent` | `Integer[50, 99]` | `85` | Default threshold (%) for `HomelabRootDiskHigh`. |
| `homelab::grafana::alert_isp_min_download_mbps` | `Integer[0]` | `0` | Minimum ISP download Mbps for `HomelabIspDownloadSlow` (`0` disables the rule). |
| `homelab::grafana::alert_hubitat_min_free_mem_kb` | `Integer[0]` | `150000` | Minimum Hubitat free RAM (KB) for `HomelabHubitatMemoryLow` (`0` disables). |
| `homelab::grafana::alert_groups` | `Hash[String[1], Hash]` | `{}` | Deep-merged declarative alert rule definitions (see `data/services/alerts.yaml`). |
| `homelab::grafana::allowed_cidrs` | `Array[String[1]]` | `[]` | Extra CIDRs allowed to reach `port` directly via UFW. |

## Related Documentation

[`victoriametrics.md`](victoriametrics.md) · [`alertmanager.md`](alertmanager.md) · [`../AUTODEPLOY.md`](../AUTODEPLOY.md) · [`../RUNBOOK.md`](../RUNBOOK.md)
