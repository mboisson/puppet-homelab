# Architecture & Implementation Details

Under-the-hood details of how Puppet provisions and integrates each service on the Ubuntu LTS host. None of these require manual setup—Puppet manages all of them automatically.

---

## 1. Home Assistant (`homelab::homeassistant`)

Managed by [`homelab::homeassistant`](../site-modules/homelab/manifests/homeassistant.pp) via Docker Compose (`/opt/homelab/homeassistant/compose.yml`):

* **Multiple isolated containers** (any number of entries under `homelab::homeassistant::instances`, for example):
  * `homeassistant` (Primary): `network_mode: host` on `:8123` with `/run/dbus` mounted for Bluetooth/BLE discovery.
  * `homeassistant-secondary` (Secondary, and any additional instances): bridge-networked on distinct ports (e.g. `:9000`), optionally reachable over extra subnets/VPNs.
* **Automated `trusted_proxies`:** Home Assistant rejects reverse-proxied requests unless `use_x_forwarded_for` and `trusted_proxies` are configured. Puppet deploys `http_homelab.yaml` inside every configured instance's config directory (e.g., `/var/lib/homeassistant/<name>/`) and runs `/usr/local/sbin/ha-ensure-trusted-proxies` to ensure `use_x_forwarded_for: true` and `trusted_proxies` (`127.0.0.1`, `::1`, `172.16.0.0/12`) are present in `configuration.yaml` without disturbing existing `!include`/`!secret` tags or other `http:` keys, restarting the container only if updated.

---

## 2. Health Auto Export → VictoriaMetrics (`homelab::healthkit`)

Managed by [`homelab::healthkit`](../site-modules/homelab/manifests/healthkit.pp) as `healthkit-ingester@primary` on `:5353` (running under its own isolated `healthkit` system user/group):

* Deploys your customized fork [`youruser/Healthkit-influxdb-grafana`](https://github.com/youruser/Healthkit-influxdb-grafana), which normalizes metric/workout names to `snake_case` (`inflection.underscore`), falls back to `endDate` for interval metrics, extracts full workout tags/nested dicts/lists plus GPS routes, and uses `influxdb-client` driven by environment variables (`INFLUXDB_URL`, `INFLUXDB_BUCKET`, `INFLUXDB_ORG`).
* Writes InfluxDB v2 line protocol directly to VictoriaMetrics (`POST http://127.0.0.1:8428/api/v2/write?bucket=health_primary`), which VictoriaMetrics accepts natively (no token needed) and maps into the `db="health_primary"` label (queryable in Grafana PromQL via `{db="health_primary"}`).
* Served via Gunicorn (`--timeout 120`) instead of Flask's development server, with a lightweight `GET /health` endpoint.
* In **Health Auto Export** on iOS, set the REST API URL to `http://<mini-pc-ip>:5353/collect` (LAN) or `https://health.example.com/collect` (when [remote access](REMOTE_ACCESS.md) is enabled).

---

## 3. VictoriaMetrics (`homelab::victoriametrics`)

Managed by [`homelab::victoriametrics`](../site-modules/homelab/manifests/victoriametrics.pp) as a hardened bare-metal systemd service (`victoriametrics`) on `:8428` with `100y` retention:

* Replaces both Prometheus (scraping `127.0.0.1:5000` and `127.0.0.1:5001` via `/etc/victoriametrics/scrape.yml`) and InfluxDB (ingesting HealthKit data via the InfluxDB line-protocol endpoint).
* Bootstrapped from `homelab::victoriametrics::version` and automatically updated weekly across `v1.x` releases (`auto_update: true` by default; set `auto_update: false` to stay pinned — see [Security & Updates](SECURITY.md)).
* `/usr/local/sbin/victoriametrics-update` downloads the official GitHub release tarball, verifies its SHA-256 checksum, swaps the `/usr/local/bin/victoria-metrics-prod` symlink atomically, restarts the service, and retains the previous versioned binary in `/usr/local/bin/` for rollback.

---

## 4. Grafana OSS (`homelab::grafana`)

Managed by [`homelab::grafana`](../site-modules/homelab/manifests/grafana.pp) as a bare-metal systemd service (`grafana-server`) on `:3000`:

* Installed from the official `apt.grafana.com` repository (automatically patched by `unattended-upgrades`).
* Auto-provisions the local `VictoriaMetrics` datasource (`/etc/grafana/provisioning/datasources/victoriametrics.yml`).
* Provisions the `secondary` Grafana admin user via the HTTP Admin API (`/usr/local/sbin/grafana-provision-users`); his initial password is set once on creation and is not overwritten if he changes it later.
* Configures Grafana 12 native bidirectional Git Sync with `youruser/grafana-dashboards` via `/usr/local/sbin/grafana-provision-gitsync` (see [Auto-Deploy & Git Sync](AUTODEPLOY.md)).
* Reuses the encrypted Gmail SMTP credentials from `homelab::update_alerts` (`GF_SMTP_*` in `/etc/grafana/homelab.env`) when `homelab::grafana::enable_smtp: true`, enabling Grafana Alerting emails with zero duplicated secrets.

---

## 5. Hubitat2Prom (`homelab::hubitat2prom`)

Managed by [`homelab::hubitat2prom`](../site-modules/homelab/manifests/hubitat2prom.pp) as templated systemd services (`hubitat2prom@<name>`, e.g., `primary` on `:5000`, `secondary` on `:5001`, or any additional hubs) running as the unprivileged `homelab` user:

* Combines the Python venv and `templates/` from public `youruser/hubitat2prom` with `app.py` and shared `HE_METRICS` (`.env`) pulled from private `youruser/hubitat2prometheus` into `/opt/hubitat2prom-runtime/` (see [Auto-Deploy & Git Sync](AUTODEPLOY.md)).
* Per-instance Maker API URLs and encrypted tokens are injected via root-owned `0640` systemd environment files (`/etc/hubitat2prom/<instance>.env`).

---

## 6. Host & Network Monitoring (`homelab::monitoring`)

Managed by [`homelab::monitoring`](../site-modules/homelab/manifests/monitoring.pp) using Ubuntu's APT-packaged exporters (automatically patched by `unattended-upgrades`), bound strictly to `127.0.0.1` so no additional ports are exposed on the LAN:

* **`prometheus-node-exporter` (`127.0.0.1:9100`):** Exposes mini PC CPU temperatures (`node_hwmon_temp_celsius`), RAM/swap, NVMe disk I/O and filesystem usage, network stats, and systemd unit states (`--collector.systemd`).
* **`prometheus-blackbox-exporter` (`127.0.0.1:9115`):** Sandboxed with `ProtectSystem=strict` and only `CAP_NET_RAW` for ICMP ping probes. Scraped by VictoriaMetrics via `blackbox_icmp` (router, configured Hubitat hubs, optional VPN bridge, and WAN `1.1.1.1`), `blackbox_http` (every Home Assistant instance, Grafana `/api/health`, every Hubitat2Prom scraper, enabled optional services, and configured Hubitat web UIs), and `blackbox_dns_local` / `blackbox_dns_recursive` (active UDP DNS queries against AdGuard Home `:53` and Unbound `:5335`).
* **Grafana dashboards & alerts:** All 12 dashboards (including `homelab-overview.json`, your 10 Hubitat dashboards, and the PromQL `sante.json` Apple Health dashboard, all wired to `uid: homelab-victoriametrics`) live in your private `youruser/grafana-dashboards` repository (`dashboards/` path) and auto-sync into Grafana via Grafana 12 Git Sync. Ready-made declarative alert rules (21 rules total) are auto-provisioned in `/etc/grafana/provisioning/alerting/homelab-rules.yml` (CPU temp > 85°C, RAM > 90%, root disk > 85%, read-only filesystem remounts, container OOM/crash-loop, failed systemd units, host clock skew > 0.5s, NVMe media errors & wear >= 90%, Restic backup failure & staleness, GitOps auto-deploy failure, ICMP unreachable, HTTP & DNS resolution probe failures, Hubitat2Prom scrape down, Hubitat Zigbee offline / high CPU / low memory, ISP speedtest failure, and optional minimum ISP download Mbps) and routed directly into `homelab::alertmanager` via `alertmanagersChoice: external`.
* **Dead-man's-switch heartbeat (`homelab-heartbeat.timer`):** Optional external liveness check (e.g., free [Healthchecks.io](https://healthchecks.io) ping URL encrypted in `data/secrets.eyaml` as `homelab::monitoring::heartbeat_url`). Pings every 5 minutes so you are alerted from *outside* your home if the mini PC loses power, internet, or locks up. Stays disabled until configured.
* **ISP speed & latency monitor (`homelab-speedtest.timer`):** Runs every 6 hours as the unprivileged `prometheus` user (0 MB RAM between runs), measuring download/upload throughput, median RTT latency, and jitter against `speed.cloudflare.com` and exporting Prometheus metrics (`isp_speedtest_download_bps`, `isp_speedtest_upload_bps`, `isp_speedtest_latency_ms`, `isp_speedtest_jitter_ms`) into `/var/lib/prometheus/node-exporter/isp_speedtest.prom` for VictoriaMetrics + Grafana. Test anytime with `sudo /usr/local/sbin/homelab-speedtest --dry-run`.
* **Docker container RAM, CPU, OOM & restart exporter (`homelab-docker-stats.timer`):** Runs every minute with 0 MB idle RAM between runs (`/usr/local/sbin/homelab-docker-stats`), exporting `homelab_container_memory_bytes`, `homelab_container_memory_limit_bytes`, `homelab_container_cpu_percent`, `homelab_container_running`, `homelab_container_restarts_total`, and `homelab_container_oom_killed` to `/var/lib/prometheus/node-exporter/docker_containers.prom`. Powers both the **Docker Containers** row in Grafana's **Homelab Overview** dashboard and the declarative `HomelabContainerOomKilled` and `HomelabContainerCrashLoop` Grafana alerts.
* **NVMe & SATA SMART health exporter (`homelab-smart-stats.timer`):** Runs every 15 minutes with 0 MB idle RAM between runs (`/usr/local/sbin/homelab-smart-stats`, skipping standby SATA spindles), exporting `homelab_disk_smart_passed`, `homelab_disk_temperature_celsius`, `homelab_disk_power_on_hours`, `homelab_nvme_percentage_used`, `homelab_nvme_available_spare_percent`, `homelab_nvme_media_errors_total`, `homelab_nvme_critical_warning`, and `homelab_ata_unhealthy_sectors_total` to `/var/lib/prometheus/node-exporter/smart_health.prom`. Powers real-time NVMe alerts and the Startpage Portal wear readout.
* **ASUS RT-BE92U router integration (`homelab::router`, `homelab-router-stats.timer`):** Runs every minute over LAN-only key-based SSH (`192.168.1.1`, pinned host key, 0 MB idle RAM) locked down via Dropbear `restrict,command="/bin/sh /jffs/homelab-probe.sh"` (using [`scripts/router-homelab-probe.sh`](../scripts/router-homelab-probe.sh) to enforce source IP `192.168.1.10` and permit only 5 fixed read-only/backup tokens—zero interactive shell). Exports WAN (`vlan4094`), LAN (`br0`/`br52`), OpenVPN (`tun21`), and WireGuard (`wgs1`) counters, CPU & tri-band Wi-Fi temperatures/clients, RAM, uptime, and DHCP leases to `router.prom` (feeding `HomelabRouterTempHigh`, `HomelabRouterRebooted`, and `HomelabRouterOpenVpnDown`); caches DHCP hostnames for `homelab-lan-watch`; pulls nightly encrypted `nvram.cfg` + `nvram-show.txt` + `/jffs` backups into Restic (`homelab-backup-router`); and audits UPnP, WAN HTTP/SSH, unexpected NAT `VSERVER` port-forwards, and ASUS firmware updates (`webs_state_flag`) in `homelab-update-check`. Gracefully skips until the dedicated router SSH key is provisioned.
* **Dynamic SSH login status banner (`/etc/update-motd.d/99-homelab`):** Managed by `homelab::base` (`enable_ssh_motd: true`, 0 MB idle RAM), printing a compact summary of uptime, CPU temp, RAM/NVMe usage, running containers, last Restic backup age, active unsilenced Alertmanager alerts, and `remote_access` mode whenever you SSH in.

---

## 7. LAN New-Device Detector (`homelab::lan_watch`)

Managed by [`homelab::lan_watch`](../site-modules/homelab/manifests/lan_watch.pp) as a hardened oneshot systemd timer (`homelab-lan-watch.timer`, every 5 minutes, 0 MB RAM between runs, sandboxed with `ProtectSystem=strict` and only `CAP_NET_RAW`):

* **Auto-detected LAN ARP scan:** Uses Ubuntu APT `arp-scan` on the default-route IPv4 interface (never scanning Docker bridges) to discover active LAN MACs, IPs, IEEE OUI hardware vendors, and reverse-DNS hostnames.
* **Clean first-run baseline & private MAC awareness:** On first run, records all currently connected LAN devices into `/var/lib/homelab-lan-watch/known_devices.json` and sends a single baseline inventory email (controlled by `email_baseline`). Subsequent runs send one batched Gmail SMTP alert (reusing `/etc/homelab/update-alerts.json`) only when a genuinely unseen MAC joins the LAN—and retries automatically on the next scan if SMTP is temporarily unreachable. Locally-administered / randomized MACs (iOS/Android/macOS Private Wi-Fi Address) are explicitly tagged and can be muted via `homelab::lan_watch::ignore_randomized_macs: true`.
* **Declarative labels & Grafana metrics:** Friendly names and exclusions live in `homelab::lan_watch::known_devices` and `ignore_macs` in [`data/homelab.yaml` / `data/services/*.yaml`](../data/homelab.yaml). Exports `lan_devices_online_total`, `lan_devices_known_total`, `lan_devices_new_total`, and `lan_devices_scan_success` to `/var/lib/prometheus/node-exporter/lan_devices.prom` for VictoriaMetrics + Grafana.
* **CLI helpers:**
  * `sudo /usr/local/sbin/homelab-lan-watch --list` — show all known devices with live online/idle status.
  * `sudo /usr/local/sbin/homelab-lan-watch --dry-run` — preview a scan without saving state or emailing.
  * `sudo /usr/local/sbin/homelab-lan-watch --reset-baseline` — re-baseline the LAN silently.

---

## 8. LAN Startpage Portal (`homelab::portal`)

Managed by [`homelab::portal`](../site-modules/homelab/manifests/portal.pp) and served directly by Caddy at `http://home.home.arpa` (strictly LAN-only, never exposed through `cloudflared`, 0 MB extra RAM):

* **Declarative service directory:** Grouped cards (`Home Automation`, `Observability & Telemetry`, `Network & DNS`) are rendered from `homelab::portal::sections` in [`data/homelab.yaml` / `data/services/*.yaml`](../data/homelab.yaml) into `/var/www/homelab-portal/config.json`, with instant `/` keyboard filtering and a light/dark theme toggle.
* **Live telemetry & probe status:** Caddy proxies strictly `GET /api/vm/query` → `http://127.0.0.1:8428/api/v1/query` (read-only), powering a live header strip (CPU temp, load, systemd unit health, RAM/NVMe usage, Cloudflare ISP speedtest, WAN & Secondary OpenVPN bridge ping, active LAN device count, and uptime) plus live green/red status dots and latency badges on every service card.
* **Automatic split-DNS:** [`homelab::dns`](../site-modules/homelab/manifests/dns.pp) automatically adds an AdGuard Home rewrite for `home.home.arpa` pointing to the mini PC's LAN IP whenever `homelab::portal::enabled` and `homelab::dns::split_dns_enabled` are true.
* **Live alerts banner:** Queries `/api/alerts` (read-only Caddy proxy to Alertmanager's `/api/v2/alerts`) and displays an active alerts banner whenever unsilenced alerts are firing, with a direct link to open and silence them.

---

## 9. Unified Alerting & Silences (`homelab::alertmanager`)

Managed by [`homelab::alertmanager`](../site-modules/homelab/manifests/alertmanager.pp) using Ubuntu APT `prometheus-alertmanager` (auto-patched by `unattended-upgrades`, ~15 MB RAM, bound strictly to `127.0.0.1:9093`, cluster gossip disabled, sandboxed via systemd drop-in):

* **LAN dashboard + authenticated remote access:** Accessible directly on LAN at `http://alerts.home.arpa` (LAN-only, never exposed unauthenticated via `cloudflared`) and auto-provisioned as a Grafana Alertmanager datasource (`handleGrafanaManagedAlerts: true`), so you can inspect and create timed **Silences** (mute any alert by name/label for hours or days) either on LAN or remotely through authenticated Grafana (`https://grafana.example.com/alerting/silences`).
* **Unified routing for all alert sources:**
  * **Grafana Alerting:** Metric-based rules (host temps, probes, OpenVPN bridge, ISP speeds).
  * **`homelab-update-check`:** Pushes individual silenceable alerts (`HomelabFailedSystemdUnit`, `HomelabDiskSpaceHigh`, `HomelabSmartDriveError`, `HomelabBackupIssue`, `HomelabRebootRequired`, `HomelabAppUpdatesAvailable`, `HomelabAptPackagesPending`) and automatically resolves cleared alerts.
  * **`homelab-lan-watch`:** Pushes `HomelabNewLanDevice` alerts tagged with `mac`, `ip`, and `randomized` labels (so you can silence all new LAN devices while hosting guests, or mute `randomized="true"` directly from the UI).
* **Centralized Gmail SMTP + Pushover + resilient fallback:** Reuses the encrypted Gmail SMTP credentials from `homelab::update_alerts` (`24h` repeat for `critical`, `7d` for `warning`, no `[RESOLVED]` spam for `info`), and optionally fans out `critical` alerts to **Pushover** (`homelab::alertmanager::pushover_enabled`, with iOS Critical Alerts support; see [`docs/OPTIONAL_SERVICES.md`](OPTIONAL_SERVICES.md)) once `pushover_user_key` and `pushover_api_token` are added to `data/secrets.eyaml`. If Alertmanager is ever unreachable, both `homelab-update-check` and `homelab-lan-watch` automatically fall back to direct Gmail SMTP so critical alerts are never lost.

---

## 10. Post-Deploy Smoke Test (`homelab::smoke_test`)

Managed by [`homelab::smoke_test`](../site-modules/homelab/manifests/smoke_test.pp) using zero background RAM:

* Renders all expected services, timers, Docker containers, HTTP health URLs, local `*.home.arpa` routes, DNS/DNSSEC ports, firewall settings, and enabled backup targets from Hiera into `/etc/homelab/smoke-test.json`.
* Installs `/usr/local/sbin/homelab-smoke-test` (plus `bind9-dnsutils` for `dig`) to verify the entire stack in one command (`sudo /usr/local/sbin/homelab-smoke-test`), including DNSSEC `AD` bit validation, `dnssec-failed.org` `SERVFAIL` rejection, `SSHFP` passthrough, ad-blocking, Portal read-only proxy enforcement (`POST` rejected), `UFW` + `DOCKER-USER`, and backup freshness. Supports `--skip-external`, `--json`, and `--strict`.
