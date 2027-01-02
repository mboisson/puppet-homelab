# Service Reference

Complete per-service reference covering every Puppet class in `puppet-homelab`, with external project links, main configuration highlights, and full Hiera parameter tables.

## Core Infrastructure & Security

| Service | Default | Hiera Defaults | Reference |
| :--- | :--- | :--- | :--- |
| **Core Homelab Profile, Base OS & Smoke Test** | Always enabled | [`data/homelab.yaml`](../../data/homelab.yaml) | [`homelab.md`](homelab.md) |
| **OS Hardening, Firewall & Automatic Security Updates** | `true` | [`data/services/hardening.yaml`](../../data/services/hardening.yaml) | [`hardening.md`](hardening.md) |
| **GitOps Auto-Deploy** | `false` (opt-in) | [`data/services/autodeploy.yaml`](../../data/services/autodeploy.yaml) | [`autodeploy.md`](autodeploy.md) |
| **Periodic Jobs (`homelab::jobs` / `homelab::job`)** | `true` (`jobs: {}` empty) | [`data/services/jobs.yaml`](../../data/services/jobs.yaml) | [`jobs.md`](jobs.md) |
| **Docker Engine** | Always enabled | [`data/services/docker.yaml`](../../data/services/docker.yaml) | [`docker.md`](docker.md) |
| **Shared Notifications (SMTP & Pushover)** | Always enabled (channels activate when credentials are set) | [`data/services/notifications.yaml`](../../data/services/notifications.yaml) | [`notifications.md`](notifications.md) |

## Networking & Portal

| Service | Default | Hiera Defaults | Reference |
| :--- | :--- | :--- | :--- |
| **Local DNS & Ad-Blocking (AdGuard Home + Unbound)** | `true` | [`data/services/dns.yaml`](../../data/services/dns.yaml) | [`dns.md`](dns.md) |
| **Caddy Reverse Proxy & LAN Wildcard TLS** | `local_access: true` | [`data/services/caddy.yaml`](../../data/services/caddy.yaml) | [`caddy.md`](caddy.md) |
| **Cloudflare Tunnel (On-Demand Remote Access)** | Controlled by `homelab::remote_access` (`false`) | [`data/services/cloudflared.yaml`](../../data/services/cloudflared.yaml) | [`cloudflared.md`](cloudflared.md) |
| **Homelab Startpage Portal** | `true` | [`data/services/portal.yaml`](../../data/services/portal.yaml) | [`portal.md`](portal.md) |

## Observability & Alerting

| Service | Default | Hiera Defaults | Reference |
| :--- | :--- | :--- | :--- |
| **VictoriaMetrics (Time-Series Database)** | Always enabled | [`data/services/victoriametrics.yaml`](../../data/services/victoriametrics.yaml) | [`victoriametrics.md`](victoriametrics.md) |
| **VictoriaLogs (Centralized Log Aggregation)** | `false` (opt-in) | [`data/services/victorialogs.yaml`](../../data/services/victorialogs.yaml) | [`victorialogs.md`](victorialogs.md) |
| **Grafana OSS, Alert Rules & Dashboard Provisioning** | `true` | [`data/services/grafana.yaml`](../../data/services/grafana.yaml) | [`grafana.md`](grafana.md) |
| **Prometheus Alertmanager** | `true` | [`data/services/alertmanager.yaml`](../../data/services/alertmanager.yaml) | [`alertmanager.md`](alertmanager.md) |
| **Host & Network Monitoring Exporters** | `true` | [`data/services/monitoring.yaml`](../../data/services/monitoring.yaml) | [`monitoring.md`](monitoring.md) |
| **LAN New-Device Detector** | `false` (opt-in) | [`data/services/lan_watch.yaml`](../../data/services/lan_watch.yaml) | [`lan_watch.md`](lan_watch.md) |
| **Router Telemetry, Backups & Security Audit (ASUSWRT-Merlin)** | `false` (opt-in) | [`data/services/router.yaml`](../../data/services/router.yaml) | [`router.md`](router.md) |

## Home Automation & Telemetry

| Service | Default | Hiera Defaults | Reference |
| :--- | :--- | :--- | :--- |
| **Bluetooth Stack, USB Power Management & Firmware** | Controlled by `homelab::enable_bluetooth` (`false`) | [`data/services/bluetooth.yaml`](../../data/services/bluetooth.yaml) | [`bluetooth.md`](bluetooth.md) |
| **Home Assistant (Multi-Instance Docker)** | Active when `instances` is non-empty | [`data/services/homeassistant.yaml`](../../data/services/homeassistant.yaml) | [`homeassistant.md`](homeassistant.md) |
| **Hubitat Elevation (Inventory, Metrics & Git Export)** | `false` (opt-in) | [`data/services/hubitat.yaml`](../../data/services/hubitat.yaml) | [`hubitat.md`](hubitat.md) |
| **Apple HealthKit Ingester** | `false` (opt-in) | [`data/services/healthkit.yaml`](../../data/services/healthkit.yaml) | [`healthkit.md`](healthkit.md) |

## Self-Hosted Applications

| Service | Default | Hiera Defaults | Reference |
| :--- | :--- | :--- | :--- |
| **Scrypted (HomeKit Secure Video Camera Bridge)** | `false` (opt-in) | [`data/services/scrypted.yaml`](../../data/services/scrypted.yaml) | [`scrypted.md`](scrypted.md) |
| **Reolink Local API Health Poller** | `false` (opt-in) | [`data/services/reolink.yaml`](../../data/services/reolink.yaml) | [`reolink.md`](reolink.md) |
| **Homebox (Home Inventory & Warranties)** | `false` (opt-in) | [`data/services/homebox.yaml`](../../data/services/homebox.yaml) | [`homebox.md`](homebox.md) |
| **Wallos (Subscription Tracker)** | `false` (opt-in) | [`data/services/wallos.yaml`](../../data/services/wallos.yaml) | [`wallos.md`](wallos.md) |
| **OpenSpeedTest (Local LAN/Wi-Fi Speedtest)** | `false` (opt-in) | [`data/services/lan_speedtest.yaml`](../../data/services/lan_speedtest.yaml) | [`lan_speedtest.md`](lan_speedtest.md) |
| **Nextcloud (Files, CalDAV & CardDAV)** | `false` (opt-in) | [`data/services/nextcloud.yaml`](../../data/services/nextcloud.yaml) | [`nextcloud.md`](nextcloud.md) |

## Backups & Maintenance

| Service | Default | Hiera Defaults | Reference |
| :--- | :--- | :--- | :--- |
| **Encrypted Multi-Destination Backups (Restic)** | `true` (timers activate once at least one target is enabled) | [`data/services/backup.yaml`](../../data/services/backup.yaml) | [`backup.md`](backup.md) |
| **Daily Update, Expiry & Health Alerts** | `true` | [`data/services/update_alerts.yaml`](../../data/services/update_alerts.yaml) | [`update_alerts.md`](update_alerts.md) |
