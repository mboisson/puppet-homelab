# Homebox (Home Inventory & Warranties)

Runs **Homebox** (rootless Docker container) for tracking household assets, receipts, serial numbers, warranties, and maintenance schedules. Headlessly provisions the initial admin user, currency, shared SMTP, and optional Pushover notifier; includes online SQLite Restic backups with monthly restore verification.

## Quick Reference

- **Puppet class(es):** [`homelab::homebox`](../../site-modules/homelab/manifests/homebox.pp)
- **Default Hiera file(s):** [`data/services/homebox.yaml`](../../data/services/homebox.yaml)
- **Enabled by default:** `false` (opt-in)
- **External project page(s):** [Homebox](https://homebox.software/) · [Homebox GitHub](https://github.com/sysadminsmedia/homebox)

## Main Configuration Options

- **`homelab::homebox::enabled`:** Enable or tear down Homebox (LAN-only at `inventory.<local_domain>`).
- **`homelab::homebox::admin_name` / `admin_email` / `admin_password` / `currency`:** Headless initial account provisioning and display currency.
- **`homelab::homebox::enable_smtp` / `enable_pushover_notifier`:** Reuse shared `homelab::notifications` SMTP and Pushover credentials.

### Example Site Override

```yaml
homelab::homebox::enabled: true
homelab::homebox::admin_name: 'Admin'
homelab::homebox::currency: 'CAD'
homelab::homebox::enable_pushover_notifier: true
```

## All Configuration Options

| Hiera Key | Puppet Type | Default | Description |
| :--- | :--- | :--- | :--- |
| `homelab::homebox::enabled` | `Boolean` | `false` | Enable Homebox Docker stack, Caddy route, probes, and backups. |
| `homelab::homebox::image` | `String[1]` | `'ghcr.io/sysadminsmedia/homebox:latest-rootless'` | Homebox Docker image (rootless recommended). |
| `homelab::homebox::container_name` | `String[1]` | `'homebox'` | Docker container name. |
| `homelab::homebox::data_dir` | `String[1]` | `'/var/lib/homebox'` | Persistent SQLite DB and uploaded attachment directory. |
| `homelab::homebox::port` | `Integer[1, 65535]` | `3100` | Localhost HTTP port proxied by Caddy. |
| `homelab::homebox::local_host` | `String[1]` | `'inventory'` | Caddy LAN subdomain (default `inventory`). |
| `homelab::homebox::memory_limit` | `String[1]` | `'256m'` | Docker memory limit. |
| `homelab::homebox::log_level` | `Enum['debug', 'info', 'warn', 'error']` | `'warn'` | Homebox log level (`debug`, `info`, `warn`, `error`). |
| `homelab::homebox::max_upload_mb` | `Integer[1, 100]` | `25` | Maximum attachment upload size in MB. |
| `homelab::homebox::allow_registration` | `Boolean` | `false` | Allow self-service user registration. |
| `homelab::homebox::enable_smtp` | `Boolean` | `true` | Configure Homebox SMTP from `homelab::notifications`. |
| `homelab::homebox::admin_name` | `String[1]` | `'Admin'` | Initial provisioned admin display name. |
| `homelab::homebox::admin_email` | `Optional[String[1]]` | `undef` | Initial provisioned admin login email (defaults to `homelab::notifications::mail_to`). |
| `homelab::homebox::admin_password` | `Optional[String[1]]` | `undef` | Initial provisioned admin password (encrypted in `secrets.eyaml`). |
| `homelab::homebox::currency` | `String[1]` | `'USD'` | ISO 4217 currency code (e.g., `USD`, `CAD`, `EUR`). |
| `homelab::homebox::enable_pushover_notifier` | `Boolean` | `false` | Auto-provision a Pushover notifier using shared `homelab::notifications` keys. |
| `homelab::homebox::api_key_pepper` | `Optional[String[1]]` | `undef` | Optional explicit API key pepper (auto-generated on host if omitted). |
| `homelab::homebox::auto_update` | `Boolean` | `false` | Enable weekly automatic container updates. |
| `homelab::homebox::auto_update_schedule` | `String[1]` | `'Sun *-*-* 04:00:00'` | Systemd `OnCalendar` schedule for auto-updates. |

## Related Documentation

[`../OPTIONAL_SERVICES.md`](../OPTIONAL_SERVICES.md) · [`notifications.md`](notifications.md) · [`backup.md`](backup.md)
