# Home Assistant (Multi-Instance Docker)

Runs any number of isolated **Home Assistant** Docker containers from a single Compose stack (`/opt/homelab/homeassistant/compose.yml`), supporting `host` networking + `/run/dbus` for Bluetooth/BLE/mDNS on primary instances and `bridge` networking on distinct ports for additional isolated instances. Automatically injects `trusted_proxies`, registers Caddy routes & split-DNS rewrites, and includes online SQLite backups of every instance in Restic.

## Quick Reference

- **Puppet class(es):** [`homelab::homeassistant`](../../site-modules/homelab/manifests/homeassistant.pp)
- **Default Hiera file(s):** [`data/services/homeassistant.yaml`](../../data/services/homeassistant.yaml)
- **Enabled by default:** Active when `instances` is non-empty
- **External project page(s):** [Home Assistant](https://www.home-assistant.io/) · [Home Assistant Container Docs](https://www.home-assistant.io/installation/linux#install-home-assistant-container)

## Main Configuration Options

- **`homelab::homeassistant::instances`:** Hash of instances (`container_name`, `config_dir`, `network_mode`, `port`, `local_host`, `mount_dbus`, `bind_addr`, `allowed_cidrs`, `devices`).
- **`homelab::homeassistant::image` / `auto_update`:** Container image tag and optional weekly auto-update timer.
- **`homelab::homeassistant::trusted_proxies`:** Proxy CIDRs injected cleanly for Caddy reverse proxying.

### Example Site Override

```yaml
homelab::homeassistant::instances:
  primary:
    container_name: 'homeassistant'
    config_dir: '/var/lib/homeassistant/primary'
    network_mode: 'host'
    port: 8123
    local_host: 'ha'
    mount_dbus: true
  secondary:
    container_name: 'homeassistant-secondary'
    config_dir: '/var/lib/homeassistant/secondary'
    network_mode: 'bridge'
    port: 9000
    local_host: 'ha-secondary'
    mount_dbus: false
```

## All Configuration Options

| Hiera Key | Puppet Type | Default | Description |
| :--- | :--- | :--- | :--- |
| `homelab::homeassistant::image` | `String[1]` | `'ghcr.io/home-assistant/home-assistant:stable'` | Home Assistant container image reference. |
| `homelab::homeassistant::trusted_proxies` | `Array[String[1]]` | `['127.0.0.1', '::1', '172.16.0.0/12']` | Proxy CIDRs trusted for `X-Forwarded-For` headers. |
| `homelab::homeassistant::auto_update` | `Boolean` | `false` | Enable weekly automatic container image updates. |
| `homelab::homeassistant::auto_update_schedule` | `String[1]` | `'Sun *-*-* 03:30:00'` | Systemd `OnCalendar` schedule for auto-updates. |
| `homelab::homeassistant::instances` | `Hash[String[1], Hash]` | `{}` | Hash of Home Assistant instance definitions (supports 1, 2, or more isolated instances). |

## Related Documentation

[`bluetooth.md`](bluetooth.md) · [`caddy.md`](caddy.md) · [`backup.md`](backup.md) · [`../ARCHITECTURE.md`](../ARCHITECTURE.md)
