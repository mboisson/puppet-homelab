# Wallos (Subscription Tracker)

Runs **Wallos** in Docker (`subs.<local_domain>`) to track recurring bills, renewals, and annual subscriptions. Headlessly provisions the admin account, currency, shared SMTP, and optional Pushover renewal alerts, with online SQLite backups folded into Restic.

## Quick Reference

- **Puppet class(es):** [`homelab::wallos`](../../site-modules/homelab/manifests/wallos.pp)
- **Default Hiera file(s):** [`data/services/wallos.yaml`](../../data/services/wallos.yaml)
- **Enabled by default:** `false` (opt-in)
- **External project page(s):** [Wallos](https://wallosapp.com/) · [Wallos GitHub](https://github.com/ellite/Wallos)

## Main Configuration Options

- **`homelab::wallos::enabled`:** Enable or tear down Wallos cleanly.
- **`homelab::wallos::admin_username` / `admin_email` / `admin_password` / `currency` / `language`:** Initial admin account and locale defaults.
- **`homelab::wallos::enable_smtp_notifications` / `enable_pushover_notifications`:** Reuse shared `homelab::notifications` channels for renewal reminders.

### Example Site Override

```yaml
homelab::wallos::enabled: true
homelab::wallos::currency: 'CAD'
homelab::wallos::enable_pushover_notifications: true
```

## All Configuration Options

| Hiera Key | Puppet Type | Default | Description |
| :--- | :--- | :--- | :--- |
| `homelab::wallos::enabled` | `Boolean` | `false` | Enable Wallos Docker stack, Caddy route, probes, and backups. |
| `homelab::wallos::image` | `String[1]` | `'bellamy/wallos:latest'` | Wallos Docker image. |
| `homelab::wallos::container_name` | `String[1]` | `'wallos'` | Docker container name. |
| `homelab::wallos::data_dir` | `String[1]` | `'/var/lib/wallos'` | Persistent SQLite DB and logos directory. |
| `homelab::wallos::port` | `Integer[1, 65535]` | `8282` | Localhost HTTP port proxied by Caddy. |
| `homelab::wallos::local_host` | `String[1]` | `'subs'` | Caddy LAN subdomain (default `subs`). |
| `homelab::wallos::memory_limit` | `String[1]` | `'256m'` | Docker memory limit. |
| `homelab::wallos::admin_username` | `String[1]` | `'admin'` | Initial admin username. |
| `homelab::wallos::admin_email` | `Optional[String[1]]` | `undef` | Initial admin email (defaults to `homelab::notifications::mail_to`). |
| `homelab::wallos::admin_password` | `Optional[String[1]]` | `undef` | Initial admin password (encrypted in `secrets.eyaml`). |
| `homelab::wallos::currency` | `String[1]` | `'USD'` | Default ISO 4217 currency code. |
| `homelab::wallos::language` | `String[1]` | `'en'` | Default UI language code (e.g., `en`, `fr`). |
| `homelab::wallos::allow_registration` | `Boolean` | `false` | Allow new user registrations. |
| `homelab::wallos::enable_smtp_notifications` | `Boolean` | `true` | Configure Wallos email reminders from `homelab::notifications`. |
| `homelab::wallos::enable_pushover_notifications` | `Boolean` | `false` | Configure Wallos Pushover reminders from `homelab::notifications`. |
| `homelab::wallos::auto_update` | `Boolean` | `false` | Enable weekly automatic container updates. |
| `homelab::wallos::auto_update_schedule` | `String[1]` | `'Sun *-*-* 04:15:00'` | Systemd `OnCalendar` schedule for auto-updates. |

## Related Documentation

[`../OPTIONAL_SERVICES.md`](../OPTIONAL_SERVICES.md) · [`notifications.md`](notifications.md) · [`backup.md`](backup.md)
