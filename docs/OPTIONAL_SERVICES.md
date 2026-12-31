# Optional Toggleable Services

Each optional service in `puppet-homelab` is controlled by a single `enabled` boolean in [`data/homelab.yaml` / `data/services/*.yaml`](../data/homelab.yaml).

## Zero-Resource Guarantee When Disabled

Flipping any service's `enabled: false` and applying Puppet (or pushing to `main` for 5-minute auto-deploy) cleanly reclaims **all runtime and image resources**:

* **Container & image removed:** Stops and removes the Docker container and removes its local Docker image (`0 MB` RAM, `0%` CPU, `0` open ports, `0 MB` image disk space).
* **Timers stopped:** Any opt-in auto-update timer is stopped and disabled.
* **Routes & DNS removed:** Its Caddy `*.home.arpa` vhost and AdGuard Home split-DNS rewrite are automatically removed.
* **Portal & monitoring cleaned up:** Its card vanishes from `http://home.home.arpa`, its VictoriaMetrics blackbox HTTP probe is removed (so Grafana never fires a false `HomelabHttpServiceDown` alert), and `homelab-smoke-test` verifies that the container is actually stopped.
* **Data preserved safely:** Persistent data under `/var/lib/<service>` is **never deleted** when you toggle `enabled: false`, so flipping back to `enabled: true` later restores your existing settings without starting from scratch. Nightly backups skip disabled services while retaining historical snapshots in Cloudflare R2.

---

## 1. Scrypted — Apple HomeKit Secure Video (`homelab::scrypted`)

Bridges your **Reolink** (and other RTSP/ONVIF) cameras into **Apple HomeKit Secure Video (HKSV)** so you get 10-day encrypted iCloud+ cloud recordings (which do not count against your 200 GB iCloud+ storage quota), Apple TV live picture-in-picture notifications, and on-device person/animal/package recognition with zero Reolink cloud fees and minimal SSD wear.

### Toggle & Footprint

```yaml
# data/common.yaml
homelab::scrypted::enabled: true   # Set false to stop, remove container & image, and hide everywhere
```

* **Local URL:** `http://scrypted.home.arpa` (or `https://<mini-pc-ip>:10443` self-signed) — **LAN-only** (not exposed externally via `cloudflared`, since Apple Home streams HKSV securely via your Apple TV / HomePod Home Hub).
* **Footprint:** ~150–300 MB RAM idle (capped at `1g` via `mem_limit`), near-zero CPU when using H.264 stream passthrough from Reolink cameras.
* **Secrets required in `data/secrets.eyaml`:** **None.** You create your Scrypted admin login directly in the web UI on first visit (stored in `/var/lib/scrypted/scrypted.db`).

### Security Hardening

* Runs with `security_opt: [no-new-privileges:true]` and a hard memory cap (`homelab::scrypted::memory_limit: '1g'`).
* Uses `network_mode: host` so Apple HomeKit mDNS/Bonjour (`UDP 5353`) and dynamic HAP pairing ports work natively on the LAN.
* Host UFW default-deny firewall restricts access strictly to your LAN (`192.168.1.0/24`); Caddy enforces `@not_lan not client_ip private_ranges` → `403`.

### First-Time Setup (Reolink → Apple HomeKit Secure Video)

1. Open `http://scrypted.home.arpa` (or `https://192.168.1.10:10443`) and create your local Scrypted admin username and password.
2. In **Plugins**, install:
   * **Reolink Camera Plugin** (`@scrypted/reolink`) — or **ONVIF Camera Plugin** for non-Reolink cameras.
   * **HomeKit** (`@scrypted/homekit`).
3. Add each Reolink camera (IP address + camera local admin username/password). Make sure **RTSP** and **HTTP/HTTPS** are enabled in the Reolink app under *Device Settings → Network → Advanced → Server Settings*.
4. On each camera in Scrypted, enable the **HomeKit** integration and set **Standalone Accessory Mode** (recommended by Scrypted for best HKSV reliability and speed).
5. Open the **Apple Home** app on iPhone/iPad → **+** → **Add Accessory** → scan the HomeKit QR code shown in Scrypted for each camera, and set **Recording Options** to **Stream & Allow Recording**.
6. *(Optional)* If you ever need Intel QuickSync / VAAPI hardware transcoding (most Reolink H.264 cameras don't need it), set `homelab::scrypted::enable_hwaccel: true` in `data/homelab.yaml` / `data/services/*.yaml` to pass `/dev/dri` into the container.

### Monitoring, Updates, Backups & Restore

* **Monitoring:** VictoriaMetrics blackbox-probes `http://127.0.0.1:11080` every 30s (visible in Grafana's **Homelab Overview** dashboard and as a live status dot on `http://home.home.arpa`; triggers `HomelabHttpServiceDown` if unreachable for 5 minutes).
* **Update notifications:** While `auto_update: false` (default), daily `homelab-update-check` compares the running container's digest against the upstream OCI registry (GHCR / Docker Hub, ~3 KB metadata check, no layers downloaded) and fires a `HomelabAppUpdatesAvailable` alert with the exact `docker compose pull && up -d` command whenever a newer image is published. Skipped automatically if `enabled: false` or `auto_update: true`.
* **Backups:** Nightly at `02:30`, `homelab-backup` briefly pauses `scrypted` (~3 seconds, with an `EXIT` trap guaranteeing automatic restart) to stage a crash-consistent copy of `/var/lib/scrypted` (including `scrypted.db` LevelDB settings and all HomeKit pairings, while excluding re-downloadable `plugins/`, `node_modules/`, and `python*/` caches) into the encrypted Restic snapshot on Cloudflare R2.
* **Restore:** After extracting a Restic snapshot to `/tmp/homelab-restore` (see [`docs/DISASTER_RECOVERY.md`](DISASTER_RECOVERY.md)):
  ```bash
  sudo docker compose -f /opt/homelab/scrypted/compose.yml stop
  sudo rsync -a --delete \
    /tmp/homelab-restore/var/lib/homelab-backup/staging/scrypted/ \
    /var/lib/scrypted/
  sudo docker compose -f /opt/homelab/scrypted/compose.yml start
  ```
  Scrypted automatically re-downloads plugin runtimes on startup while preserving all camera configs and HomeKit pairings.

---

## 2. Pushover Instant Push Alerts (`homelab::alertmanager`)

Routes **critical** Prometheus Alertmanager alerts (CPU overheat, NVMe/SMART failure, read-only filesystem, disk I/O errors, backup failure, Hubitat Zigbee offline, WAN/OpenVPN/HTTP service outages, failed systemd units) straight to your iPhone via **Pushover** in addition to Gmail SMTP — with **0 MB extra RAM/disk** (native Alertmanager receiver) and full support for **iOS Critical Alerts** (breaks through Silent/Focus mode). Timed silences in `http://alerts.home.arpa` or Grafana Alerting silence both Gmail and Pushover together.

### Toggle & Behavior

```yaml
# data/common.yaml
homelab::alertmanager::pushover_enabled: true         # Set false to remove Pushover from alertmanager.yml cleanly
homelab::alertmanager::pushover_min_severity: 'critical' # 'critical' (default), 'warning', or 'all'
homelab::alertmanager::pushover_priority: '1'         # '1' = High (bypasses Quiet Hours / iOS Critical Alerts), '2' = Emergency (repeats until ack)
homelab::alertmanager::pushover_sound: 'siren'
homelab::alertmanager::pushover_send_resolved: true   # Resolved notices drop quietly to priority 0
```

* **Safe before secrets are added:** Pushover stays dormant until both encrypted keys exist in [`data/secrets.eyaml`](../examples/site-config/data/secrets.eyaml.example), so Puppet applies cleanly right away.
* **Zero resources when disabled:** Setting `homelab::alertmanager::pushover_enabled: false` removes `pushover_configs` from `/etc/prometheus/alertmanager.yml` completely even if your encrypted keys remain in `data/secrets.eyaml`.

### Step-by-Step Secrets Setup

1. Install the **Pushover** app on your iPhone (30-day free trial, then ~$5 one-time purchase) and sign in at [pushover.net](https://pushover.net).
2. On the Pushover dashboard, copy **Your User Key** (top right).
3. Under **Your Applications**, click **Create an Application/API Token**:
   * **Name:** `Homelab Alertmanager`
   * Copy the generated **API Token/Key**.
4. *(Recommended for iPhone)* Open the **Pushover iOS app → Settings → Critical Alerts**, enable **Critical Alerts** for **High Priority** (so `priority: '1'` breaks through Do Not Disturb / Sleep Focus for true critical incidents without nagging every 5 minutes).
5. Encrypt both keys into [`data/secrets.eyaml`](../examples/site-config/data/secrets.eyaml.example) on your Mac using `./scripts/edit-secrets.sh` (uncommenting the two lines at the bottom):
   ```yaml
   homelab::alertmanager::pushover_user_key: DEC::PKCS7[<paste-your-user-key>]!
   homelab::alertmanager::pushover_api_token: DEC::PKCS7[<paste-your-api-token>]!
   ```
   Save & quit (`:wq`), commit, and push (or run `sudo /opt/puppet-homelab/scripts/apply.sh`).

### Testing Pushover End-to-End

Once applied on the mini PC, fire a harmless synthetic critical alert through Alertmanager (auto-expires after 2 minutes):

```bash
curl -fsS -X POST http://127.0.0.1:9093/api/v2/alerts \
  -H 'Content-Type: application/json' \
  -d '[{"labels":{"alertname":"HomelabPushoverTest","severity":"critical","category":"test"},"annotations":{"summary":"Test Pushover push notification from Homelab"}}]'
```

You should receive the push notification on your iPhone within ~30 seconds (the `group_wait` interval).

---

## 3. Homebox — Home Inventory, Warranties & Maintenance (`homelab::homebox`)

Lightweight Go + SQLite home inventory system for tracking serial numbers, purchase receipts, appliance warranties, QR/barcode labels, and **recurring home maintenance schedules** (HRV/furnace filters, pool opening/closing, water heater anode, snowblower service).

### Toggle & Footprint

```yaml
# data/common.yaml
homelab::homebox::enabled: true             # Set false to stop, remove container & image, and hide everywhere
homelab::homebox::allow_registration: false # Locked by default; Puppet auto-registers your initial user
homelab::homebox::currency: 'CAD'
homelab::homebox::enable_pushover_notifier: true
```

* **Local URL:** `http://inventory.home.arpa` — **LAN-only** (container port `127.0.0.1:3100:7745`, never bound to LAN directly; Caddy enforces `private_ranges`).
* **Footprint:** ~30–50 MB RAM idle (capped at `256m`).
* **Auto-provisioning & secrets:** Reuses your existing encrypted email (`mail_to`), Gmail SMTP (`HBOX_MAILER_*`), and Pushover keys automatically. Add `homelab::homebox::admin_password` to [`data/secrets.eyaml`](../examples/site-config/data/secrets.eyaml.example) (via `./scripts/edit-secrets.sh`) so `/usr/local/sbin/homebox-provision` creates your account via Homebox's official REST API, sets currency to `CAD`, wires the **Homelab Pushover** notifier, and keeps public registration closed (`HBOX_OPTIONS_ALLOW_REGISTRATION=false`). Until the password is set, provisioning safely no-ops.

### Security Hardening

* Runs the official **rootless** image (`ghcr.io/sysadminsmedia/homebox:latest-rootless`, unprivileged UID/GID `65532`) with `read_only: true`, `cap_drop: [ALL]`, `no-new-privileges:true`, `/tmp` tmpfs, analytics disabled (`HBOX_OPTIONS_ALLOW_ANALYTICS=false`), and `mem_limit: 256m`.
* Bound exclusively to `127.0.0.1:3100` behind Caddy.
* After creating your initial user at `http://inventory.home.arpa`, set `homelab::homebox::allow_registration: false` in [`data/homelab.yaml` / `data/services/*.yaml`](../data/homelab.yaml) to prevent new account registrations.

### Monitoring, Updates, Backups & Restore

* **Monitoring:** VictoriaMetrics blackbox-probes `http://127.0.0.1:3100/api/v1/status` every 30s (shown in Grafana's **Homelab Overview** dashboard, live status dot on `http://home.home.arpa`, and covered by `HomelabHttpServiceDown`).
* **Update notifications:** Daily `homelab-update-check` checks GHCR image digests while `auto_update: false` and alerts via `HomelabAppUpdatesAvailable`.
* **Backups:** Zero-downtime online `sqlite3 .backup` of `/var/lib/homebox/homebox.db` plus all uploaded receipts/manuals under `/var/lib/homebox` in the nightly encrypted Restic snapshot to Cloudflare R2 — and automatically included in the monthly `PRAGMA quick_check` restore drill (`homelab-backup --verify-restore`).
* **Restore:** After extracting a Restic snapshot to `/tmp/homelab-restore`:
  ```bash
  sudo docker compose -f /opt/homelab/homebox/compose.yml stop
  sudo rsync -a --delete /tmp/homelab-restore/var/lib/homebox/ /var/lib/homebox/
  sudo rm -f /var/lib/homebox/homebox.db-wal /var/lib/homebox/homebox.db-shm
  sudo cp -a /tmp/homelab-restore/var/lib/homelab-backup/staging/homebox/homebox.db /var/lib/homebox/homebox.db
  sudo chown -R 65532:65532 /var/lib/homebox
  sudo docker compose -f /opt/homelab/homebox/compose.yml start
  ```

---

## 4. Wallos — Subscription & Renewal Tracker (`homelab::wallos`)

Lightweight SQLite personal subscription manager (`http://subs.home.arpa`) for tracking monthly & annual renewals (iCloud+, domains, streaming, insurance, memberships) and alerting you **before** an annual renewal hits.

### Toggle & Footprint

```yaml
# data/common.yaml
homelab::wallos::enabled: true   # Set false to stop, remove container & image, and hide everywhere
```

* **Local URL:** `http://subs.home.arpa` — **LAN-only** (container bound strictly to `127.0.0.1:8282:80`; Caddy enforces `private_ranges`).
* **Footprint:** ~35–50 MB RAM idle (capped at `256m`).
* **Auto-provisioning & secrets:** Reuses your existing encrypted email (`mail_to`), Gmail SMTP, and Pushover keys automatically. Add `homelab::wallos::admin_password` to [`data/secrets.eyaml`](../examples/site-config/data/secrets.eyaml.example) (via `./scripts/edit-secrets.sh`) so `/usr/local/sbin/wallos-provision` registers your account (`admin`) with `CAD` currency via Wallos's official `POST /api/users/register.php` endpoint, populates both **Pushover** and **Gmail SMTP** renewal notifications in `wallos.db`, and locks public signups (`registrations_open=0`). Until the password is set, provisioning safely no-ops.

### Security Hardening

* Runs `bellamy/wallos:latest` with `security_opt: [no-new-privileges:true]`, `mem_limit: 256m`, `127.0.0.1:8282:80` loopback-only binding behind Caddy, and persistent `/var/lib/wallos/{db,logos}` owned by Alpine `www-data` (`82:82`, mode `0750`).

### Monitoring, Updates, Backups & Restore

* **Monitoring:** VictoriaMetrics blackbox-probes `http://127.0.0.1:8282` every 30s (shown in Grafana's **Homelab Overview** dashboard, live status dot on `http://home.home.arpa`, and covered by `HomelabHttpServiceDown`).
* **Update notifications:** Weekly auto-updates are enabled by default (`homelab::lan_speedtest::auto_update: true`, `Sun 04:30`); if set to `false`, daily `homelab-update-check` checks Docker Hub digests and alerts via `HomelabAppUpdatesAvailable`.
* **Backups:** Zero-downtime online `sqlite3 .backup` of `/var/lib/wallos/db/wallos.db` plus custom uploaded logos (`/var/lib/wallos/logos`) in nightly encrypted Restic → R2 backups — and automatically verified monthly via `PRAGMA quick_check` in `homelab-backup --verify-restore`.
* **Restore:** After extracting a Restic snapshot to `/tmp/homelab-restore`:
  ```bash
  sudo docker compose -f /opt/homelab/wallos/compose.yml stop
  sudo rm -f /var/lib/wallos/db/wallos.db-wal /var/lib/wallos/db/wallos.db-shm
  sudo cp -a /tmp/homelab-restore/var/lib/homelab-backup/staging/wallos/wallos.db /var/lib/wallos/db/wallos.db
  if [[ -d /tmp/homelab-restore/var/lib/wallos/logos ]]; then
    sudo rsync -a --delete /tmp/homelab-restore/var/lib/wallos/logos/ /var/lib/wallos/logos/
  fi
  sudo chown -R 82:82 /var/lib/wallos/db /var/lib/wallos/logos
  sudo docker compose -f /opt/homelab/wallos/compose.yml start
  ```

---

## 5. LAN / Wi-Fi Speed Test — OpenSpeedTest (`homelab::lan_speedtest`)

Stateless HTML5/Nginx speed test server (`http://speed.home.arpa`) for measuring **internal Wi-Fi and Ethernet throughput** between any phone, tablet, or laptop and the mini PC (great for diagnosing Wi-Fi dead spots around the house, yard, or greenhouse — distinct from `homelab-speedtest.timer`, which measures WAN ISP speed to Cloudflare).

### Toggle & Footprint

```yaml
# data/common.yaml
homelab::lan_speedtest::enabled: true   # Set false to stop, remove container & image, and hide everywhere
```

* **Local URL:** `http://speed.home.arpa` — **LAN-only** (container bound strictly to `127.0.0.1:3001:3000`; Caddy enforces `private_ranges` and sets `flush_interval -1` for accurate unbuffered streaming).
* **Footprint:** ~10–20 MB RAM idle (capped at `128m`), 0% idle CPU, zero persistent storage.
* **Secrets required in `data/secrets.eyaml`:** **None.**
* **Backups:** **None needed** — OpenSpeedTest is completely stateless with no database or user configuration.

### Security Hardening, Monitoring & Updates

* Runs `openspeedtest/latest` with `security_opt: [no-new-privileges:true]`, `mem_limit: 128m`, and loopback-only binding behind Caddy.
* VictoriaMetrics blackbox-probes `http://127.0.0.1:3001` every 30s (shown in Grafana's **Homelab Overview** dashboard, live status dot on `http://home.home.arpa`, and covered by `HomelabHttpServiceDown`).
* Weekly auto-updates are enabled by default (`homelab::lan_speedtest::auto_update: true`, `Sun 04:30`); if set to `false`, daily `homelab-update-check` checks Docker Hub digests and alerts via `HomelabAppUpdatesAvailable`.

---

## 6. Nextcloud — Private LAN Document Vault & CalDAV/CardDAV (`homelab::nextcloud`)

Declarative 3-container Nextcloud stack (`nextcloud:35-apache` + `postgres:16-alpine` + `redis:7-alpine`) intended as a **LAN-only** private vault for sensitive accounting, tax, and household documents—backed up nightly with client-side Restic encryption to Cloudflare R2.

### Toggle & Footprint

```yaml
# data/common.yaml
homelab::nextcloud::enabled: true        # Set false to stop & remove all 3 containers/images while keeping /var/lib/nextcloud
homelab::nextcloud::backup_data: true    # Include /var/lib/nextcloud/data user files in nightly R2 backups
```

* **Local URL:** `http://cloud.home.arpa` — **LAN-only** (bound strictly to `127.0.0.1:8080`; Postgres & Redis have zero host ports on an internal bridge network; Caddy enforces `private_ranges`, adds `X-Robots-Tag: noindex, nofollow`, and redirects `/.well-known/{caldav,carddav,webfinger,nodeinfo}`).
* **Footprint:** ~400–700 MB RAM idle (capped at `1g` Nextcloud + `512m` Postgres + `192m` Redis); background jobs run via a 5-minute systemd timer (`nextcloud-cron.timer`) instead of a 4th container.
* **Secrets:** Set `homelab::nextcloud::admin_password` in [`data/secrets.eyaml`](../examples/site-config/data/secrets.eyaml.example) (username defaults to `admin`) for zero-click headless provisioning. Internal Postgres & Redis passwords are auto-generated host-locally into `/etc/homelab/nextcloud-secrets.env` (`0600`), and Gmail SMTP is automatically reused from `homelab::update_alerts`.
* **Security recommendation:** After first login at `http://cloud.home.arpa`, open **Personal settings → Security** and enable **TOTP 2FA** (`twofactor_totp` is pre-enabled automatically) before uploading sensitive tax/accounting documents.

### Monitoring, Updates, Backups & Restore

* **Monitoring:** VictoriaMetrics blackbox-probes `http://127.0.0.1:8080/status.php` every 30s (shown on `http://home.home.arpa` and covered by `HomelabHttpServiceDown`).
* **Updates:** Image tags are pinned to single major versions (`nextcloud:35-apache`, `postgres:16-alpine`, `redis:7-alpine`) with weekly `auto_update: true` (`Sun 04:45`) so security/point releases (`35.0.x`) apply automatically without ever skipping major versions. Step major versions one release at a time in `data/homelab.yaml` / `data/services/*.yaml` (or set `auto_update: false` to receive `HomelabAppUpdatesAvailable` reminders instead).
* **CLI helpers:** `homelab nextcloud-occ status`, `homelab nextcloud-occ user:list`, `homelab logs nextcloud`.
* **Backups:** Nightly at `02:30`, `homelab-backup` briefly enables maintenance mode (with an `EXIT` trap guaranteeing `maintenance:mode --off`), runs `pg_dump` into staging, copies `config.php`, and backs up `/var/lib/nextcloud/data` (excluding `nextcloud.log*`, `updater-*`, and `appdata_*/preview`) into the encrypted Restic snapshot. Monthly `homelab-backup --verify-restore` verifies the restored PostgreSQL dump completeness.
* **Restore:** After extracting a Restic snapshot to `/tmp/homelab-restore`:
  ```bash
  sudo docker compose -f /opt/homelab/nextcloud/compose.yml stop nextcloud
  sudo docker exec -i nextcloud-db psql -U nextcloud -d postgres -c "DROP DATABASE IF EXISTS nextcloud; CREATE DATABASE nextcloud OWNER nextcloud;"
  sudo docker exec -i nextcloud-db psql -U nextcloud -d nextcloud < /tmp/homelab-restore/var/lib/homelab-backup/staging/nextcloud/nextcloud.sql
  sudo cp -a /tmp/homelab-restore/var/lib/homelab-backup/staging/nextcloud/config.php /var/lib/nextcloud/html/config/config.php
  sudo rsync -a --delete /tmp/homelab-restore/var/lib/nextcloud/data/ /var/lib/nextcloud/data/
  sudo chown -R 33:33 /var/lib/nextcloud/html/config/config.php /var/lib/nextcloud/data
  sudo docker compose -f /opt/homelab/nextcloud/compose.yml start nextcloud
  homelab nextcloud-occ maintenance:mode --off
  ```




