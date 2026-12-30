# Prometheus Alertmanager

Unified alert routing, deduplication, and timed silence engine (bare-metal Ubuntu APT, bound to `127.0.0.1:9093`) with a self-contained static Web UI at `alerts.<local_domain>`. Receives alerts from Grafana, `homelab-update-check`, `homelab-lan-watch`, `smartd`, SSH logins, and `puppet-homelab-sync`, delivering them via shared SMTP and optional Pushover.

![Homelab Alertmanager Web UI](../images/alertmanager.png)

## Quick Reference

- **Puppet class(es):** [`homelab::alertmanager`](../../site-modules/homelab/manifests/alertmanager.pp)
- **Default Hiera file(s):** [`data/services/alertmanager.yaml`](../../data/services/alertmanager.yaml)
- **Enabled by default:** `true`
- **External project page(s):** [Prometheus Alertmanager](https://prometheus.io/docs/alerting/latest/alertmanager/)

## Main Configuration Options

- **`homelab::alertmanager::critical_repeat` / `warning_repeat` / `info_repeat`:** Notification repeat intervals per severity tier.
- **`homelab::alertmanager::pushover_enabled` / `pushover_min_severity` / `pushover_priority`:** Override Pushover routing and mobile alert urgency (inherits from `homelab::notifications` when unset).
- **`homelab::alertmanager::extra_receivers` / `extra_routes` / `inhibit_rules` / `mute_time_intervals`:** Extend Alertmanager with webhooks (Slack, Discord, ntfy), quiet hours, or custom inhibition rules.

### Example Site Override

```yaml
homelab::alertmanager::pushover_min_severity: 'critical'
homelab::alertmanager::pushover_priority: '1'
homelab::alertmanager::warning_repeat: '168h'
```

## All Configuration Options

| Hiera Key | Puppet Type | Default | Description |
| :--- | :--- | :--- | :--- |
| `homelab::alertmanager::enabled` | `Boolean` | `true` | Enable Prometheus Alertmanager. |
| `homelab::alertmanager::port` | `Integer[1, 65535]` | `9093` | HTTP API & Web UI port on `127.0.0.1`. |
| `homelab::alertmanager::local_host` | `String[1]` | `'alerts'` | Caddy subdomain under `homelab::local_domain` (default `alerts`). |
| `homelab::alertmanager::resolve_timeout` | `String[1]` | `'5m'` | Default time after which an alert is declared resolved if not updated. |
| `homelab::alertmanager::group_by` | `Array[String[1]]` | `['alertname', 'category']` | Alert labels used to group notifications. |
| `homelab::alertmanager::group_wait` | `String[1]` | `'30s'` | Initial wait before sending a notification for a new alert group. |
| `homelab::alertmanager::group_interval` | `String[1]` | `'5m'` | Wait before sending new alerts added to an existing group. |
| `homelab::alertmanager::critical_repeat` | `String[1]` | `'24h'` | Repeat interval for `severity=critical` alerts. |
| `homelab::alertmanager::warning_repeat` | `String[1]` | `'168h'` | Repeat interval for `severity=warning` alerts. |
| `homelab::alertmanager::info_repeat` | `String[1]` | `'720h'` | Repeat interval for `severity=info` alerts. |
| `homelab::alertmanager::smtp_require_tls` | `Boolean` | `true` | Require TLS on SMTP delivery (`true` by default). |
| `homelab::alertmanager::pushover_enabled` | `Optional[Boolean]` | `undef` | Enable/disable Pushover for Alertmanager (`undef` inherits `homelab::notifications::pushover_enabled`). |
| `homelab::alertmanager::pushover_user_key` | `Optional[String[1]]` | `undef` | Optional per-service Pushover User Key override. |
| `homelab::alertmanager::pushover_api_token` | `Optional[String[1]]` | `undef` | Optional per-service Pushover API Token override. |
| `homelab::alertmanager::pushover_min_severity` | `Enum['critical', 'warning', 'all']` | `'critical'` | Lowest severity sent to Pushover (`critical`, `warning`, or `all`). |
| `homelab::alertmanager::pushover_priority` | `Enum['0', '1', '2']` | `'1'` | Pushover firing priority (`0` normal, `1` high/bypass quiet hours, `2` emergency). |
| `homelab::alertmanager::pushover_retry` | `String[1]` | `'5m'` | Retry interval for emergency (`priority: '2'`) Pushover alerts. |
| `homelab::alertmanager::pushover_expire` | `String[1]` | `'1h'` | Expiration window for emergency (`priority: '2'`) Pushover alerts. |
| `homelab::alertmanager::pushover_sound` | `String[1]` | `'siren'` | Pushover notification sound for high/emergency alerts. |
| `homelab::alertmanager::pushover_send_resolved` | `Boolean` | `true` | Send a Pushover notification when firing alerts resolve. |
| `homelab::alertmanager::extra_receivers` | `Array[Hash]` | `[]` | Additional raw Alertmanager receiver definitions. |
| `homelab::alertmanager::extra_routes` | `Array[Hash]` | `[]` | Additional Alertmanager routing rules prepended before defaults. |
| `homelab::alertmanager::inhibit_rules` | `Array[Hash]` | `[]` | Alertmanager inhibition rules. |
| `homelab::alertmanager::mute_time_intervals` | `Array[Hash]` | `[]` | Alertmanager mute time intervals (quiet hours). |

## Related Documentation

[`notifications.md`](notifications.md) · [`grafana.md`](grafana.md) · [`../ARCHITECTURE.md`](../ARCHITECTURE.md)
