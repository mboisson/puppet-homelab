# Shared Notifications (SMTP & Pushover)

Centralizes SMTP email and Pushover push-notification credentials in one place (`/etc/homelab/notifications.json`, mode `0600`) so Alertmanager, Grafana, Homebox, Wallos, Nextcloud, Caddy ACME, update alerts, LAN watch, DNS reports, `smartd`, and SSH login alerts reuse them without duplicating secrets.

## Quick Reference

- **Puppet class(es):** [`homelab::notifications`](../../site-modules/homelab/manifests/notifications.pp)
- **Default Hiera file(s):** [`data/services/notifications.yaml`](../../data/services/notifications.yaml)
- **Enabled by default:** Always enabled (channels activate when credentials are set)
- **External project page(s):** [Pushover](https://pushover.net/)

## Main Configuration Options

- **`homelab::notifications::smtp_host` / `smtp_port` / `smtp_user` / `smtp_password`:** Shared outbound SMTP relay settings (store credentials in `secrets.eyaml`).
- **`homelab::notifications::mail_from` / `mail_to`:** Default sender (supports `Display Name <addr>` or bare email) and recipient email address.
- **`homelab::notifications::pushover_enabled` / `pushover_user_key` / `pushover_api_token`:** Optional Pushover mobile push notifications reused across Alertmanager and apps.

### Example Site Override

```yaml
# In data/services/notifications.yaml:
homelab::notifications::smtp_host: 'smtp.gmail.com'
homelab::notifications::smtp_port: 587
homelab::notifications::pushover_enabled: true
# Put smtp_user, smtp_password, mail_from, mail_to, and Pushover keys in secrets.eyaml.
```

## All Configuration Options

| Hiera Key | Puppet Type | Default | Description |
| :--- | :--- | :--- | :--- |
| `homelab::notifications::smtp_host` | `Optional[String[1]]` | `undef` | Outbound SMTP server hostname (e.g., `smtp.gmail.com`). |
| `homelab::notifications::smtp_port` | `Optional[Integer[1, 65535]]` | `undef` | Outbound SMTP port (`587` for STARTTLS, `465` for implicit SSL). |
| `homelab::notifications::smtp_use_ssl` | `Optional[Boolean]` | `undef` | Use implicit SMTPS (`465`) instead of STARTTLS (`587`). |
| `homelab::notifications::smtp_user` | `Optional[String[1]]` | `undef` | SMTP authentication username (encrypted in `secrets.eyaml`). |
| `homelab::notifications::smtp_password` | `Optional[String[1]]` | `undef` | SMTP authentication password / App Password (encrypted in `secrets.eyaml`). |
| `homelab::notifications::mail_from` | `Optional[String[1]]` | `undef` | Sender address (`Homelab <user@example.com>` or `user@example.com`). |
| `homelab::notifications::mail_to` | `Optional[String[1]]` | `undef` | Default alert recipient email address. |
| `homelab::notifications::pushover_enabled` | `Optional[Boolean]` | `undef` | Enable Pushover mobile push notifications globally. |
| `homelab::notifications::pushover_user_key` | `Optional[String[1]]` | `undef` | Pushover User Key (encrypted in `secrets.eyaml`). |
| `homelab::notifications::pushover_api_token` | `Optional[String[1]]` | `undef` | Pushover Application API Token (encrypted in `secrets.eyaml`). |

## Related Documentation

[`alertmanager.md`](alertmanager.md) · [`../SECRETS.md`](../SECRETS.md)
