# Break-Glass Disaster Recovery Runbook

End-to-end recovery procedure if the mini PC's NVMe SSD dies or the entire host must be replaced from scratch. Total recovery time from a fresh Ubuntu Server LTS install to a fully restored homelab is typically **20–35 minutes**.

---

## Before a Disaster Happens: Keep These in Your Password Manager

Because every service secret (Cloudflare R2 credentials, Restic repo password, Hubitat tokens, Gmail SMTP, Grafana Git Sync token, Cloudflare Tunnel token) is encrypted inside [`data/secrets.eyaml`](../examples/site-config/data/secrets.eyaml.example), you only need **two things** saved outside the mini PC (e.g., Dashlane / Apple Passwords):

1. **`private_key.pkcs7.pem`** — the `hiera-eyaml` PKCS7 private key that decrypts [`data/secrets.eyaml`](../examples/site-config/data/secrets.eyaml.example). *(Back up the Restic password separately too as belt-and-suspenders insurance.)*
2. **GitHub account access (with 2FA recovery codes)** — gives you `youruser/puppet-homelab`, `youruser/grafana-dashboards`, `youruser/hubitat2prometheus`, and lets you add a fresh read-only SSH deploy key in 30 seconds if needed.

---

## Scenario A: Total Mini PC / NVMe Failure (Full Rebuild & Restore)

### Step 0 — Restore Household Internet DNS Immediately (If AdGuard Was Primary DNS)
If your router (`192.168.1.1`) uses `192.168.1.10` (AdGuard Home) as Primary LAN DNS, your household will lose DNS resolution while the mini PC is down:
1. Open your router admin UI (`http://192.168.1.1`) and temporarily change LAN DHCP Primary DNS to `1.1.1.1` (or `9.9.9.9`).
2. Reconnect Wi-Fi on your Mac if needed so you can download the Ubuntu Server ISO and reach GitHub.

---

### Step 1 — Install Ubuntu Server LTS & Provision Base Services
Follow [`docs/INSTALL.md`](INSTALL.md) on the replacement SSD / mini PC:
1. Install Ubuntu Server LTS (autoinstall USB or manual install) and assign `192.168.1.10` (DHCP reservation on `192.168.1.1` for the new MAC address, or static `192.168.1.10/23`).
2. On your Mac, clear the old host key if reusing `192.168.1.10`:
   ```bash
   ssh-keygen -R 192.168.1.10
   ```
3. Clone public `puppet-homelab` into `/opt/puppet-homelab` and your private site-config repo (`puppet-homelab-config`) into `/opt/puppet-homelab-config`, install OpenVox 8 (`sudo /opt/puppet-homelab/scripts/bootstrap.sh`), install `/etc/puppetlabs/puppet/eyaml/private_key.pkcs7.pem` (`0400 root:root`) and `/etc/puppetlabs/puppet/deploy_key` (`0600 root:root`), and run the first Puppet apply:
   ```bash
   sudo /opt/puppet-homelab/scripts/apply.sh --config-dir /opt/puppet-homelab-config
   ```
   **What this single step already restores automatically:**
   * All OS hardening, UFW (`/23` + OpenVPN `192.168.1.0/24`), `DOCKER-USER`, Fail2ban, hardware watchdog, `smartd`
   * VictoriaMetrics, Grafana OSS (with `VictoriaMetrics` + `Alertmanager` datasources, `admin` & `secondary` accounts, declarative alert rules, and **all 12 dashboards** via Grafana 12 Git Sync from `youruser/grafana-dashboards`)
   * Alertmanager, Caddy, Portal, AdGuard Home + Unbound, `hubitat2prom@primary` & `@secondary` (auto-pulled from `youruser/hubitat2prometheus`), `healthkit-ingester@primary`
   * `/etc/homelab/backup/cloudflare_r2.env` (decrypted Restic credentials ready for Step 2!)

---

### Step 2 — Pull the Latest Encrypted Snapshot from Cloudflare R2
```bash
sudo rm -rf /tmp/homelab-restore
sudo bash -c '
  set -euo pipefail
  source /etc/homelab/backup/cloudflare_r2.env
  export RESTIC_REPOSITORY RESTIC_PASSWORD AWS_ACCESS_KEY_ID AWS_SECRET_ACCESS_KEY AWS_DEFAULT_REGION
  restic snapshots --tag homelab
  restic restore latest --tag homelab --target /tmp/homelab-restore
'
```
*(To restore an older point-in-time snapshot instead of `latest`, replace `latest` with a snapshot ID printed by `restic snapshots`.)*

---

### Step 3 — Restore Stateful Data

#### 3a. VictoriaMetrics (All Prometheus & Apple Health History)
```bash
sudo systemctl stop victoriametrics
sudo rsync -a --delete \
  /tmp/homelab-restore/var/lib/homelab-backup/staging/victoriametrics/ \
  /var/lib/victoriametrics/
sudo chown -R victoriametrics:victoriametrics /var/lib/victoriametrics
sudo systemctl start victoriametrics
```

#### 3b. Home Assistant (`primary` & `secondary`)
```bash
sudo docker compose -f /opt/homelab/homeassistant/compose.yml stop

for inst in primary secondary; do
  sudo rsync -aHAX --delete --exclude='http_homelab.yaml' \
    "/tmp/homelab-restore/var/lib/homeassistant/${inst}/" \
    "/var/lib/homeassistant/${inst}/"
  if [[ -f "/tmp/homelab-restore/var/lib/homelab-backup/staging/homeassistant/${inst}/home-assistant_v2.db" ]]; then
    sudo rm -f "/var/lib/homeassistant/${inst}/home-assistant_v2.db-wal" \
               "/var/lib/homeassistant/${inst}/home-assistant_v2.db-shm"
    sudo cp -a \
      "/tmp/homelab-restore/var/lib/homelab-backup/staging/homeassistant/${inst}/home-assistant_v2.db" \
      "/var/lib/homeassistant/${inst}/home-assistant_v2.db"
  fi
done

sudo docker compose -f /opt/homelab/homeassistant/compose.yml start
```

#### 3c. AdGuard Home UI Customizations (Optional — Ad-Hoc UI Rules/Allowlists)
```bash
if [[ -f /tmp/homelab-restore/var/lib/homelab-backup/staging/adguardhome/AdGuardHome.yaml ]]; then
  sudo systemctl stop adguardhome
  sudo install -m 0600 -o adguard -g adguard \
    /tmp/homelab-restore/var/lib/homelab-backup/staging/adguardhome/AdGuardHome.yaml \
    /etc/adguardhome/AdGuardHome.yaml
  sudo /usr/local/sbin/adguardhome-reconcile
  sudo systemctl start adguardhome
fi
```

#### 3d. Optional Services (Scrypted, Homebox, etc.)
If enabled and present in the snapshot:
```bash
if [[ -d /tmp/homelab-restore/var/lib/homelab-backup/staging/scrypted ]]; then
  sudo docker compose -f /opt/homelab/scrypted/compose.yml stop
  sudo rsync -a --delete \
    /tmp/homelab-restore/var/lib/homelab-backup/staging/scrypted/ \
    /var/lib/scrypted/
  sudo docker compose -f /opt/homelab/scrypted/compose.yml start
fi

if [[ -d /tmp/homelab-restore/var/lib/homebox ]]; then
  sudo docker compose -f /opt/homelab/homebox/compose.yml stop
  sudo rsync -a --delete /tmp/homelab-restore/var/lib/homebox/ /var/lib/homebox/
  sudo rm -f /var/lib/homebox/homebox.db-wal /var/lib/homebox/homebox.db-shm
  if [[ -f /tmp/homelab-restore/var/lib/homelab-backup/staging/homebox/homebox.db ]]; then
    sudo cp -a /tmp/homelab-restore/var/lib/homelab-backup/staging/homebox/homebox.db /var/lib/homebox/homebox.db
  fi
  sudo chown -R 65532:65532 /var/lib/homebox
  sudo docker compose -f /opt/homelab/homebox/compose.yml start
fi

if [[ -f /tmp/homelab-restore/var/lib/homelab-backup/staging/wallos/wallos.db ]]; then
  sudo docker compose -f /opt/homelab/wallos/compose.yml stop
  sudo rm -f /var/lib/wallos/db/wallos.db-wal /var/lib/wallos/db/wallos.db-shm
  sudo cp -a /tmp/homelab-restore/var/lib/homelab-backup/staging/wallos/wallos.db /var/lib/wallos/db/wallos.db
  if [[ -d /tmp/homelab-restore/var/lib/wallos/logos ]]; then
    sudo rsync -a --delete /tmp/homelab-restore/var/lib/wallos/logos/ /var/lib/wallos/logos/
  fi
  sudo chown -R 82:82 /var/lib/wallos/db /var/lib/wallos/logos
  sudo docker compose -f /opt/homelab/wallos/compose.yml start
fi
```

#### 3e. Grafana Database (Usually NOT Needed!)
All 12 dashboards sync automatically from `youruser/grafana-dashboards`, and users, datasources, and alert rules are provisioned by Puppet. Only restore `grafana.db` if you need Grafana-internal history/annotations:
```bash
sudo systemctl stop grafana-server
sudo rm -f /var/lib/grafana/grafana.db-wal /var/lib/grafana/grafana.db-shm
sudo install -m 0640 -o grafana -g grafana \
  /tmp/homelab-restore/var/lib/homelab-backup/staging/grafana/grafana.db \
  /var/lib/grafana/grafana.db
sudo systemctl start grafana-server
```

---

### Step 4 — Reconcile, Verify & Restore LAN DNS
```bash
# 1. Remove temporary restored files (contain sensitive HA/AdGuard configs)
sudo rm -rf /tmp/homelab-restore

# 2. Re-run Puppet to ensure HA trusted_proxies, AdGuard split-DNS, and Grafana provisioning match
sudo /opt/puppet-homelab/scripts/apply.sh

# 3. Run the full end-to-end health check
sudo /usr/local/sbin/homelab-smoke-test
```
4. Verify in your browser:
   * `http://home.home.arpa` (or `http://192.168.1.10`) — Portal shows all probes green
   * `http://192.168.1.10:8123` & `:9000` — Home Assistant (`primary` & `secondary`) entities & BLE working
   * `http://192.168.1.10:3000` — Grafana shows historical curves & all 12 Git Sync dashboards
   * `http://192.168.1.10:3080` — AdGuard Home answering DNSSEC + `*.home.arpa`
5. Switch your router's (`192.168.1.1`) LAN DHCP Primary DNS back to **`192.168.1.10`**.
6. Trigger a fresh backup check to confirm Restic writes cleanly from the rebuilt host:
   ```bash
   sudo /usr/local/sbin/homelab-backup
   ```

---

## Scenario B: Hubitat Elevation Hub Hardware Failure

Every nightly Restic backup includes `.lzf` local database backups of all backup-enabled Hubitat hubs configured under `homelab::hubitat_hubs`:

1. Restore just the Hubitat folder from the latest snapshot on the mini PC:
   ```bash
   sudo rm -rf /tmp/hubitat-restore
   sudo bash -c '
     set -euo pipefail
     source /etc/homelab/backup/cloudflare_r2.env
     export RESTIC_REPOSITORY RESTIC_PASSWORD AWS_ACCESS_KEY_ID AWS_SECRET_ACCESS_KEY AWS_DEFAULT_REGION
     restic restore latest --tag homelab --target /tmp/hubitat-restore \
       --include /var/lib/homelab-backup/staging/hubitat
   '
   ls -lh /tmp/hubitat-restore/var/lib/homelab-backup/staging/hubitat/*/
   ```
2. Copy `/tmp/hubitat-restore/var/lib/homelab-backup/staging/hubitat/<primary|secondary>/latest.lzf` to your Mac:
   ```bash
   scp admin@192.168.1.10:/tmp/hubitat-restore/var/lib/homelab-backup/staging/hubitat/primary/latest.lzf ~/Desktop/hubitat-primary.lzf
   ```
3. Open the replacement Hubitat hub's web UI → **Settings → Backup and Restore → Restore from local file**, and upload the `.lzf` file.
4. Clean up `/tmp/hubitat-restore` on the mini PC and `~/Desktop/hubitat-*.lzf` on your Mac.

---

## Scenario C: Single Service Database Corruption (Fast Surgical Restore)

You don't need to restore the entire snapshot to recover one corrupted SQLite file (e.g., `home-assistant_v2.db`):
```bash
sudo bash -c '
  set -euo pipefail
  source /etc/homelab/backup/cloudflare_r2.env
  export RESTIC_REPOSITORY RESTIC_PASSWORD AWS_ACCESS_KEY_ID AWS_SECRET_ACCESS_KEY AWS_DEFAULT_REGION
  restic restore latest --tag homelab --target /tmp/ha-db-restore \
    --include /var/lib/homelab-backup/staging/homeassistant/primary/home-assistant_v2.db
'
sudo sqlite3 /tmp/ha-db-restore/var/lib/homelab-backup/staging/homeassistant/primary/home-assistant_v2.db 'PRAGMA quick_check;'
```
If `PRAGMA quick_check;` returns `ok`, stop the container, swap in the `.db` (removing `-wal`/`-shm`), start the container, and delete `/tmp/ha-db-restore`.
