# Docker Engine

Installs Docker CE and the Compose v2 plugin from Docker's official Ubuntu APT repository, enables `live-restore` so running containers survive Docker daemon upgrades without downtime, and enforces bounded `json-file` log rotation to protect SSD/NVMe storage.

## Quick Reference

- **Puppet class(es):** [`homelab::docker`](../../site-modules/homelab/manifests/docker.pp)
- **Default Hiera file(s):** [`data/services/docker.yaml`](../../data/services/docker.yaml)
- **Enabled by default:** Always enabled
- **External project page(s):** [Docker Engine](https://docs.docker.com/engine/) · [Docker Compose](https://docs.docker.com/compose/)

## Main Configuration Options

- **`homelab::docker::live_restore`:** Keep containers running across `dockerd` upgrades/restarts.
- **`homelab::docker::log_max_size` / `log_max_file`:** Per-container JSON log rotation cap (`10m` x `3` by default).

### Example Site Override

```yaml
homelab::docker::live_restore: true
homelab::docker::log_max_size: '10m'
homelab::docker::log_max_file: '3'
```

## All Configuration Options

| Hiera Key | Puppet Type | Default | Description |
| :--- | :--- | :--- | :--- |
| `homelab::docker::live_restore` | `Boolean` | `true` | Enable Docker `live-restore` so containers stay up during daemon restarts. |
| `homelab::docker::log_max_size` | `String[1]` | `'10m'` | Maximum size per rotated container log file. |
| `homelab::docker::log_max_file` | `String[1]` | `'3'` | Maximum number of rotated container log files kept. |

## Related Documentation

[`../SECURITY.md`](../SECURITY.md)
