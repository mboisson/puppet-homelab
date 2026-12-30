# Scrypted (HomeKit Secure Video Camera Bridge)

Runs **Scrypted** in Docker (`host` networking for mDNS/HomeKit discovery) to bridge RTSP/ONVIF/Reolink IP cameras into Apple HomeKit Secure Video (HKSV). Automatically wired into Caddy (`scrypted.<local_domain>`), AdGuard split-DNS, Portal, Blackbox probes, and crash-consistent LevelDB Restic backups. Performs zero-resource teardown when disabled.

## Quick Reference

- **Puppet class(es):** [`homelab::scrypted`](../../site-modules/homelab/manifests/scrypted.pp)
- **Default Hiera file(s):** [`data/services/scrypted.yaml`](../../data/services/scrypted.yaml)
- **Enabled by default:** `false` (opt-in)
- **External project page(s):** [Scrypted](https://www.scrypted.app/) · [Scrypted Docs](https://docs.scrypted.app/)

## Main Configuration Options

- **`homelab::scrypted::enabled`:** Enable or tear down Scrypted cleanly (data in `data_dir` is preserved).
- **`homelab::scrypted::enable_hwaccel`:** Pass `/dev/dri` into the container for Intel Quick Sync / VA-API hardware transcoding.
- **`homelab::scrypted::memory_limit`:** Docker container memory cap (default `1g`).

### Example Site Override

```yaml
homelab::scrypted::enabled: true
homelab::scrypted::enable_hwaccel: true
homelab::scrypted::memory_limit: '1g'
```

## All Configuration Options

| Hiera Key | Puppet Type | Default | Description |
| :--- | :--- | :--- | :--- |
| `homelab::scrypted::enabled` | `Boolean` | `false` | Enable Scrypted Docker stack, Caddy route, probes, and backups. |
| `homelab::scrypted::image` | `String[1]` | `'ghcr.io/koush/scrypted:latest'` | Scrypted Docker image. |
| `homelab::scrypted::container_name` | `String[1]` | `'scrypted'` | Docker container name. |
| `homelab::scrypted::data_dir` | `String[1]` | `'/var/lib/scrypted'` | Persistent host volume path for Scrypted DB and plugins. |
| `homelab::scrypted::http_port` | `Integer[1, 65535]` | `11080` | Scrypted HTTP web UI port. |
| `homelab::scrypted::https_port` | `Integer[1, 65535]` | `10443` | Scrypted HTTPS web UI port. |
| `homelab::scrypted::local_host` | `String[1]` | `'scrypted'` | Caddy LAN subdomain (default `scrypted`). |
| `homelab::scrypted::memory_limit` | `String[1]` | `'1g'` | Docker memory limit. |
| `homelab::scrypted::enable_hwaccel` | `Boolean` | `false` | Mount `/dev/dri` for GPU hardware acceleration. |
| `homelab::scrypted::auto_update` | `Boolean` | `false` | Enable weekly automatic container updates. |
| `homelab::scrypted::auto_update_schedule` | `String[1]` | `'Sun *-*-* 03:45:00'` | Systemd `OnCalendar` schedule for auto-updates. |
| `homelab::scrypted::allowed_cidrs` | `Array[String[1]]` | `[]` | Extra CIDRs allowed to reach Scrypted ports directly via UFW. |

## Related Documentation

[`../OPTIONAL_SERVICES.md`](../OPTIONAL_SERVICES.md) · [`backup.md`](backup.md)
