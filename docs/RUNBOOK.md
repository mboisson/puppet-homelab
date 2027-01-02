# Day-2 Operations Cheat Sheet & Alert Runbook

Quick reference for routine maintenance on the mini PC (`192.168.1.10`) and exact response steps when any alert fires. For full disaster recovery from a dead NVMe, see [`DISASTER_RECOVERY.md`](DISASTER_RECOVERY.md).

---

## 1. `homelab` CLI Quick Reference

Managed by `homelab::base` at `/usr/local/bin/homelab` (automatically invokes `sudo` when needed):

| Command | Purpose |
| :--- | :--- |
| `homelab status` | Show uptime, CPU temp, RAM/NVMe %, running containers, last backup age, active alerts & failed units |
| `homelab test` | Run end-to-end `homelab-smoke-test` (supports `--skip-external`, `--json`, `--strict`) |
| `homelab sync [--force]` | Pull GPG-verified commits from GitHub and run `puppet apply` now |
| `homelab backup` | Run an immediate Restic backup (supports `--check`, `--verify-restore`, `--snapshots`, `--target NAME`) |
| `homelab jobs [name] [run\|--status\|--logs]` | List configured periodic jobs and timer status, or run/inspect a specific job |
| `homelab hubitat-export` | Run the Hubitat Git exporter now (supports `--probe`, `--dry-run`, `--no-push`, `--hub NAME`) |
| `homelab hubitat-diag` | Run the Hubitat diagnostics suite now (supports `--status`, `--dry-run`, `--mode`, `--check`, `-v`) |
| `homelab nextcloud-occ <args>` | Run Nextcloud `occ` inside the container (e.g. `status`, `user:list`, `files:scan --all`) |
| `homelab updates` | Preview pending updates/health checks (`--dry-run` by default; pass `--send` to push alerts) |
| `homelab alert-test [critical\|warning\|info]` | Send a 2-minute self-resolving test alert through Alertmanager (`critical` tests Pushover + Gmail) |
| `homelab dns-report` | Preview the weekly blocked-DNS summary (`--dry-run` by default; pass `--send` to email) |
| `homelab speedtest` | Run an on-demand Cloudflare ISP speed & latency test |
| `homelab logs <service> [lines]` | Tail logs (`ha`, `ha-secondary`, `scrypted`, `homebox`, `wallos`, `speedtest`, `nextcloud`, `nextcloud-db`, `nextcloud-redis`, `sync`, `backup`, `hubitat-export`, `hubitat-diag`, `vm`, `vl`, `docker-logs`, `hubitat-logs`, `grafana`, `alerts`, `dns`, `caddy`, `cloudflared`, `unbound`, `hubitat`, `healthkit`, `smartd`, `router`) |

---

## 2. Common Day-2 Tasks

* **Mute / silence an alert temporarily:** Open `http://alerts.home.arpa` (LAN) or `https://grafana.example.com/alerting/silences` (remote) → **New Silence** → match `alertname` (or e.g. `randomized="true"` while hosting guests) and set a duration.
* **Enable / disable remote travel access:** Edit `homelab::remote_access` in [`data/homelab.yaml` / `data/services/*.yaml`](../data/homelab.yaml) (`true` when traveling, `false` at home), commit (GPG-signed or GitHub web/mobile UI), and push. Auto-deploy applies within 5 minutes (or run `homelab sync`).
* **Inspect travel-mode Caddy access logs:** `homelab logs caddy 100` (structured JSON access logs are emitted whenever `homelab::remote_access: true`).
* **Exempt a device from AdGuard ad-blocking (keeps DNSSEC + SSHFP):** Add it under `homelab::dns::bypass_clients` in [`data/homelab.yaml` / `data/services/*.yaml`](../data/homelab.yaml) and push (see [`DNS.md`](DNS.md)).
* **Allowlist a blocked domain:** Add it under `homelab::dns::allowlist_domains` in [`data/homelab.yaml` / `data/services/*.yaml`](../data/homelab.yaml) and push.
* **Update a Docker container manually:**
  ```bash
  # Replace <stack> with: homeassistant | scrypted | homebox | wallos | lan-speedtest | nextcloud
  sudo docker compose -f /opt/homelab/<stack>/compose.yml pull
  sudo docker compose -f /opt/homelab/<stack>/compose.yml up -d
  ```
* **Update pinned bare-metal binaries:** Bump `homelab::victoriametrics::version`, `homelab::victorialogs::version`, or `homelab::dns::version` in [`data/homelab.yaml` / `data/services/*.yaml`](../data/homelab.yaml), commit, and push.
* **Apply host hardware firmware updates (NVMe / UEFI / LVFS):** `sudo fwupdmgr refresh && sudo fwupdmgr get-updates && sudo fwupdmgr update`.
* **Verify Bluetooth dongle firmware & USB autosuspend:** `dmesg | grep -iE 'BCM|hci0|Bluetooth' | tail -n 15 && cat /sys/module/btusb/parameters/enable_autosuspend`.
* **Turn an optional service off (zero RAM & image removed, data preserved):** Set `homelab::<service>::enabled: false` (`victorialogs`, `scrypted`, `homebox`, `wallos`, `nextcloud`, `lan_speedtest`, or `homelab::alertmanager::pushover_enabled: false`) in [`data/homelab.yaml` / `data/services/*.yaml`](../data/homelab.yaml) and push (see [`OPTIONAL_SERVICES.md`](OPTIONAL_SERVICES.md)).
* **Name or ignore a new LAN device MAC:** Add the MAC under `homelab::lan_watch::known_devices` or `ignore_macs` in [`data/homelab.yaml` / `data/services/*.yaml`](../data/homelab.yaml) and push.
* **Add or rotate an encrypted secret:** Run `./scripts/edit-secrets.sh` on your Mac (see [`SECRETS.md`](SECRETS.md)).
* **Install local pre-push validation hook (Mac):** Run `./scripts/install-git-hooks.sh` so `./scripts/validate.sh` runs automatically before every `git push`.

---

## 3. Alert → Diagnosis → Fix Runbook

### Real-Time Grafana Alerts (VictoriaMetrics → Alertmanager)

| Alert | Severity | Likely Cause | First Diagnostic & Fix |
| :--- | :--- | :--- | :--- |
| `HomelabHostTempHigh` | Critical | Mini PC thermal throttling (>85°C for 5m) | Check dust/airflow and CPU hogs: `sensors && top -bn1 \| head -20`. |
| `HomelabMemoryUsageHigh` | Warning | RAM >90% for 10m | Check containers & processes: `docker stats --no-stream && ps aux --sort=-%mem \| head -15`. |
| `HomelabRootDiskHigh` | Critical | Root NVMe `/` >85% | Check big dirs & Docker layers: `df -h / && du -xhd2 /var/lib \| sort -hr \| head -15` and `docker system df`. |
| `HomelabFilesystemReadOnly` | Critical | Kernel remounted disk read-only (NVMe/FS I/O fault) | **Act immediately:** `journalctl -k -n 80 && sudo smartctl -a /dev/nvme0n1`. Verify R2 backup (`homelab backup --snapshots`) and prepare NVMe replacement per [`DISASTER_RECOVERY.md`](DISASTER_RECOVERY.md). |
| `HomelabContainerOomKilled` | Warning | Container hit its `mem_limit` | Check which container (`docker inspect <name> --format '{{.State.OOMKilled}}'`) and raise its `memory_limit` in `data/homelab.yaml` / `data/services/*.yaml`. |
| `HomelabContainerCrashLoop` | Warning | Container restarted >3× in 15m | Inspect crash trace: `homelab logs <container> 100`. |
| `HomelabSystemdUnitFailed` | Warning | A systemd service or timer failed | Run `systemctl --failed` and `journalctl -u <unit> -n 60 --no-pager`. |
| `HomelabClockSkew` | Warning | Host NTP offset >500ms (breaks DNSSEC/R2/Cloudflare) | Check `timedatectl status && timedatectl timesync-status`; restart `sudo systemctl restart systemd-timesyncd`. |
| `HomelabNvmeMediaErrors` | Critical | NVMe reported unrecovered media/integrity errors | Run `sudo smartctl -a /dev/nvme0n1`, run `homelab backup` immediately, and plan NVMe replacement. |
| `HomelabNvmeWearHigh` | Warning | NVMe rated endurance >=90% used | Check `sudo smartctl -a /dev/nvme0n1` (`Percentage Used` & `Available Spare`) and schedule a replacement SSD. |
| `HomelabBackupFailed` | Critical | Latest nightly Restic backup failed | Check `homelab logs backup 100`; re-run with `homelab backup` once R2/network issue clears. |
| `HomelabBackupStale` | Critical | No successful backup within `max_age_hours` (36h) | Check `systemctl status homelab-backup.timer` and `homelab logs backup 100`; trigger `homelab backup`. |
| `HomelabPuppetSyncFailed` | Warning | GitOps auto-deploy failed (GPG, pre-merge check, or Puppet apply) | Inspect `homelab logs sync 80`; fix the commit, GPG-sign, and push (auto-resolves on next clean run). |
| `HomelabIcmpTargetDown` | Critical | Router (`192.168.1.1`), AiMesh APs (`.4`/`.5`), Hubitat (`192.168.1.33`), Secondary OpenVPN (`10.8.0.2`), or WAN (`1.1.1.1`) unreachable | Ping from host (`ping -c3 <target>`); if `10.8.0.2`, check router OpenVPN tunnel; if `1.1.1.1`, check ISP modem. |
| `HomelabIcmpWarningTargetDown` | Warning | Non-critical LAN device unreachable (Reolink Home Hub/TrackMix, Apple TV, VoIP ATA, Ecowitt GW1200B) | Email-only alert (no Pushover). Ping device (`ping -c3 <target>`) and check power/Wi-Fi. |
| `HomelabHttpServiceDown` | Critical | Local HTTP service or Hubitat web UI failed health check | Run `homelab test --skip-external` and `homelab logs <service> 80`. |
| `HomelabDnsResolutionFailed` | Critical | AdGuard (`:53`) or Unbound (`:5335`) failed live UDP DNS query | Test directly: `dig @127.0.0.1 -p 53 home.home.arpa` and `dig @127.0.0.1 -p 5335 one.one.one.one`; inspect `homelab logs dns` / `homelab logs unbound`. |
| `HomelabHubitatScraperDown` | Warning | `hubitat2prom@primary` or `@secondary` scrape failed | Check `homelab logs hubitat 80` and `curl -s http://127.0.0.1:5000/info` (or `:5001`). |
| `HomelabRouterTempHigh` | Warning | ASUS RT-BE92U CPU temperature >85°C for 5m | Check router ventilation/airflow and load via `homelab logs router 50` or `http://routeur.home.arpa`. |
| `HomelabRouterRebooted` | Warning | ASUS RT-BE92U uptime dropped below 10m | Confirm whether a planned firmware update/reboot happened or check router syslog for crashes/power dips. |
| `HomelabRouterOpenVpnDown` | Critical | ASUS router OpenVPN server (`tun21`, Secondary bridge) down for 5m | Open `http://routeur.home.arpa` → VPN → VPN Server → OpenVPN and inspect server status/logs. |
| `HomelabRouterPptpEnabled` | Warning | ASUS router reported insecure PPTP VPN server enabled (`pptpd_enable=1`) | Open `http://routeur.home.arpa` → VPN → VPN Server → PPTP and disable it immediately (PPTP is cryptographically weak). |
| `HomelabRouterVpnClientsChanged` | Info | Active connected VPN client count changed on a router tunnel in the last 10m (disabled by default) | Check Network dashboard (`Clients VPN connectés` / `Utilisateurs VPN connectés`) to verify the connection/disconnection was expected. |
| `HomelabRouterAiMeshNodeDown` | Warning | One or more ASUS RP-AX58 AiMesh access points dropped offline (<2 online) | Check AiMesh node power/ethernet backhaul and status at `http://routeur.home.arpa` → AiMesh. |
| `HomelabHubitatZigbeeOffline` | Critical | Hubitat hub reported Zigbee radio offline (`0`) | Open `http://hubitat.home.arpa` → Settings → Zigbee Details (check hub power/heat; reboot hub if radio stalled). |
| `HomelabHubitatCpuHigh` | Warning | Hubitat 5-min load >2.0 for 15m | Open Hubitat → Logs → App Stats / Device Stats to spot a runaway app or chatty sensor. |
| `HomelabHubitatMemoryLow` | Warning | Hubitat free memory below threshold (150 MB) | Check Hubitat Logs; schedule a clean hub reboot from Hubitat Settings before it locks up. |
| `HomelabHubitatDiagnosticsRunnerFailed` | Warning | `homelab-hubitat-diagnostics` failed to execute or produce a valid JSON report | Run `homelab logs hubitat-diag 80` and `homelab hubitat-diag --dry-run`; verify SSH deploy key and `/var/lib/homelab-hubitat-export/repo`. |
| `HomelabHubitatDiagnosticsStale` | Warning | No Hubitat diagnostics run completed within `max_age_hours` (default 12h) | Check `systemctl status homelab-hubitat-diagnostics.timer` and run `homelab hubitat-diag`. |
| `HomelabIspSpeedtestFailed` | Warning | Periodic Cloudflare ISP speedtest failed | Re-run manually (`homelab speedtest --dry-run`) to confirm whether WAN or Cloudflare had a transient hiccup. |
| `HomelabIspDownloadSlow` | Warning | ISP download dropped below configured Mbps floor | Re-run `homelab speedtest --dry-run` and check router/modem signal levels. |
| `HomelabReolinkPollerFailed` | Warning | `homelab-reolink-stats` failed to poll a Reolink hub/NVR/camera for 10m | Run `homelab logs reolink 80` and verify IP, port, and API credentials in `secrets.eyaml`. |
| `HomelabReolinkStorageError` | Critical | Reolink SD/HDD reported unformatted, unmounted, or zero capacity | Check storage status in the Reolink app; reformat or replace the failing drive/card. |
| `HomelabReolinkChannelOffline` | Warning | A Reolink camera channel reported offline for 10m | Check camera power/Wi-Fi signal and Reolink Home Hub status (`homelab logs scrypted`). |
| `HomelabLogVolumeSpike` | Warning | Rolling 1h log volume exceeded 500 lines/h and 3× the 7d baseline for 15m | Inspect the listed `source`/`target` in VictoriaLogs (`https://logs.home.arpa`) and the Logs dashboard (`Anomalies de logs & Sécurité`). |
| `HomelabLogErrorBurst` | Warning | Rolling 1h error log count exceeded 20/h and 3× the 7d baseline for 10m | Filter `level:="error"` for the listed `source`/`target` in VictoriaLogs and check recent changes or restarts. |
| `HomelabHubitatEmitterRunaway` | Warning | A single Hubitat app/device emitted >1,000 log lines/h for 15m | Open the listed device/app on Hubitat and disable `descriptionText` / debug logging or adjust its reporting threshold. |
| `HomelabLogNewErrorSignature` | Warning | Recurring normalized error pattern appeared in the last 1h that was absent from the prior 24h | Run `journalctl -u homelab-log-stats -n 50` to inspect the normalized sample message(s), then drill into VictoriaLogs. |
| `HomelabAuthFailureBurst` | Warning | More than 10 failed login/auth attempts in 1h on `ssh` or `router` | Inspect `journalctl -u ssh -n 50` or router syslog in VictoriaLogs; block offending IPs if unexpected. |
| `HomelabUfwBlockSpike` | Warning | More than 30 non-multicast `[UFW BLOCK]` packets in 1h (excludes `ff02::`/SSDP/mDNS) | Check `homelab_ufw_block_distinct_srcs_1h` and filter `SYSLOG_IDENTIFIER:="kernel" "[UFW BLOCK]"` in VictoriaLogs. |
| `HomelabCaddyAuthErrorBurst` | Warning | Caddy logged more than 30 HTTP `401`/`403`/`429` responses in 1h | Inspect `journalctl -u caddy -n 50` / VictoriaLogs for misconfigured clients or external/LAN scanning. |

### Push-Based Host, Security & Update Alerts

| Alert | Severity | Likely Cause | First Diagnostic & Fix |
| :--- | :--- | :--- | :--- |
| `HomelabSmartdAlert` / `HomelabSmartDriveError` / `HomelabDiskIoError` | Critical | `smartd`, daily SMART scan, or kernel journal caught drive/FS errors | Run `sudo smartctl -a /dev/nvme0n1 && journalctl -k -n 80`, run `homelab backup`, and replace drive if errors persist. |
| `HomelabFailedSystemdUnit` / `HomelabDiskSpaceHigh` / `HomelabZfsPoolDegraded` | Critical | Daily `homelab-update-check` detected failed unit, full disk, or degraded ZFS pool | Run `homelab updates` and inspect the listed unit/mount/pool. |
| `HomelabBackupIssue` / `HomelabHubitatBackupIssue` / `HomelabRouterBackupIssue` | Critical / Warning | Restic backup/restore drill failed, Hubitat `.lzf` failed, or ASUS router SSH backup failed | Run `homelab logs backup 100` or `homelab backup --verify-restore`; verify Hubitat / router SSH reachability. |
| `HomelabHubitatExportIssue` | Warning | Daily Hubitat Git export (`homelab-hubitat-export`) failed or went stale (>36h) | Run `homelab logs hubitat-export 80` and `homelab hubitat-export --probe`; verify Hub Login Security credentials (`homelab::hubitat_hubs`) and GitHub write deploy key (`homelab::hubitat_export::deploy_key_content`). |
| `HomelabHubitatDiagnosticsIssue` | Warning | Periodic Hubitat static/behavioral diagnostics reported failing rule or runtime checks | Run `homelab hubitat-diag --status` to inspect failing rule IDs and details; silence or add deferred checks to `homelab::hubitat_diagnostics::ignored_checks`. |
| `HomelabRouterSecurityIssue` | Warning | ASUS router has UPnP enabled, WAN HTTP/SSH enabled, or an unexpected NAT `VSERVER` port-forward | Inspect `http://routeur.home.arpa` → WAN → Virtual Server / Administration → System; add intentional rules to `homelab::router::allowed_vserver_ports`. |
| `HomelabDomainExpiring` | Warning / Critical | `example.com` RDAP expiry within 30d (critical <=14d) | Renew domain registration at your registrar. |
| `HomelabKeyExpiring` | Warning / Critical | GPG signing key in `keys/allowed-signers.asc` or `keys/public_key.pkcs7.pem` expiring within 30d | Extend GPG expiry (`gpg --edit-key`), re-export `keys/allowed-signers.asc`, commit & push; or rotate eyaml keys per [`SECRETS.md`](SECRETS.md). |
| `HomelabRemoteAccessEnabled` | Warning | `homelab::remote_access: true` left on >7 days | If you are back home, flip `homelab::remote_access: false` in [`data/homelab.yaml` / `data/services/*.yaml`](../data/homelab.yaml) and push. |
| `HomelabNewLanDevice` | Info | Unseen MAC address joined the LAN | Identify the device (note `randomized="true"` for iOS/macOS Private Wi-Fi); add permanent devices to `homelab::lan_watch::known_devices`. |
| `HomelabSshLogin` | Info | Interactive SSH session opened on the mini PC | Confirm the source IP and username are yours; if unexpected, inspect `journalctl -u ssh -n 50` and rotate SSH keys immediately. |
| `HomelabRebootRequired` | Warning | Kernel or core library security patch needs a reboot | Run `sudo reboot` at a convenient time, then verify with `homelab test`. |
| `HomelabBluetoothHealthIssue` | Warning | Missing kernel/BT firmware patch, unpatched Broadcom ROM (`build 0000`), USB autosuspend drift, or BLE L2CAP frame corruption / HCI timeouts | Check `dmesg \| grep -iE 'firmware\|bluetooth\|bcm\|hci'` and `cat /sys/module/btusb/parameters/enable_autosuspend`; ensure firmware blob exists in `/lib/firmware/` and run `homelab sync`. |
| `HomelabFirmwareUpdatesAvailable` | Warning | LVFS (`fwupd`) hardware firmware (NVMe/UEFI/USB), pinned Bluetooth `.hcd` patch, or `linux-firmware`/microcode APT update available | Run `homelab updates`; apply LVFS updates via `sudo fwupdmgr get-updates && sudo fwupdmgr update` or bump `homelab::bluetooth::firmware_files` in `data/homelab.yaml` / `data/services/*.yaml`. |
| `HomelabAppUpdatesAvailable` / `HomelabAptPackagesPending` | Warning | Newer Docker image, VictoriaMetrics/AdGuard release, or APT package available | Run `homelab updates` for the exact update commands. |
