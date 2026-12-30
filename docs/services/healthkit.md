# Apple HealthKit Ingester

Runs one or more isolated Gunicorn WSGI ingesters (`healthkit-ingester@<name>`) receiving JSON exports from the iOS *Health Auto Export* app and writing InfluxDB v2 line protocol directly into VictoriaMetrics (`db=<vm_db>`) for long-term health dashboards in Grafana.

## Quick Reference

- **Puppet class(es):** [`homelab::healthkit`](../../site-modules/homelab/manifests/healthkit.pp)
- **Default Hiera file(s):** [`data/services/healthkit.yaml`](../../data/services/healthkit.yaml)
- **Enabled by default:** `false` (opt-in)
- **External project page(s):** [Health Auto Export (iOS App)](https://www.healthyapps.dev/)

## Main Configuration Options

- **`homelab::healthkit::enabled` / `repo_url`:** Enable the ingester and point to your HealthKit ingester Git repo.
- **`homelab::healthkit::instances`:** Per-person instances (`port`, `vm_db`, `org`, optional `local_host`).

### Example Site Override

```yaml
homelab::healthkit::enabled: true
homelab::healthkit::repo_url: 'https://github.com/youruser/Healthkit-influxdb-grafana.git'
homelab::healthkit::instances:
  primary:
    port: 5353
    vm_db: 'health_primary'
    org: 'homelab'
```

## All Configuration Options

| Hiera Key | Puppet Type | Default | Description |
| :--- | :--- | :--- | :--- |
| `homelab::healthkit::enabled` | `Boolean` | `false` | Enable HealthKit ingester service(s). |
| `homelab::healthkit::repo_url` | `Optional[String[1]]` | `undef` | Git repository URL for the HealthKit WSGI ingester. |
| `homelab::healthkit::repo_branch` | `String[1]` | `'main'` | Git branch to deploy. |
| `homelab::healthkit::install_dir` | `String[1]` | `'/opt/healthkit-ingester'` | Installation directory and Python virtualenv path. |
| `homelab::healthkit::bind_addr` | `String[1]` | `'127.0.0.1'` | HTTP bind address (`127.0.0.1` recommended behind Caddy). |
| `homelab::healthkit::workers` | `Integer[1, 16]` | `2` | Gunicorn worker count per instance. |
| `homelab::healthkit::vm_host` | `String[1]` | `'127.0.0.1'` | VictoriaMetrics host receiving InfluxDB line protocol. |
| `homelab::healthkit::vm_port` | `Integer[1, 65535]` | `8428` | VictoriaMetrics HTTP port. |
| `homelab::healthkit::default_org` | `String[1]` | `'homelab'` | Default InfluxDB org label when an instance omits `org`. |
| `homelab::healthkit::instances` | `Hash[String[1], Hash]` | `{}` | Hash of ingester instances (`port`, `vm_db`, `org`, `local_host`). |

## Related Documentation

[`victoriametrics.md`](victoriametrics.md) · [`caddy.md`](caddy.md) · [`../ARCHITECTURE.md`](../ARCHITECTURE.md)
