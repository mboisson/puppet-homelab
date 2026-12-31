# Security, Hardening, Updates & Email Alerts

Managed by [`homelab::hardening`](../site-modules/homelab/manifests/hardening.pp), [`homelab::firewall_rule`](../site-modules/homelab/manifests/firewall_rule.pp), and [`homelab::update_alerts`](../site-modules/homelab/manifests/update_alerts.pp). Configuration flags live in [`data/homelab.yaml` / `data/services/*.yaml`](../data/homelab.yaml).

---

## 1. OS Slimming

* **Purges `snapd` permanently:** Removes `snapd`, cleans `/snap`, `/var/snap`, `/var/lib/snapd`, `/var/cache/snapd`, and `/usr/lib/snapd`, and writes `/etc/apt/preferences.d/nosnap.pref` (pin priority `-10`) so APT never reinstalls it.
* **Removes unused server packages:** Purges `cloud-init`, `multipath-tools`, `modemmanager`, `apport`, `whoopsie`, `landscape-common`, VM guest agents, `cups`, `rpcbind`, etc., then runs `apt-get autoremove --purge` and `apt-get clean`.
* **System hygiene:** Disables `motd-news` (`/etc/default/motd-news`) and caps `systemd-journald` disk usage at `200M` (`homelab::hardening::journal_max_use`).

---

## 2. Kernel & Sysctl Hardening

* **Kernel module blacklist (`/etc/modprobe.d/99-homelab-hardening.conf`):** Blocks unused filesystems (`cramfs`, `freevxfs`, `jffs2`, `hfs`, `hfsplus`, `udf`, `squashfs`), obscure network protocols (`dccp`, `sctp`, `rds`, `tipc`), and unused buses (`firewire-core`, `thunderbolt`) using `install <mod> /bin/false` + `blacklist`, then rebuilds initramfs.
  * Keeps `bluetooth` and `btusb` enabled when `homelab::enable_bluetooth: true` (required for Home Assistant BLE).
  * Keeps `usb-storage` enabled unless `homelab::hardening::blacklist_usb_storage: true`.
* **Docker-safe CIS sysctls (`/etc/sysctl.d/99-homelab-hardening.conf`):** Hardens kernel and network defaults while keeping `net.ipv4.ip_forward` intact for Docker bridge networking, and sets `vm.swappiness = 10` (paired with `fstrim.timer`) to reduce NVMe SSD wear.
* **Docker daemon reliability (`/etc/docker/daemon.json`):** Enables `live-restore: true` (so unattended Docker Engine security upgrades don't interrupt Home Assistant containers) and caps container JSON logs (`10m` × 3 files).
* **Core dumps disabled:** `/etc/security/limits.d/99-homelab-no-coredumps.conf` sets `hard/soft core 0`.
* **Hardware watchdog (`/etc/systemd/system.conf.d/99-homelab-watchdog.conf`):** Arms `RuntimeWatchdogSec=30s` and `RebootWatchdogSec=10min` (`homelab::hardening::enable_watchdog: true`) so a kernel freeze or panic automatically hard-reboots the mini PC instead of leaving it hung indefinitely.

---

## 3. Admin User, SSH, Firewall & Fail2ban

* **Admin user (`homelab::base`):** Creates `admin` (in `sudo` and `docker`, with passwordless sudo and your `ssh-ed25519` key in `/home/admin/.ssh/authorized_keys`) **before** `homelab::hardening` locks down SSH.
* **OpenSSH (`/etc/ssh/sshd_config.d/00-homelab-hardening.conf`):** Uses `00-` prefix to take precedence over Ubuntu's `50-cloud-init.conf`. Disables root login and password authentication (key-only SSH).
* **SSH login alerts (`pam_exec`):** `/usr/local/sbin/homelab-ssh-login-alert` (`homelab::hardening::enable_ssh_login_alerts: true`) runs non-blocking via double-fork on every interactive `sshd` session open and pushes an instant `HomelabSshLogin` alert (user + source IP) into Alertmanager (with Gmail SMTP fallback).
* **Host firewall (`ufw`):** Default `deny incoming` / `allow outgoing`, with rate-limited SSH and full LAN access for `192.168.1.0/24` (`homelab::hardening::lan_cidr`) plus any optional `homelab::hardening::trusted_vpn_cidrs` (e.g., personal IPSec or WireGuard client subnets, which are also trusted by `DOCKER-USER` and Caddy local vhosts).
* **Service-owned firewall rules (`homelab::firewall_rule`):** Each service or instance declares its own extra `allowed_cidrs` in `data/homelab.yaml` / `data/services/*.yaml`. By default, remote OpenVPN LAN (`192.168.1.0/24`) is allowed **only** on:
  * Grafana (`3000`)
  * `hubitat2prom@primary` (`5000`) and `hubitat2prom@secondary` (`5001`)
  * VictoriaMetrics (`8428`)
  * Home Assistant Secondary (`9000`)
  * **Docker bridge enforcement (`homelab-docker-firewall.service`):** Populates the `DOCKER-USER` iptables chain so bridge-mode containers (which normally bypass UFW) only accept traffic from localhost, `192.168.1.0/24`, and each instance's explicitly configured `allowed_cidrs` (e.g., `192.168.1.0/24` on port `9000`).
* **Service & container isolation:**
  * Separate unprivileged system accounts per daemon (`victoriametrics`, `grafana`, `caddy`, `cloudflared`, `healthkit`, and `homelab` for `hubitat2prom`), with `/etc/hubitat2prom/deploy_key` restricted to `0600 root:root` and `/etc/caddy/Caddyfile` to `0640 root:caddy` (`show_diff: false`).
  * Hardened systemd sandboxing (`NoNewPrivileges`, `ProtectSystem=strict`, `ProtectHome`, `PrivateTmp`, `ProtectKernel*`, `RestrictSUIDSGID`, `LockPersonality`, empty `CapabilityBoundingSet`) across `victoriametrics`, `cloudflared`, `hubitat2prom@`, and `healthkit-ingester@`.
  * Home Assistant containers run without `privileged: true` (`no-new-privileges:true`, `pids_limit: 512`, granting only `NET_ADMIN`/`NET_RAW` when `mount_dbus: true`); optional containers cap PIDs (`128`–`512`) and drop all Linux capabilities where supported (`homebox`, `openspeedtest`).
  * **Caddy security headers & travel-mode access logs:** All local and public Caddy vhosts strip the `Server` header and set `X-Content-Type-Options: nosniff` and `Referrer-Policy: no-referrer`. When `homelab::remote_access: true`, `*.example.com` vhosts also emit structured JSON access logs to `journald` (`journalctl -u caddy`, size-capped to `200M`).
  * **Listening-port drift audit:** `homelab-smoke-test` inspects `ss -tlnH` to verify that all loopback-only services (`Alertmanager`, `node_exporter`, `blackbox_exporter`, `Unbound`, `Homebox`, `Wallos`, `OpenSpeedTest`) stay strictly on `127.0.0.1` / `::1` and flags any unexpected non-ephemeral exposed TCP port.
* **Fail2ban:** Enabled on `sshd` (`/etc/fail2ban/jail.d/99-homelab-sshd.conf`, systemd backend, 5 retries / 10m window / 1h ban).

---

## 4. Automatic Security Updates & Opt-In App Updates

### OS & Third-Party APT Security Updates (`unattended-upgrades`)

* Enabled daily via `apt-daily.timer` and `apt-daily-upgrade.timer` (`/etc/apt/apt.conf.d/20auto-upgrades` and `/etc/apt/apt.conf.d/51homelab-unattended-upgrades`).
* Automatically installs **Ubuntu security updates** (`${distro_id}:${distro_codename}-security`) plus updates from the configured third-party APT repositories (`homelab::hardening::unattended_extra_origins`):
  * `site=apt.grafana.com` (Grafana)
  * `site=download.docker.com` (Docker Engine & Compose)
  * `site=dl.cloudsmith.io` (Caddy)
  * `site=pkg.cloudflare.com` (`cloudflared`)
  * `site=apt.voxpupuli.org` (OpenVox)
* Removes unused kernel packages and dependencies automatically.
* **No automatic reboot by default** (`homelab::hardening::unattended_auto_reboot: false`). Flip it to `true` in `data/homelab.yaml` / `data/services/*.yaml` to reboot automatically at `unattended_auto_reboot_time` (`04:00`).

### Application Auto-Updates (Safe Defaults vs. Opt-In)

Low-risk, rollback-safe, or major-version-pinned services have weekly Sunday auto-update timers **enabled by default** (and are automatically omitted from daily manual update reminders while enabled):

* **VictoriaMetrics (`homelab::victoriametrics::auto_update: true`):** `victoriametrics-update.timer` (`Sun *-*-* 03:00:00`) downloads the latest `v1.x` release with SHA-256 verification and keeps the previous binary for rollback. Set `false` to stay pinned to `version`.
* **VictoriaLogs (`homelab::victorialogs::auto_update: true`):** `victorialogs-update.timer` (`Sun *-*-* 03:15:00`) updates `v1.x` binaries with SHA-256 verification and previous-binary rollback (when `homelab::victorialogs::enabled: true`).
* **OpenSpeedTest (`homelab::lan_speedtest::auto_update: true`):** `lan-speedtest-update.timer` (`Sun *-*-* 04:30:00`) updates the stateless speedtest container (when enabled).
* **Nextcloud (`homelab::nextcloud::auto_update: true`):** `nextcloud-update.timer` (`Sun *-*-* 04:45:00`) pulls minor/security point releases within the pinned major tags (`nextcloud:35-apache`, `postgres:16-alpine`, `redis:7-alpine`) without ever skipping major versions (when enabled).

Services with higher breaking-change or availability risk keep auto-updates **off by default** and alert you via `homelab-update-check` instead:

* **Home Assistant (`homelab::homeassistant::auto_update: false`):** Flip to `true` to enable `homeassistant-update.timer` (`Sun *-*-* 03:30:00`).
* **Scrypted, Homebox & Wallos (`auto_update: false`):** Unpinned `:latest` containers stay manual by default; flip `homelab::<service>::auto_update: true` to opt in.
* **AdGuard Home (`homelab::dns::version`):** Pinned manually so a DNS update never interrupts LAN internet unattended.

---

## 5. Daily Health, Update & Reboot Email Alerts (`homelab::update_alerts`)

A daily systemd timer (`homelab-update-check.timer`, `08:00` with up to 10 min jitter) runs `/usr/local/sbin/homelab-update-check` and sends a consolidated SMTP email only when action is needed:

1. **Failed systemd units:** Checks `systemctl --failed` (catches failed auto-deploys, scrapers, or daemons).
2. **Disk usage:** Alerts when `/` (or any configured path in `disk_paths`) reaches `disk_warn_percent` (default `85%`).
3. **Multi-layer drive, NVMe & filesystem health alerting:**
   * **Continuous `smartd` daemon (`/etc/smartd.conf`):** Monitors all SATA & NVMe drives continuously, schedules weekly **short** self-tests (Sun 03:00) and monthly **long** surface self-tests (1st of month 04:00), alerts on drive temperatures ≥65°C, and invokes `/usr/local/sbin/homelab-smartd-alert` to push **`HomelabSmartdAlert`** immediately into Alertmanager (with Gmail SMTP fallback).
   * **Daily deep SMART & self-test inspection (`homelab-update-check`):** Queries `smartctl -H -A -l selftest -j` for overall SMART failures, NVMe `critical_warning`, wear ≥90%, `media_errors > 0`, `available_spare < available_spare_threshold`, SATA `Reallocated_Sector_Ct`, `Reallocated_Event_Count`, `Current_Pending_Sector`, `Offline_Uncorrectable`, `Reported_Uncorrect`, `UDMA_CRC_Error_Count`, and failed self-test logs (`HomelabSmartDriveError`).
   * **Kernel I/O & read-only filesystem detection (`HomelabDiskIoError`):** Scans `journalctl -k` (last 26h) for block/NVMe/SATA/EXT4/XFS/BTRFS I/O errors (`blk_update_request: I/O error`, `Medium Error`, `Hardware Error`, `Aborted Command`, NVMe timeouts/resets, `EXT4-fs error`, `Remounting filesystem read-only`) — catching drives that fail silently even when SMART still reports `PASSED` — and checks `/proc/mounts` for read-only remounts (plus `zpool status -x` automatically if ZFS is installed).
   * **Real-time 1-minute Grafana alert (`HomelabFilesystemReadOnly`):** Alerts within 1 minute via `node_exporter` if any real disk filesystem remounts read-only.
4. **Backup health, freshness & restore drills:** Checks `/var/lib/homelab-backup/status.json` for failed backup runs, failed monthly SQLite restore drills (`PRAGMA quick_check`), or stale targets older than `homelab::backup::max_age_hours` (default `36h`). `homelab-backup` also exports `homelab_backup_ok`, `homelab_backup_drill_ok`, `homelab_backup_repo_bytes`, and `homelab_backup_snapshots_total` to `node_exporter` for Grafana tracking.
5. **Domain, GPG/eyaml key expiry & remote-access reminders:** Queries public RDAP (`rdap.org`) for `homelab::domain` (`example.com`) and fires `HomelabDomainExpiring` within `domain_expiry_warn_days` (default `30d`, escalating to `critical` at `<=14d`); inspects `keys/allowed-signers.asc` (GPG signing keys) and `public_key.pkcs7.pem` (X.509 cert) for expiry/revocation (`HomelabKeyExpiring`, default `key_expiry_warn_days: 30`, also enforced in `./scripts/validate.sh`); tracks how long `homelab::remote_access: true` has remained enabled and fires `HomelabRemoteAccessEnabled` after `remote_access_remind_days` (default `7d`).
6. **Pending reboot:** Checks `/var/run/reboot-required` and lists triggering packages from `/var/run/reboot-required.pkgs`.
6. **Home Assistant updates:** Compares each running container's `org.opencontainers.image.version` label against the latest `home-assistant/core` GitHub release.
7. **VictoriaMetrics updates:** Compares the installed binary against the latest `VictoriaMetrics/VictoriaMetrics` GitHub release.
8. **Pending APT packages:** Lists any remaining upgradable APT packages.

Alerts are de-duplicated in `/var/lib/homelab-update-check/last_alert.json`: health alerts remind daily (`health_remind_interval_days: 1`), routine update/reboot reports remind weekly (`remind_interval_days: 7`), and any change in findings sends immediately. SMTP credentials live encrypted in [`data/secrets.eyaml`](../examples/site-config/data/secrets.eyaml.example) (see [`SECRETS.md`](SECRETS.md)).

### Useful Commands

```bash
# Preview the current report without sending an email
sudo /usr/local/sbin/homelab-update-check --dry-run

# Send a test email to verify SMTP delivery
sudo /usr/local/sbin/homelab-update-check --test

# Check timer and recent logs
systemctl status homelab-update-check.timer
journalctl -u homelab-update-check.service -n 50
```
