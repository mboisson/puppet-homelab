# Nextcloud (Files, CalDAV & CardDAV)

Deploys a LAN-only **Nextcloud** stack (`nextcloud` + PostgreSQL 16 + Redis 7) behind Caddy (`cloud.<local_domain>`) with automatic `.well-known/{caldav,carddav,webfinger,nodeinfo}` redirects, 5-minute systemd `cron.php` execution, headless `occ` provisioning (SMTP, TOTP 2FA, phone region, chunked uploads, maintenance window), and nightly consistent `pg_dump` + user-file Restic backups.

## Quick Reference

- **Puppet class(es):** [`homelab::nextcloud`](../../site-modules/homelab/manifests/nextcloud.pp)
- **Default Hiera file(s):** [`data/services/nextcloud.yaml`](../../data/services/nextcloud.yaml)
- **Enabled by default:** `false` (opt-in)
- **External project page(s):** [Nextcloud](https://nextcloud.com/) · [Nextcloud Admin Manual](https://docs.nextcloud.com/server/latest/admin_manual/)

## Main Configuration Options

- **`homelab::nextcloud::enabled`:** Enable or tear down the 3-container Nextcloud stack.
- **`homelab::nextcloud::admin_user` / `admin_password` / `default_phone_region`:** Headless admin user and regional formatting.
- **`homelab::nextcloud::backup_data`:** Include user files alongside PostgreSQL dumps and `config.php` in nightly Restic backups.
- **`homelab::nextcloud::enable_totp_app` / `enable_smtp`:** Pre-install TOTP 2FA and wire shared `homelab::notifications` SMTP.

### Example Site Override

```yaml
homelab::nextcloud::enabled: true
homelab::nextcloud::admin_user: 'admin'
homelab::nextcloud::default_phone_region: 'CA'
homelab::nextcloud::backup_data: true
```

## All Configuration Options

| Hiera Key | Puppet Type | Default | Description |
| :--- | :--- | :--- | :--- |
| `homelab::nextcloud::enabled` | `Boolean` | `false` | Enable Nextcloud + Postgres + Redis stack, cron timer, Caddy route, and backups. |
| `homelab::nextcloud::image` | `String[1]` | `'nextcloud:35-apache'` | Nextcloud Docker image. |
| `homelab::nextcloud::db_image` | `String[1]` | `'postgres:16-alpine'` | PostgreSQL Docker image. |
| `homelab::nextcloud::redis_image` | `String[1]` | `'redis:7-alpine'` | Redis Docker image. |
| `homelab::nextcloud::container_name` | `String[1]` | `'nextcloud'` | Nextcloud app container name. |
| `homelab::nextcloud::db_container_name` | `String[1]` | `'nextcloud-db'` | PostgreSQL container name. |
| `homelab::nextcloud::redis_container_name` | `String[1]` | `'nextcloud-redis'` | Redis container name. |
| `homelab::nextcloud::data_dir` | `String[1]` | `'/var/lib/nextcloud'` | Persistent host directory for Nextcloud app, user files, and Postgres DB. |
| `homelab::nextcloud::port` | `Integer[1, 65535]` | `8080` | Localhost HTTP port proxied by Caddy. |
| `homelab::nextcloud::local_host` | `String[1]` | `'cloud'` | Caddy LAN subdomain (default `cloud`). |
| `homelab::nextcloud::memory_limit` | `String[1]` | `'1g'` | Nextcloud app container memory limit. |
| `homelab::nextcloud::db_memory_limit` | `String[1]` | `'512m'` | PostgreSQL container memory limit. |
| `homelab::nextcloud::redis_memory_limit` | `String[1]` | `'192m'` | Redis container memory limit. |
| `homelab::nextcloud::php_memory_limit` | `String[1]` | `'512M'` | PHP `memory_limit` inside Nextcloud. |
| `homelab::nextcloud::php_upload_limit` | `String[1]` | `'2G'` | PHP `upload_max_filesize` / `post_max_size`. |
| `homelab::nextcloud::db_name` | `String[1]` | `'nextcloud'` | PostgreSQL database name. |
| `homelab::nextcloud::db_user` | `String[1]` | `'nextcloud'` | PostgreSQL username. |
| `homelab::nextcloud::db_password` | `Optional[String[1]]` | `undef` | Optional explicit Postgres password (auto-generated host-locally if omitted). |
| `homelab::nextcloud::admin_user` | `String[1]` | `'admin'` | Initial Nextcloud admin username. |
| `homelab::nextcloud::admin_password` | `Optional[String[1]]` | `undef` | Initial Nextcloud admin password (encrypted in `secrets.eyaml`). |
| `homelab::nextcloud::default_phone_region` | `Optional[String[1]]` | `undef` | Optional ISO 3166-1 alpha-2 country code (e.g., `US`, `CA`). |
| `homelab::nextcloud::maintenance_window_utc` | `Integer[0, 23]` | `1` | UTC hour (`0`-`23`) for Nextcloud background maintenance jobs. |
| `homelab::nextcloud::chunk_upload_mb` | `Integer[1, 100]` | `50` | Web/client upload chunk size in MB. |
| `homelab::nextcloud::trusted_proxies` | `Array[String[1]]` | `['127.0.0.1', '::1', '172.16.0.0/12']` | Proxy CIDRs trusted by Nextcloud. |
| `homelab::nextcloud::enable_smtp` | `Boolean` | `true` | Configure Nextcloud SMTP from `homelab::notifications`. |
| `homelab::nextcloud::enable_totp_app` | `Boolean` | `true` | Install and enable Nextcloud's `twofactor_totp` app. |
| `homelab::nextcloud::backup_data` | `Boolean` | `true` | Include user files in nightly Restic backups (DB and config are always backed up). |
| `homelab::nextcloud::auto_update` | `Boolean` | `true` | Enable weekly automatic container updates within the pinned major tags (`nextcloud:35-apache`, `postgres:16-alpine`, `redis:7-alpine` — pulls minor/security patches without skipping major versions). |
| `homelab::nextcloud::auto_update_schedule` | `String[1]` | `'Sun *-*-* 04:45:00'` | Systemd `OnCalendar` schedule for auto-updates. |

## Related Documentation

[`../OPTIONAL_SERVICES.md`](../OPTIONAL_SERVICES.md) · [`caddy.md`](caddy.md) · [`backup.md`](backup.md)
