# Encrypted Multi-Destination Backups (`homelab::backup`)

Managed by [`homelab::backup`](../site-modules/homelab/manifests/backup.pp) using **Restic** (client-side AES-256 encryption + deduplicating incremental snapshots). Supports multiple independent destinations—configured out of the box for **Cloudflare R2** (offsite) and a **Local LAN** target (NAS, SFTP host, REST server, or mounted USB drive).

Both targets default to `enabled: false` in [`data/homelab.yaml` / `data/services/*.yaml`](../data/homelab.yaml) until you configure their repository URLs and credentials.

---

## 1. What Gets Backed Up (Zero-Downtime)

On every run, `/usr/local/sbin/homelab-backup` creates one consistent snapshot pass before uploading to all enabled targets:

| Data | How It Is Snapshotted |
| :--- | :--- |
| **VictoriaMetrics** (`/var/lib/victoriametrics`) | Calls `POST http://127.0.0.1:8428/snapshot/create` (instant hardlink snapshot, zero downtime), backs up the snapshot, and deletes it via `/snapshot/delete` on exit. |
| **Home Assistant** (all configured instances, e.g. `/var/lib/homeassistant/{primary,secondary}`) | Runs online `sqlite3 .backup` on each `home-assistant_v2.db` into staging, then backs up both the staged DB and each config directory (excluding the live `.db`/`.db-wal`/`.db-shm`, logs, and `tts/` cache). |
| **Grafana** (`/var/lib/grafana/grafana.db`) | Runs online `sqlite3 .backup` into staging *(dashboards are already synced to GitHub via Grafana 12 Git Sync)*. |
| **Hubitat Elevation** (all configured hubs in `homelab::hubitat_hubs`) | Downloads each enabled hub's latest `.lzf` database via `/usr/local/sbin/homelab-backup-hubitat` (`/hub/backupDB?fileName=latest`, supporting optional Hub Login Security credentials in `data/secrets.eyaml`) into `staging/hubitat/<name>/latest.lzf`. Records per-hub status into `status.json` so failures or stale downloads fire a silenceable `HomelabHubitatBackupIssue` alert in Alertmanager (with Gmail fallback) without blocking local VictoriaMetrics / Home Assistant / Grafana backups. |
| **AdGuard Home** (`/etc/adguardhome/AdGuardHome.yaml`) | Copies the live YAML into `staging/adguardhome/AdGuardHome.yaml` so ad-hoc allowlist rules, custom filters, and client labels added via the web UI are preserved alongside Puppet-managed settings. |
| **Scrypted** (`/var/lib/scrypted`, when `homelab::scrypted::enabled: true`) | Briefly stops the `scrypted` container (~3 seconds, with an `EXIT` trap guaranteeing automatic restart) to stage a crash-consistent copy of `scrypted.db` (LevelDB settings & HomeKit pairings) into `staging/scrypted/`, excluding re-downloadable `plugins/`, `node_modules/`, and `python*/` caches. Skipped when disabled. |
| **Homebox** (`/var/lib/homebox`, when `homelab::homebox::enabled: true`) | Zero-downtime online `sqlite3 .backup` of `homebox.db` into `staging/homebox/homebox.db` plus all uploaded receipts/warranties under `/var/lib/homebox` (excluding live `.db`/`.db-wal`/`.db-shm`); verified monthly by `homelab-backup --verify-restore`. Skipped when disabled. |
| **Wallos** (`/var/lib/wallos`, when `homelab::wallos::enabled: true`) | Zero-downtime online `sqlite3 .backup` of `db/wallos.db` into `staging/wallos/wallos.db` plus uploaded logos (`/var/lib/wallos/logos`); verified monthly by `homelab-backup --verify-restore`. Skipped when disabled. |
| **Per-target extra folders** (default `/home/<admin_user>/homelab-backups/<target>`) | Each enabled target can define `extra_paths` (defaults to `/home/<first_admin_user>/homelab-backups/<target>`, auto-created when `homelab::backup::create_extra_paths` is `true`, overridable per target; set `extra_paths: []` to opt out). Before calling Restic, `/usr/local/sbin/homelab-backup-resolve-paths` walks each folder and emits both the configured path (preserving symlink entries) and any resolved symlink targets (including chained, relative, and nested symlinks, with cycle detection and broken-link warnings) so restoration recovers both the symlinks and their targets intact. |

* **Schedule:** Daily at `02:30` (`homelab-backup.timer`) with automatic retention pruning (`keep_daily`, `keep_weekly`, `keep_monthly`, `keep_yearly`).
* **Integrity verification:** Weekly on Sunday at `04:30` (`homelab-backup-check.timer`), running `restic check --read-data-subset=5%` across every enabled target.
* **Automated restore drills:** Monthly on the 1st at `05:00` (`homelab-backup-verify.timer`), running `/usr/local/sbin/homelab-backup --verify-restore` to restore the latest staged Home Assistant and Grafana SQLite databases to `/tmp`, verify each passes `sqlite3 "PRAGMA quick_check;"`, confirm the VictoriaMetrics snapshot tree is present and non-empty, and delete `/tmp`. Failures trigger a Gmail Health Alert via `homelab::update_alerts`.
* **Isolation:** If one destination is unreachable (e.g., an internet outage prevents Cloudflare R2 from completing), the other destination (`local_lan`) still runs and succeeds independently.
* **Email alerting:** [`homelab::update_alerts`](SECURITY.md) monitors `/var/lib/homelab-backup/status.json` and emails you if any enabled target fails or hasn't succeeded within `max_age_hours` (default `36h`).
* **External backup heartbeat (optional):** Set `homelab::backup::heartbeat_url` encrypted in [`data/secrets.eyaml`](../examples/site-config/data/secrets.eyaml.example) (e.g., a daily [Healthchecks.io](https://healthchecks.io) check URL). `homelab-backup` pings `/start` when starting, the base URL on success, and `/fail` on error—so you are alerted externally even if the mini PC itself is offline.

---

## 2. Step 1: Create the Shared Restic Repository Password

Both `cloudflare_r2` and `local_lan` share `homelab::backup::password` (Restic still generates an independent random master encryption key and salt per repository on `restic init`).

1. Generate a strong password on your Mac and **save it immediately in your password manager and an offline backup** *(backups cannot be decrypted without it)*:
   ```bash
   openssl rand -base64 32
   ```
2. Encrypt it into [`data/secrets.eyaml`](../examples/site-config/data/secrets.eyaml.example) using `./scripts/edit-secrets.sh` (write `homelab::backup::password: DEC::PKCS7[<paste password>]!` and save) **or** with `eyaml encrypt`:
   ```bash
   # From ~/git/puppet-homelab:
   read -rsp "Restic password: " val && echo
   printf '%s' "$val" | eyaml encrypt --pkcs7-public-key=keys/public_key.pkcs7.pem --stdin -o string
   unset val
   ```
   Paste the `ENC[PKCS7,...]` output into `data/secrets.eyaml` as `homelab::backup::password`.

---

## 3. Step 2: Configure Cloudflare R2 (Offsite, 10 GB Free / Zero Egress)

### A. Create the bucket and scoped API token in Cloudflare
1. Sign in to `dash.cloudflare.com` and open **Account Home** (not a specific domain), then go to **Storage & databases → R2 Object Storage → Overview** (activate R2 if prompted—requires a payment method on file even for the 10 GB/month free tier).
2. Click **Create bucket**, name it e.g. `homelab-backups` (keep it private; no public access needed).
3. Back on **R2 Object Storage → Overview**, click **Manage** next to **API Tokens** (under **Account Details** on the right, or via the **`{ } API`** menu at the top-right) → **Create API Token**:
   * **Token name:** `homelab-restic-backup`
   * **Permissions:** **Object Read & Write**
   * **Specify bucket(s):** **Apply to specific buckets only** → select `homelab-backups`
   * **TTL:** Forever (or set a reminder to rotate)
4. Click **Create API Token** and copy all three values shown once:
   * **Access Key ID**
   * **Secret Access Key**
   * **S3 Endpoint** (`https://<ACCOUNT_ID>.r2.cloudflarestorage.com`)

### B. Encrypt the R2 URL and credentials into `data/secrets.eyaml`
Either run `./scripts/edit-secrets.sh` and add:
```yaml
homelab::backup::password: DEC::PKCS7[<restic-password>]!
homelab::backup::targets:
  cloudflare_r2:
    repository: DEC::PKCS7[s3:https://<ACCOUNT_ID>.r2.cloudflarestorage.com/homelab-backups/homelab]!
    env:
      AWS_ACCESS_KEY_ID: DEC::PKCS7[<r2-access-key-id>]!
      AWS_SECRET_ACCESS_KEY: DEC::PKCS7[<r2-secret-access-key>]!
```
Or encrypt each value individually on your Mac using `enc` (see [`SECRETS.md`](SECRETS.md)) and paste the `ENC[PKCS7,...]` strings into `data/secrets.eyaml`. Keeping `repository` in `data/secrets.eyaml` also keeps your Cloudflare Account ID out of plaintext Git.

### C. Enable `cloudflare_r2` in `data/homelab.yaml` / `data/services/*.yaml`
Set `enabled: true` in [`data/homelab.yaml` / `data/services/*.yaml`](../data/homelab.yaml) (leaving `repository: ~` since it is provided encrypted in `data/secrets.eyaml`):
```yaml
homelab::backup::targets:
  cloudflare_r2:
    enabled: true
```

### D. Test on the Ubuntu box
After Puppet applies, run the first backup (which runs `restic init` automatically) and verify the snapshot:
```bash
sudo /usr/local/sbin/homelab-backup --target cloudflare_r2
sudo /usr/local/sbin/homelab-backup --snapshots
```

---

## 4. Step 3: Optional Local LAN / USB Destination (`local_lan`)

`local_lan` defaults to `enabled: false` in [`data/homelab.yaml` / `data/services/*.yaml`](../data/homelab.yaml). If you later attach a local USB drive or add a NAS, enable `local_lan` alongside `cloudflare_r2` for a local copy (each destination runs independently so an unreachable LAN target never blocks `cloudflare_r2`).

### Option A: Mounted USB Drive, NFS, or SMB Share (Simplest)
Mount the drive/share (e.g., at `/mnt/backup`), then set in [`data/homelab.yaml` / `data/services/*.yaml`](../data/homelab.yaml):
```yaml
homelab::backup::targets:
  local_lan:
    enabled: true
    repository: '/mnt/backup/homelab'
```
*(Reuses `homelab::backup::password` automatically—no extra per-target secret needed.)*

### Option B: SFTP to a NAS or Linux Server
1. **Create a dedicated `backup` user & directory on the target host** (e.g., `/backups/homelab`).
2. **Generate a dedicated SSH keypair on your Mac** (never reuse your personal SSH key):
   ```bash
   ssh-keygen -t ed25519 -N '' -f /tmp/homelab_backup_sftp_key -C "homelab-backup@mini-pc"
   cat /tmp/homelab_backup_sftp_key.pub
   ```
3. **Install the public key on the NAS** in `/home/backup/.ssh/authorized_keys` (`chmod 600`, owned by `backup:backup`). To restrict this key strictly to SFTP (no shell login or port forwarding), prefix the line with:
   ```text
   restrict,command="/usr/lib/openssh/sftp-server" ssh-ed25519 AAAA... homelab-backup@mini-pc
   ```
4. **Encrypt the private key into `data/secrets.eyaml` and delete `/tmp` files:**
   ```bash
   eyaml encrypt --pkcs7-public-key=keys/public_key.pkcs7.pem -f /tmp/homelab_backup_sftp_key -o string
   rm -f /tmp/homelab_backup_sftp_key /tmp/homelab_backup_sftp_key.pub
   ```
   Paste the `ENC[PKCS7,...]` string into [`data/secrets.eyaml`](../examples/site-config/data/secrets.eyaml.example):
   ```yaml
   homelab::backup::targets:
     local_lan:
       sftp_key_content: ENC[PKCS7,...]
   ```
5. **Pin the NAS SSH host key** (`ssh-keyscan -t ed25519 <nas-ip>`) and enable `local_lan` in [`data/homelab.yaml` / `data/services/*.yaml`](../data/homelab.yaml):
   ```yaml
   homelab::backup::targets:
     local_lan:
       enabled: true
       repository: 'sftp:backup@<nas-ip>:/backups/homelab'
       sftp_known_hosts: '<nas-ip> ssh-ed25519 AAAA...'
   ```
6. **Test on the Ubuntu mini PC (`192.168.1.10`)** after Puppet applies:
   ```bash
   sudo /usr/local/sbin/homelab-backup --target local_lan
   sudo /usr/local/sbin/homelab-backup --snapshots
   ```

### Option C: Restic REST Server (e.g., on a NAS)
```yaml
# data/common.yaml (or put `repository` encrypted in data/secrets.eyaml if it embeds a password)
homelab::backup::targets:
  local_lan:
    enabled: true
    repository: 'rest:https://user:pass@192.168.1.10:8000/homelab'
```

---

## 5. Day-to-Day Commands

```bash
# Run a backup to all enabled targets now
sudo /usr/local/sbin/homelab-backup

# Run a backup to one specific target
sudo /usr/local/sbin/homelab-backup --target cloudflare_r2

# List snapshots across all enabled targets
sudo /usr/local/sbin/homelab-backup --snapshots

# Verify repository integrity now
sudo /usr/local/sbin/homelab-backup --check

# Run a SQLite & VictoriaMetrics restore drill now
sudo /usr/local/sbin/homelab-backup --verify-restore

# Inspect logs & status file
journalctl -u homelab-backup.service -n 50
cat /var/lib/homelab-backup/status.json
```

---

## 6. Restoring from a Snapshot

For a complete bare-metal rebuild from a dead SSD (including temporary router DNS fallback, Puppet re-provisioning, full stateful restore, and Hubitat hub `.lzf` recovery), see the dedicated **[Break-Glass Disaster Recovery Runbook](DISASTER_RECOVERY.md)**.

Quick per-service restore commands:

1. Load a target's environment and restore the latest snapshot into a temporary directory:
   ```bash
   # Cloudflare R2 (or for local_lan SFTP, pass -o "sftp.args=-i '${SFTP_KEY_FILE}' -o IdentitiesOnly=yes -o UserKnownHostsFile='${SFTP_KNOWN_HOSTS}' -o StrictHostKeyChecking=yes"):
   sudo bash -c '
     source /etc/homelab/backup/cloudflare_r2.env
     export RESTIC_REPOSITORY RESTIC_PASSWORD
     restic snapshots
     restic restore latest --tag homelab --target /tmp/homelab-restore
   '
   ```
2. **Restore VictoriaMetrics:**
   ```bash
   sudo systemctl stop victoriametrics
   sudo rsync -a --delete /tmp/homelab-restore/var/lib/homelab-backup/staging/victoriametrics/ /var/lib/victoriametrics/
   sudo chown -R victoriametrics:victoriametrics /var/lib/victoriametrics
   sudo systemctl start victoriametrics
   ```
3. **Restore Home Assistant (`primary` or `secondary`):**
   ```bash
   sudo docker compose -f /opt/homelab/homeassistant/compose.yml stop primary
   sudo rsync -a --delete /tmp/homelab-restore/var/lib/homeassistant/primary/ /var/lib/homeassistant/primary/
   sudo cp /tmp/homelab-restore/var/lib/homelab-backup/staging/homeassistant/primary/home-assistant_v2.db \
     /var/lib/homeassistant/primary/home-assistant_v2.db
   sudo docker compose -f /opt/homelab/homeassistant/compose.yml start primary
   ```
4. **Restore Grafana DB:**
   ```bash
   sudo systemctl stop grafana-server
   sudo install -m 0640 -o grafana -g grafana \
     /tmp/homelab-restore/var/lib/homelab-backup/staging/grafana/grafana.db \
     /var/lib/grafana/grafana.db
   sudo systemctl start grafana-server
   ```
5. **Restore a Hubitat hub (`primary` or `secondary`):**
   Copy `/tmp/homelab-restore/var/lib/homelab-backup/staging/hubitat/<name>/latest.lzf` to your Mac and upload it via the Hubitat web UI under **Settings → Backup and Restore → Restore from local file**.
6. **Restore AdGuard Home UI rules/clients (optional):**
   ```bash
   sudo systemctl stop adguardhome
   sudo install -m 0600 -o adguard -g adguard \
     /tmp/homelab-restore/var/lib/homelab-backup/staging/adguardhome/AdGuardHome.yaml \
     /etc/adguardhome/AdGuardHome.yaml
   sudo /usr/local/sbin/adguardhome-reconcile
   sudo systemctl start adguardhome
   ```
7. Remove `/tmp/homelab-restore` when finished.
