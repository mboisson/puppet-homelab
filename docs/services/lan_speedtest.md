# OpenSpeedTest (Local LAN/Wi-Fi Speedtest)

Runs a stateless, lightweight HTML5 **OpenSpeedTest** Docker container behind Caddy (`speed.<local_domain>` with streaming `flush_interval -1`) to benchmark internal Wi-Fi, Ethernet, and VPN throughput directly from any browser.

![OpenSpeedTest LAN Speedtest UI](../images/speedtest.png)

## Quick Reference

- **Puppet class(es):** [`homelab::lan_speedtest`](../../site-modules/homelab/manifests/lan_speedtest.pp)
- **Default Hiera file(s):** [`data/services/lan_speedtest.yaml`](../../data/services/lan_speedtest.yaml)
- **Enabled by default:** `false` (opt-in)
- **External project page(s):** [OpenSpeedTest](https://openspeedtest.com/)

## Main Configuration Options

- **`homelab::lan_speedtest::enabled`:** Enable or tear down OpenSpeedTest cleanly.
- **`homelab::lan_speedtest::local_host` / `port`:** Caddy subdomain (`speed`) and localhost port (`3001`).

### Example Site Override

```yaml
homelab::lan_speedtest::enabled: true
```

## All Configuration Options

| Hiera Key | Puppet Type | Default | Description |
| :--- | :--- | :--- | :--- |
| `homelab::lan_speedtest::enabled` | `Boolean` | `false` | Enable OpenSpeedTest Docker container and Caddy route. |
| `homelab::lan_speedtest::image` | `String[1]` | `'openspeedtest/latest'` | OpenSpeedTest Docker image. |
| `homelab::lan_speedtest::container_name` | `String[1]` | `'openspeedtest'` | Docker container name. |
| `homelab::lan_speedtest::port` | `Integer[1, 65535]` | `3001` | Localhost HTTP port proxied by Caddy. |
| `homelab::lan_speedtest::local_host` | `String[1]` | `'speed'` | Caddy LAN subdomain (default `speed`). |
| `homelab::lan_speedtest::memory_limit` | `String[1]` | `'128m'` | Docker memory limit. |
| `homelab::lan_speedtest::auto_update` | `Boolean` | `true` | Enable weekly automatic container updates (stateless image; safe to update automatically). |
| `homelab::lan_speedtest::auto_update_schedule` | `String[1]` | `'Sun *-*-* 04:30:00'` | Systemd `OnCalendar` schedule for auto-updates. |

## Related Documentation

[`../OPTIONAL_SERVICES.md`](../OPTIONAL_SERVICES.md) · [`caddy.md`](caddy.md)
