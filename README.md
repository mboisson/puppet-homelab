# puppet-homelab

A reproducible, self-contained infrastructure-as-code setup that turns a fresh Ubuntu LTS server into a slim, hardened home automation and telemetry host—managed by **masterless Puppet (OpenVox 8)** with zero external Puppet Forge dependencies.

## Configuration Layout (Public Code + Private Site Config)

All site-specific values (domains, LAN CIDRs, admin users/SSH keys, Git repository URLs, alert thresholds, and secrets) live in modular Hiera 5 files rather than Puppet code:

* **Generic defaults & feature toggles:** [`data/homelab.yaml`](data/homelab.yaml) (host defaults, `lookup_options`, and opt-in `enabled` flags for every optional service).
* **Per-service defaults:** `data/services/*.yaml` (one file per service/subsystem, loaded automatically via Hiera `glob: "services/*.yaml"`, including declarative Grafana alert rules in [`data/services/alerts.yaml`](data/services/alerts.yaml) and shared SMTP/Pushover settings in [`data/services/notifications.yaml`](data/services/notifications.yaml)).
* **Private site overlay (two-repo or single-repo):** Copy [`examples/site-config/data/`](examples/site-config/data/homelab.yaml) into a separate private Git repository cloned at `/opt/puppet-homelab-config` (recommended — keeps your live host synced with the public code repo via `homelab::autodeploy::config_repo_url`) or into `data/site/` in a private fork, plus your encrypted `secrets.eyaml` and `keys/`.
* **Swappable Git repositories:** Every external Git repository (`homelab::autodeploy::repo_url`, `config_repo_url`, `homelab::hubitat2prom::repo_url`, `config_repo_url`, `homelab::hubitat_export::repo_url`, `homelab::healthkit::repo_url`, `homelab::grafana::git_sync_github_url`) plus branch and `ssh_known_hosts` is configurable via Hiera.

## What's Included

### Home Automation ([Architecture](docs/ARCHITECTURE.md#1-home-assistant-homelabhomeassistant))
* Supports **multiple isolated Home Assistant** Docker containers (any number of instances configured under `homelab::homeassistant::instances`, e.g.):
  * **Primary (`:8123`):** host networking + `/run/dbus` for Bluetooth/BLE, backed by [`homelab::bluetooth`](site-modules/homelab/manifests/bluetooth.pp) (disables `btusb`/USB core autosuspend via modprobe + udev, ensures `linux-firmware`, and installs SHA-256 verified firmware patches like Broadcom `BCM20702A1-0a5c-21e8.hcd`).
  * **Additional instances (e.g., Secondary on `:9000`):** bridge networking on distinct ports, optionally reachable over extra subnets/VPNs.
* Automated `trusted_proxies` injection in `configuration.yaml` without touching existing `!include`/`!secret` tags.
* Docker Engine configured with `live-restore: true` (containers stay up during Docker upgrades) and bounded log rotation (`10m` × 3).

### Unified Metrics, Monitoring & Dashboards ([Architecture](docs/ARCHITECTURE.md))
* **VictoriaMetrics** (bare-metal, 100-year retention) replacing both Prometheus and InfluxDB.
* **VictoriaLogs** (bare-metal, `90d` default retention, toggleable via `homelab::victorialogs::enabled`, excluded from R2 backups) centralizing host `journald` (`systemd-journal-upload`), Docker container logs (`homelab-docker-logs`), Hubitat live `logsocket` (`hubitat2logs@*`), and optional ASUS router syslog (`UDP 1514`), with built-in web UI (`http://logs.home.arpa/select/vmui/`) and auto-provisioned Grafana Logs datasource (`victoriametrics-logs-datasource`).
* **Grafana OSS** (bare-metal APT) with auto-provisioned datasources, users, **7 pre-shipped general-interest dashboards** (Homelab Overview, Network/Router, DNS/AdGuard, Logs/Security, Hubitat Health, Reolink Cameras & Storage, Apple Health — feature-gated, rewritten for your domain, and individually excludable via `builtin_dashboards_exclude` when using a custom fork), **33 declarative metric alert rules** (CPU temp, RAM, disk, read-only FS, failed systemd units, clock skew, NVMe wear & media errors, container OOM/crash-loop, backup failures/staleness, GitOps sync failures, router temp/reboot/OpenVPN, ICMP/HTTP/DNS probes, Hubitat health & diagnostics, Reolink hub/camera storage & offline, ISP speedtest) sharing the `Infrastructure` folder with built-in dashboards and routed into Alertmanager, and **Grafana 12 native bidirectional Git Sync** (polling mode) for your own custom dashboards.
* Multiple **Hubitat2Prom** scrapers (one per configured hub, e.g., `primary`, `secondary`, ...) and one or more **Apple Health Auto Export** WSGI shims writing straight into VictoriaMetrics.
* Localhost-only **`node_exporter`** & **`blackbox_exporter`** (ICMP, HTTP, and active UDP DNS queries against AdGuard `:53` and Unbound `:5335`), plus zero-idle-RAM timers for **Docker container RAM/CPU/OOM/restart stats** (`homelab-docker-stats.timer`), **NVMe/SATA SMART health** (`homelab-smart-stats.timer`), **ISP speed & latency** (`homelab-speedtest.timer`), and **LAN new-device ARP detection** (`homelab-lan-watch.timer`, enriched with router DHCP hostnames).

### Toggleable Optional Self-Hosted Services ([Optional Services](docs/OPTIONAL_SERVICES.md))
* Each service is gated by a single `enabled` boolean in [`data/homelab.yaml` / `data/services/*.yaml`](data/homelab.yaml) and performs **zero-resource teardown** (stops/removes container & image, drops Caddy/DNS/Portal/probe/backup entries, preserves `/var/lib/<service>` data) when turned off:
  * **Scrypted (`http://scrypted.home.arpa`):** Bridges Reolink/RTSP cameras to Apple HomeKit Secure Video (HKSV).
  * **Homebox (`http://inventory.home.arpa`):** Rootless home inventory, receipts, warranties & maintenance tracker (auto-provisioned user, `CAD`, Pushover & Gmail SMTP).
  * **Wallos (`http://subs.home.arpa`):** Subscription & annual renewal tracker (auto-provisioned user, `CAD`, Pushover & Gmail SMTP).
  * **Nextcloud (`http://cloud.home.arpa`):** Private LAN-only file sync, tax/accounting document vault & CalDAV/CardDAV server (`nextcloud:35-apache` + PostgreSQL 16 + Redis 7, 5-minute systemd cron timer, Gmail SMTP, TOTP 2FA enabled, nightly encrypted R2 backups of Postgres + `config.php` + user files).
  * **OpenSpeedTest (`http://speed.home.arpa`):** Stateless local Wi-Fi & Ethernet speed test.
  * **Pushover Critical Alerts:** Instant iOS/Android push notifications (with iOS Critical Alerts support) straight from Alertmanager at 0 MB extra RAM.

### ASUS RT-BE92U Router Integration ([Architecture](docs/ARCHITECTURE.md#4-host--network-monitoring-homelabmonitoring))
* Connects to `192.168.1.1` over LAN-only SSH locked down with a pinned host key and Dropbear `restrict,command="/bin/sh /jffs/homelab-probe.sh"` ([`scripts/router-homelab-probe.sh`](scripts/router-homelab-probe.sh) enforces source IP `192.168.1.10` and permits only 5 fixed read-only/backup tokens—zero shell access).
* Exports 1-minute WAN (`vlan4094`), LAN (`br0`/`br52`), OpenVPN (`tun21`), WireGuard (`wgs1`), CPU/tri-band Wi-Fi temperature & client metrics to Grafana; enriches `homelab-lan-watch` with DHCP hostnames; folds nightly `nvram.cfg` + `/jffs` backups into Restic/R2; and audits UPnP, WAN HTTP/SSH, unexpected NAT port-forwards, and ASUS firmware updates.

### Local DNS & Ad-Blocking ([DNS](docs/DNS.md))
* **AdGuard Home (`:53` DNS, `:3080` UI) + local Unbound (`127.0.0.1:5335`):** Whole-home ad, tracker, and malware blocking with full cryptographic **DNSSEC** validation and **`SSHFP`** passthrough for work.
* Declarative `bypass_clients` (exempt work laptops/devices from filtering), `allowlist_domains`, automatic local **split-DNS (`*.home.arpa`)** for all web services, and a zero-overhead **Startpage Portal (`http://home.home.arpa`)** with live host, NVMe wear, ISP speedtest, LAN device count, backup freshness, active alerts banner, and service-status indicators.
* Weekly **blocked-DNS statistics email report** (`homelab-dns-report.timer`) summarizing top blocked domains, per-client blocks, and bypassed devices via Gmail SMTP.

### On-Demand Remote Access ([Remote Access](docs/REMOTE_ACCESS.md))
* **Caddy** reverse proxy + **Cloudflare Tunnel (`cloudflared`)** for `*.example.com` plus the travel-mode **Startpage Portal (`https://home.example.com`)**, which automatically switches cards to their public URLs, hides LAN-only services, and reuses `vm`'s encrypted `basic_auth` alongside Cloudflare Access.
* Controlled by a single `homelab::remote_access` travel switch (`false` by default—keeps external access completely off at home while LAN services stay up), with an automatic reminder if left on >7 days.

### Security & Hardening ([Security](docs/SECURITY.md))
* Slims Ubuntu Server by purging `snapd` and bloat packages, blacklisting unused kernel modules, tuning NVMe wear (`vm.swappiness=10`, `fstrim.timer`), and arming the 30s Linux hardware watchdog.
* Enforces key-only SSH (with instant PAM SSH login alerts), UFW (plus optional `homelab::hardening::trusted_vpn_cidrs` for personal IPSec/WireGuard subnets across UFW, `DOCKER-USER`, and Caddy), `DOCKER-USER` iptables filtering for bridge containers, Fail2ban, Caddy security headers + travel-mode JSON access logging, and listening-port drift auditing in `homelab-smoke-test`.
* Drops `privileged: true` from containers (adding `pids_limit` and `cap_drop: [ALL]` where supported) and isolates daemons under dedicated unprivileged accounts with strict systemd sandboxing.

### GitOps, Day-2 CLI, Secrets & CI ([Auto-Deploy](docs/AUTODEPLOY.md) · [Runbook](docs/RUNBOOK.md) · [Secrets](docs/SECRETS.md))
* Pulls GPG-verified commits from the public code repository and your private site-config repository every 5 minutes using isolated per-repo GnuPG keyrings (supports local signed commits and optional GitHub web/mobile edits), validates YAML/PKCS7/ERB/Puppet syntax in a temporary worktree **before** merging, emits Prometheus sync metrics, and pushes instant Alertmanager failure notifications if a sync fails.
* Auto-validates and deploys `hubitat2prometheus` scraper updates every 5 minutes.
* Daily **Hubitat Elevation → Private Git Exporter (`homelab::hubitat_export`)** exporting user Groovy apps & drivers, secret-redacted & diff-normalized Rule Machine / installed app configs, device inventories, Zigbee/Z-Wave node tables, and hub metadata to dedicated per-hub branches in `youruser/hubitat-config` (`primary`, `secondary`; commits only on real changes and falls back to local commits until a write deploy key is configured).
* Opt-in **Hubitat Diagnostics (`homelab::hubitat_diagnostics`)** running a static & live behavioral rule-diagnostics suite against the local `hubitat-export` checkout, VictoriaMetrics, and VictoriaLogs, publishing metrics and Alertmanager notifications.
* Declarative **Periodic Jobs (`homelab::jobs` / `homelab::job`)** for custom local scripts, Git repos, or existing repository checkouts, sharing a single `generic.timer.epp` template across all Puppet-managed systemd timers.
* Includes a unified **`/usr/local/bin/homelab` CLI** (`homelab status|test|sync|backup|jobs|hubitat-export|hubitat-diag|nextcloud-occ|updates|alert-test|dns-report|speedtest|logs`) and dynamic SSH login MOTD status banner (both 0 MB idle RAM).
* Stores all secrets encrypted in Git via **`hiera-eyaml`** (PKCS7), backed up with a GPG-encrypted private key, editable via `./scripts/edit-secrets.sh`, with automated 30-day GPG & PKCS7 cert expiry checks.
* Full 3-scenario Puppet catalog compilation and real daemon validation (`caddy validate`, `amtool`, `blackbox_exporter`, `docker compose config`, `unbound-checkconf`, `sshd -t`, `visudo`, `systemd-analyze`, `cloud-init schema`, `shellcheck`, unit tests, and `RUNBOOK.md` alert drift guard) in **GitHub Actions CI**, `./scripts/validate.sh`, and opt-in `./scripts/install-git-hooks.sh`.

### Updates, Alerts & Backups ([Security](docs/SECURITY.md#4-automatic-security-updates--opt-in-app-updates) · [Backups](docs/BACKUPS.md))
* Installs Ubuntu and third-party APT security patches automatically via `unattended-upgrades` (no surprise reboots), auto-updates low-risk services weekly by default (SHA-256-verified `v1.x` VictoriaMetrics/VictoriaLogs with rollback, stateless OpenSpeedTest, and major-pinned Nextcloud security patches), and sends daily OCI/GitHub/ASUS router/LVFS `fwupd`/Bluetooth firmware update notifications for manual services (Home Assistant, Scrypted, Homebox, Wallos, AdGuard Home).
* **Unified Alerting & Silences ([`homelab::alertmanager`](docs/ARCHITECTURE.md#9-unified-alerting--silences-homelabalertmanager)):** Bare-metal **Prometheus Alertmanager** (`http://alerts.home.arpa`, integrated into Grafana Alerting) routes all health, storage (`smartd` + kernel I/O), security, reboot, update, backup, Grafana metric, and new-LAN-device alerts to **Gmail SMTP + Pushover** with timed silences and automatic direct-SMTP fallback.
* External **dead-man's-switch heartbeats** (Healthchecks.io) for 5-minute host liveness and nightly backup completion.
* Nightly zero-downtime encrypted **Restic** backups (VictoriaMetrics instant snapshots, online SQLite backups of Home Assistant, Grafana, Homebox & Wallos, consistent PostgreSQL `pg_dump` + user files of **Nextcloud**, Scrypted LevelDB, AdGuard Home runtime config, automated `.lzf` backups of **all configured Hubitat hubs**, **ASUS router `nvram.cfg` + `/jffs`**, and configurable per-target `extra_paths` with automatic directory creation and symlink-target preservation) to **Cloudflare R2** (plus an optional `local_lan` USB/NAS target), with weekly integrity checks and monthly automated SQLite/PostgreSQL restore drills.

## Screenshots

| Startpage Portal | Alertmanager Web UI |
| :---: | :---: |
| [![Homelab Startpage Portal](docs/images/portal.png)](docs/services/portal.md) | [![Homelab Alertmanager Web UI](docs/images/alertmanager.png)](docs/services/alertmanager.md) |

| VictoriaMetrics VMUI | VictoriaLogs VMUI |
| :---: | :---: |
| [![VictoriaMetrics VMUI](docs/images/victoriametrics.png)](docs/services/victoriametrics.md) | [![VictoriaLogs VMUI](docs/images/victorialogs.png)](docs/services/victorialogs.md) |

*More UI previews are embedded in the individual [per-service reference guides](docs/services/README.md).*

## Services

| Service | Runtime | Local Split-DNS (`*.home.arpa`) / Port | Public Host (`*.example.com`) |
| :--- | :--- | :--- | :--- |
| [Startpage Portal](docs/services/portal.md) | Caddy static + VM proxy | `http://home.home.arpa` (`:80`) | `https://home.example.com` *(travel mode; auto-switches to `*.example.com` links)* |
| [Router (proxied)](docs/services/router.md) | external | `http://routeur.home.arpa` (`192.168.1.1`) | `https://routeur.example.com` |
| [Hubitat (proxied)](docs/services/hubitat.md) | external | `http://hubitat.home.arpa` (`192.168.1.33`) | `https://hubitat.example.com` |
| [Home Assistant (Primary)](docs/services/homeassistant.md) | Docker (`host` net + `/run/dbus` BLE) | `http://ha.home.arpa` (`:8123`) | `https://ha.example.com` |
| [Home Assistant (Secondary)](docs/services/homeassistant.md) | Docker (`bridge` net) | `http://ha-secondary.home.arpa` (`:9000`) | `https://ha-secondary.example.com` |
| [Scrypted](docs/services/scrypted.md) *(optional)* | Docker (`host` net, toggleable) | `http://scrypted.home.arpa` (`:11080` / `:10443`) | *(LAN-only; HKSV streams via Apple Home Hub)* |
| [Homebox](docs/services/homebox.md) *(optional)* | Docker (rootless, toggleable) | `http://inventory.home.arpa` (`127.0.0.1:3100`) | *(LAN-only)* |
| [Wallos](docs/services/wallos.md) *(optional)* | Docker (SQLite, toggleable) | `http://subs.home.arpa` (`127.0.0.1:8282`) | *(LAN-only)* |
| [Nextcloud](docs/services/nextcloud.md) *(optional)* | Docker (`nextcloud:35-apache` + Postgres 16 + Redis 7) | `http://cloud.home.arpa` (`127.0.0.1:8080`) | *(LAN-only; encrypted R2 backups of DB + files)* |
| [LAN Speedtest](docs/services/lan_speedtest.md) *(optional)* | Docker (OpenSpeedTest, toggleable) | `http://speed.home.arpa` (`127.0.0.1:3001`) | *(LAN-only)* |
| [Grafana OSS](docs/services/grafana.md) | bare-metal (`grafana-server`, APT) | `http://grafana.home.arpa` (`:3000`) | `https://grafana.example.com` |
| [VictoriaMetrics](docs/services/victoriametrics.md) | bare-metal (`victoriametrics`, static binary) | `http://vm.home.arpa` (`:8428`) | `https://vm.example.com` |
| [VictoriaLogs](docs/services/victorialogs.md) *(optional)* | bare-metal (`victorialogs`, static binary) | `http://logs.home.arpa/select/vmui/` (`127.0.0.1:9428`, syslog UDP `:1514`) | *(LAN-only; query remotely via Grafana)* |
| [Alertmanager](docs/services/alertmanager.md) | bare-metal (`prometheus-alertmanager`, APT) | `http://alerts.home.arpa` (`127.0.0.1:9093`) | *(LAN-only; manage remotely via Grafana Alerting)* |
| [HealthKit (Primary)](docs/services/healthkit.md) | systemd (`healthkit-ingester@primary`) | `http://health.home.arpa/collect` (`:5353`) | `https://health.example.com/collect` |
| [Hubitat2Prom (Primary)](docs/services/hubitat.md) | systemd (`hubitat2prom@primary`) | `0.0.0.0:5000` | *(LAN + OpenVPN LAN, scraped by VM)* |
| [Hubitat2Prom (Secondary)](docs/services/hubitat.md) | systemd (`hubitat2prom@secondary`) | `0.0.0.0:5001` | *(LAN + OpenVPN LAN, scraped by VM)* |
| [Host & Network Exporters](docs/services/monitoring.md) | systemd (`prometheus-node/blackbox-exporter`) | `127.0.0.1:9100`, `:9115` | *(localhost only, scraped by VM)* |
| [AdGuard Home + Unbound](docs/services/dns.md) | systemd (`adguardhome`, `unbound`) | `http://dns.home.arpa` (`:53`, `:3080`) | *(LAN/VPN-only by default; opt in via `homelab::dns::remote_enabled`)* |
| [Caddy](docs/services/caddy.md) | systemd (`caddy`) | `:80` | Serves `*.home.arpa` on LAN + `*.example.com` behind `cloudflared` |
| [Cloudflare Tunnel](docs/services/cloudflared.md) | systemd (`cloudflared`) | outbound tunnel | Terminates TLS for `*.example.com` |

## Documentation

| Guide | Topics Covered |
| :--- | :--- |
| [`docs/services/README.md`](docs/services/README.md) | **Per-service reference:** What each of the 29 services/subsystems does, upstream project links, highlights, and complete Hiera parameter tables |
| [`docs/INSTALL.md`](docs/INSTALL.md) | **Start here:** Booting via full USB, tiny `netboot.xyz` USB (`scripts/flash-netboot-usb.sh`), or zero-USB UEFI PXE (`scripts/pxe-autoinstall-server.sh`), hands-free autoinstall (`autoinstall/user-data.example`), and one-command SSH provisioning from macOS (`scripts/provision-host.sh`) |
| [`docs/SECURITY.md`](docs/SECURITY.md) | OS slimming, kernel/sysctl hardening, SSH/UFW/Fail2ban, automatic security updates, default low-risk + opt-in app auto-updates, and daily SMTP update & reboot alerts |
| [`docs/AUTODEPLOY.md`](docs/AUTODEPLOY.md) | GPG-verified `puppet-homelab` auto-deploy (with pre-merge validation), `hubitat2prometheus` config auto-deploy, and Grafana 12 native Git Sync |
| [`docs/REMOTE_ACCESS.md`](docs/REMOTE_ACCESS.md) | `homelab::remote_access` travel switch, Cloudflare Tunnel hostnames, and Caddy / Cloudflare Access protection |
| [`docs/ARCHITECTURE.md`](docs/ARCHITECTURE.md) | Under-the-hood implementation details (Home Assistant `trusted_proxies`, HealthKit→VictoriaMetrics ingester, VictoriaMetrics, Grafana alert rules, Alertmanager, Portal, Smoke Test) |
| [`docs/OPTIONAL_SERVICES.md`](docs/OPTIONAL_SERVICES.md) | Toggleable optional services (Scrypted HKSV, Pushover critical alerts, Homebox, Wallos, OpenSpeedTest LAN speed test) with zero-resource teardown when disabled, setup, monitoring, and backups |
| [`docs/DNS.md`](docs/DNS.md) | AdGuard Home + Unbound DNSSEC/SSHFP setup, per-device bypasses, allowlists, split-DNS (`*.home.arpa`), and weekly blocked-DNS email reports |
| [`docs/BACKUPS.md`](docs/BACKUPS.md) | Encrypted multi-destination Restic backups (Cloudflare R2 + optional local USB/NAS target), integrity checks, restore drills, alerting, and restore procedures |
| [`docs/RUNBOOK.md`](docs/RUNBOOK.md) | **Day-2 cheat sheet:** `homelab` CLI quick reference, common maintenance tasks, and complete Alert → Diagnosis → Fix runbook |
| [`docs/DISASTER_RECOVERY.md`](docs/DISASTER_RECOVERY.md) | **Break-glass runbook:** Step-by-step full rebuild from a dead NVMe + fresh Ubuntu USB + Cloudflare R2, plus Hubitat `.lzf` and surgical SQLite restores |
| [`docs/SECRETS.md`](docs/SECRETS.md) | Managing, adding, rotating, and validating `hiera-eyaml` encrypted secrets and keys *(only needed if secrets are missing or being rotated)* |
| [`examples/site-config/README.md`](examples/site-config/README.md) | Starter site-config template, external private config repo layout, and quickstart commands |

---

## Quick Start

1. **Create your private site config** from [`examples/site-config/`](examples/site-config/README.md) and **install Ubuntu Server LTS & provision the host** following **[`docs/INSTALL.md`](docs/INSTALL.md)**.
2. **Verify everything end-to-end (or check day-to-day status via `homelab` CLI):**
   ```bash
   homelab test
   homelab status
   ```
3. **Validate local repo edits before pushing (macOS / CI):**
   ```bash
   ./scripts/validate.sh
   ```
