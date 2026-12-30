# Daily Update, Expiry & Health Alerts

Runs a daily health and update sweep (`homelab-update-check.timer`, plus `smartd` real-time disk failure hooks) checking pending APT upgrades, reboot-required flags, Docker image and GitHub release updates, `fwupd` firmware, Bluetooth firmware upstream commits, disk/SMART/kernel I/O errors, backup and Hubitat export freshness, domain RDAP expiry, GPG/PKCS7 key expiry, and long-running `remote_access` reminders — pushing individual silenceable alerts into Alertmanager with direct SMTP fallback.

## Quick Reference

- **Puppet class(es):** [`homelab::update_alerts`](../../site-modules/homelab/manifests/update_alerts.pp)
- **Default Hiera file(s):** [`data/services/update_alerts.yaml`](../../data/services/update_alerts.yaml)
- **Enabled by default:** `true`
- **External project page(s):** [fwupd / LVFS](https://fwupd.org/) · [smartmontools (smartd)](https://www.smartmontools.org/)

## Main Configuration Options

- **`homelab::update_alerts::enabled` / `run_schedule`:** Enable daily sweep (default `08:00` local time).
- **`homelab::update_alerts::disk_warn_percent` / `check_smart` / `check_fwupd`:** Configure storage and firmware health checks.
- **`homelab::update_alerts::domain_expiry_warn_days` / `key_expiry_warn_days` / `remote_access_remind_days`:** Customize expiry and travel-switch reminder windows (`0` disables each check).

### Example Site Override

```yaml
homelab::update_alerts::run_schedule: '*-*-* 08:00:00'
homelab::update_alerts::disk_warn_percent: 85
homelab::update_alerts::domain_expiry_warn_days: 30
homelab::update_alerts::remote_access_remind_days: 7
```

## All Configuration Options

| Hiera Key | Puppet Type | Default | Description |
| :--- | :--- | :--- | :--- |
| `homelab::update_alerts::enabled` | `Boolean` | `true` | Enable daily update and health alert timer. |
| `homelab::update_alerts::run_schedule` | `String[1]` | `'*-*-* 08:00:00'` | Systemd `OnCalendar` schedule for daily checks. |
| `homelab::update_alerts::remind_interval_days` | `Integer[1]` | `7` | Reminder cadence in days for persistent non-critical update notices. |
| `homelab::update_alerts::health_remind_interval_days` | `Integer[1]` | `1` | Reminder cadence in days for critical health alerts. |
| `homelab::update_alerts::disk_warn_percent` | `Integer[50, 99]` | `85` | Filesystem usage warning threshold (%). |
| `homelab::update_alerts::disk_paths` | `Array[String[1]]` | `['/']` | Mount points checked for disk usage. |
| `homelab::update_alerts::check_smart` | `Boolean` | `true` | Check NVMe/SATA SMART status and kernel storage I/O errors. |
| `homelab::update_alerts::check_fwupd` | `Boolean` | `true` | Check LVFS `fwupd` BIOS/NVMe firmware updates. |
| `homelab::update_alerts::remote_access_remind_days` | `Integer[0]` | `7` | Days before reminding that `homelab::remote_access` is still `true` (`0` disables). |
| `homelab::update_alerts::domain_expiry_warn_days` | `Integer[0]` | `30` | Days before `homelab::domain` RDAP expiration triggers an alert (`0` disables). |
| `homelab::update_alerts::key_expiry_warn_days` | `Integer[0]` | `30` | Days before GPG or `eyaml` PKCS7 cert expiry triggers an alert (`0` disables). |
| `homelab::update_alerts::smtp_host` | `Optional[String[1]]` | `undef` | Optional legacy SMTP host override (prefer `homelab::notifications::smtp_host`). |
| `homelab::update_alerts::smtp_port` | `Integer[1, 65535]` | `587` | Optional legacy SMTP port override. |
| `homelab::update_alerts::smtp_use_ssl` | `Boolean` | `false` | Optional legacy SMTP SSL override. |
| `homelab::update_alerts::smtp_user` | `Optional[String[1]]` | `undef` | Optional legacy SMTP user override. |
| `homelab::update_alerts::smtp_password` | `Optional[String[1]]` | `undef` | Optional legacy SMTP password override. |
| `homelab::update_alerts::mail_from` | `Optional[String[1]]` | `undef` | Optional legacy sender email override. |
| `homelab::update_alerts::mail_to` | `Optional[String[1]]` | `undef` | Optional legacy recipient email override. |

## Related Documentation

[`notifications.md`](notifications.md) · [`alertmanager.md`](alertmanager.md) · [`../SECURITY.md`](../SECURITY.md)
