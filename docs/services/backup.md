# Encrypted Multi-Destination Backups (Restic)

Performs zero-downtime nightly encrypted backups using **Restic** to any number of independent destinations (Cloudflare R2, AWS S3, Backblaze B2, SFTP/NAS, REST server, or local USB). Automatically snapshots VictoriaMetrics, all Home Assistant instances, Grafana, AdGuard Home, enabled Hubitat hubs (`homelab::hubitat_hubs`), ASUS router config, and enabled optional apps (Scrypted, Homebox, Wallos, Nextcloud), with weekly `restic check` verification and monthly automated SQLite/PostgreSQL restore drills.

## Quick Reference

- **Puppet class(es):** [`homelab::backup`](../../site-modules/homelab/manifests/backup.pp)
- **Default Hiera file(s):** [`data/services/backup.yaml`](../../data/services/backup.yaml)
- **Enabled by default:** `true` (timers activate once at least one target is enabled)
- **External project page(s):** [Restic](https://restic.net/) · [Cloudflare R2](https://developers.cloudflare.com/r2/)

## Main Configuration Options

- **`homelab::backup::targets`:** Map of backup destinations (`enabled`, `repository`, `keep_daily/weekly/monthly/yearly`, `env`, `sftp_key_content`, `sftp_known_hosts`, `extra_paths`, `create_extra_paths`).
- **`homelab::backup::create_extra_paths`:** Automatically create missing per-target `extra_paths` directories (defaults to `true`; each target defaults to `/home/<admin_user>/homelab-backups/<target>`). Symlinks inside these folders are followed so Restic backs up both the symlink entries and their resolved targets while preserving filesystem structure on restore.
- **`homelab::backup::password`:** Shared Restic encryption passphrase (encrypted in `secrets.eyaml`).
- **`homelab::backup::run_schedule` / `check_schedule` / `verify_schedule`:** Systemd schedules for nightly backups, weekly integrity checks, and monthly restore drills.
- **`homelab::backup::heartbeat_url`:** Optional external dead-man's-switch URL pinged on backup start/success/failure.

### Example Site Override

```yaml
homelab::backup::targets:
  cloudflare_r2:
    enabled: true
    repository: ~ # set encrypted in secrets.eyaml
    keep_daily: 7
    keep_weekly: 4
    keep_monthly: 12
    keep_yearly: 3
    env:
      AWS_DEFAULT_REGION: 'auto'
```

## All Configuration Options

| Hiera Key | Puppet Type | Default | Description |
| :--- | :--- | :--- | :--- |
| `homelab::backup::enabled` | `Boolean` | `true` | Master toggle for Restic backups. |
| `homelab::backup::run_schedule` | `String[1]` | `'*-*-* 02:30:00'` | Systemd `OnCalendar` schedule for nightly backups. |
| `homelab::backup::check_schedule` | `String[1]` | `'Sun *-*-* 04:30:00'` | Systemd `OnCalendar` schedule for weekly `restic check`. |
| `homelab::backup::verify_schedule` | `String[1]` | `'*-*-01 05:00:00'` | Systemd `OnCalendar` schedule for monthly automated restore drills. |
| `homelab::backup::check_read_subset` | `String[1]` | `'5%'` | Data subset verified during `restic check --read-data-subset`. |
| `homelab::backup::max_age_hours` | `Integer[1]` | `36` | Hours before a stale backup triggers `HomelabBackupStale` / `HomelabBackupIssue`. |
| `homelab::backup::staging_dir` | `String[1]` | `'/var/lib/homelab-backup/staging'` | Temporary local staging directory for snapshots. |
| `homelab::backup::create_extra_paths` | `Boolean` | `true` | Automatically create missing per-target `extra_paths` directories (overridable per target via `targets.<name>.create_extra_paths`). |
| `homelab::backup::password` | `Optional[String[1]]` | `undef` | Restic repository encryption passphrase (encrypted in `secrets.eyaml`). |
| `homelab::backup::heartbeat_url` | `Optional[String[1]]` | `undef` | External backup dead-man's-switch URL (encrypted in `secrets.eyaml`). |
| `homelab::backup::targets` | `Hash[String[1], Hash]` | `{}` | Hash of backup destination definitions (S3/R2, SFTP, REST, local path). Optional per-target `extra_paths` defaults to `['/home/<first_admin_user>/homelab-backups/<target>']` (set `[]` to disable); symlinks inside are followed with both the symlink and target backed up to preserve structure on restore. |

## Related Documentation

[`../BACKUPS.md`](../BACKUPS.md) · [`../DISASTER_RECOVERY.md`](../DISASTER_RECOVERY.md)
