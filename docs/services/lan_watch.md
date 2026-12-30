# LAN New-Device Detector

Periodically runs `arp-scan` on the host's LAN interface (0 MB idle RAM between scans), records known MAC addresses, enriches them with router DHCP hostnames when `homelab::router` is enabled, exports online/known/new device counts to VictoriaMetrics, and pushes `HomelabNewLanDevice` alerts to Alertmanager when an unknown MAC appears.

## Quick Reference

- **Puppet class(es):** [`homelab::lan_watch`](../../site-modules/homelab/manifests/lan_watch.pp)
- **Default Hiera file(s):** [`data/services/lan_watch.yaml`](../../data/services/lan_watch.yaml)
- **Enabled by default:** `false` (opt-in)
- **External project page(s):** [arp-scan](https://github.com/royhills/arp-scan)

## Main Configuration Options

- **`homelab::lan_watch::enabled` / `interval`:** Enable periodic ARP scanning (default every `5min`).
- **`homelab::lan_watch::known_devices`:** Map of `MAC => Friendly Name` suppressing unknown-device alerts.
- **`homelab::lan_watch::ignore_randomized_macs` / `ignore_macs`:** Mute alerts for locally-administered (iOS/Android Private Wi-Fi) MACs or specific MAC addresses.

### Example Site Override

```yaml
homelab::lan_watch::enabled: true
homelab::lan_watch::ignore_randomized_macs: true
homelab::lan_watch::known_devices:
  '02:00:00:00:00:01': 'Router'
  '02:00:00:00:00:02': 'Homelab Server'
```

## All Configuration Options

| Hiera Key | Puppet Type | Default | Description |
| :--- | :--- | :--- | :--- |
| `homelab::lan_watch::enabled` | `Boolean` | `false` | Enable `homelab-lan-watch.timer`. |
| `homelab::lan_watch::interval` | `String[1]` | `'5min'` | ARP scan interval. |
| `homelab::lan_watch::interface` | `Optional[String[1]]` | `undef` | Network interface to scan (`undef` auto-detects the default-route interface). |
| `homelab::lan_watch::ignore_randomized_macs` | `Boolean` | `false` | Suppress alerts for locally-administered / randomized MAC addresses. |
| `homelab::lan_watch::email_baseline` | `Boolean` | `true` | Send a one-time baseline inventory summary on first scan. |
| `homelab::lan_watch::known_devices` | `Hash[String[1], String[1]]` | `{}` | Hash of `MAC => Friendly Name` for known devices. |
| `homelab::lan_watch::ignore_macs` | `Array[String[1]]` | `[]` | List of MAC addresses ignored completely. |

## Related Documentation

[`router.md`](router.md) · [`alertmanager.md`](alertmanager.md) · [`../ARCHITECTURE.md`](../ARCHITECTURE.md)
