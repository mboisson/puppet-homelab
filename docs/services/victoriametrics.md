# VictoriaMetrics (Time-Series Database)

Single-node, low-RAM bare-metal time-series database replacing both Prometheus and InfluxDB. Scrapes all host, blackbox, Hubitat, and custom Prometheus targets via `/etc/victoriametrics/scrape.yml`, ingests InfluxDB line protocol natively (for HealthKit), and provides a built-in PromQL/MetricsQL explorer at `/vmui`.

![VictoriaMetrics VMUI](../images/victoriametrics.png)

## Quick Reference

- **Puppet class(es):** [`homelab::victoriametrics`](../../site-modules/homelab/manifests/victoriametrics.pp)
- **Default Hiera file(s):** [`data/services/victoriametrics.yaml`](../../data/services/victoriametrics.yaml)
- **Enabled by default:** Always enabled
- **External project page(s):** [VictoriaMetrics](https://victoriametrics.com/) · [VictoriaMetrics Docs](https://docs.victoriametrics.com/)

## Main Configuration Options

- **`homelab::victoriametrics::retention_period`:** Metric retention period (e.g., `1y`, `10y`, `100y`).
- **`homelab::victoriametrics::version` / `auto_update`:** SHA-256-verified official `v1.x` binary with automatic weekly updates enabled by default (keeps the previous binary for rollback; set `auto_update: false` to stay pinned to `version`).
- **`homelab::victoriametrics::extra_scrape_configs`:** Append custom Prometheus scrape jobs without modifying Puppet templates.

### Example Site Override

```yaml
homelab::victoriametrics::retention_period: '10y'
homelab::victoriametrics::extra_scrape_configs:
  - job_name: 'ups_exporter'
    scrape_interval: '60s'
    targets: ['192.0.2.25:9199']
```

## All Configuration Options

| Hiera Key | Puppet Type | Default | Description |
| :--- | :--- | :--- | :--- |
| `homelab::victoriametrics::version` | `String[1]` | `'v1.159.0'` | Pinned VictoriaMetrics GitHub release tag. |
| `homelab::victoriametrics::bind_addr` | `String[1]` | `'127.0.0.1'` | HTTP bind address (`127.0.0.1` recommended behind Caddy). |
| `homelab::victoriametrics::port` | `Integer[1, 65535]` | `8428` | HTTP API and `/vmui` port. |
| `homelab::victoriametrics::local_host` | `String[1]` | `'vm'` | Caddy subdomain under `homelab::local_domain` (default `vm`). |
| `homelab::victoriametrics::retention_period` | `String[1]` | `'1y'` | Time-series data retention period (e.g., `1y`, `100y`). |
| `homelab::victoriametrics::data_dir` | `String[1]` | `'/var/lib/victoriametrics'` | Storage directory for VictoriaMetrics data. |
| `homelab::victoriametrics::scrape_interval` | `String[1]` | `'30s'` | Global default Prometheus scrape interval. |
| `homelab::victoriametrics::influx_skip_single_field` | `Boolean` | `false` | Pass `-influxSkipSingleField` for InfluxDB line-protocol compatibility. |
| `homelab::victoriametrics::auto_update` | `Boolean` | `true` | Enable automatic weekly updates to the latest `v1.x` release (SHA-256 verified, retains previous binary for rollback; set `false` to enforce pinned `version`). |
| `homelab::victoriametrics::auto_update_schedule` | `String[1]` | `'Sun *-*-* 03:00:00'` | Systemd `OnCalendar` schedule for auto-updates. |
| `homelab::victoriametrics::extra_scrape_configs` | `Array[Hash]` | `[]` | Additional custom scrape job hashes (`job_name`, `scrape_interval`, `metrics_path`, `targets`). |
| `homelab::victoriametrics::allowed_cidrs` | `Array[String[1]]` | `[]` | Extra CIDRs allowed to reach `port` directly via UFW. |

## Related Documentation

[`grafana.md`](grafana.md) · [`monitoring.md`](monitoring.md) · [`../ARCHITECTURE.md`](../ARCHITECTURE.md)
