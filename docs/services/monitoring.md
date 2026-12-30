# Host & Network Monitoring Exporters

Installs localhost-only `prometheus-node-exporter` (`:9100`) and `prometheus-blackbox-exporter` (`:9115`) plus zero-idle-RAM systemd timers exporting Docker container stats, NVMe/SATA SMART wear & error metrics, periodic Cloudflare ISP speedtests, and an external dead-man's-switch liveness heartbeat.

## Quick Reference

- **Puppet class(es):** [`homelab::monitoring`](../../site-modules/homelab/manifests/monitoring.pp)
- **Default Hiera file(s):** [`data/services/monitoring.yaml`](../../data/services/monitoring.yaml)
- **Enabled by default:** `true`
- **External project page(s):** [Prometheus Node Exporter](https://github.com/prometheus/node_exporter) · [Prometheus Blackbox Exporter](https://github.com/prometheus/blackbox_exporter) · [Healthchecks.io](https://healthchecks.io/)

## Main Configuration Options

- **`homelab::monitoring::icmp_targets` / `icmp_warning_targets` / `http_targets`:** Critical and warning ICMP ping probes plus HTTP health endpoints scraped by Blackbox Exporter.
- **`homelab::monitoring::enable_docker_stats` / `enable_smart_stats`:** Export Docker container RAM/CPU/OOM/restart and NVMe/SATA SMART metrics.
- **`homelab::monitoring::enable_speedtest`:** Periodic Cloudflare download/upload/latency/jitter test timer.
- **`homelab::monitoring::heartbeat_url`:** External dead-man's-switch URL (e.g., Healthchecks.io) pinged every 5 minutes.

### Example Site Override

```yaml
homelab::monitoring::icmp_targets: ['192.0.2.1', '1.1.1.1']
homelab::monitoring::icmp_warning_targets: ['192.0.2.56']
homelab::monitoring::http_targets:
  - 'http://127.0.0.1:8123'
  - 'http://127.0.0.1:3000/api/health'
homelab::monitoring::enable_speedtest: true
```

## All Configuration Options

| Hiera Key | Puppet Type | Default | Description |
| :--- | :--- | :--- | :--- |
| `homelab::monitoring::enabled` | `Boolean` | `true` | Master toggle for host and network exporters. |
| `homelab::monitoring::enable_node_exporter` | `Boolean` | `true` | Enable `prometheus-node-exporter` (with systemd and textfile collectors). |
| `homelab::monitoring::node_exporter_port` | `Integer[1, 65535]` | `9100` | Node Exporter listening port on `127.0.0.1`. |
| `homelab::monitoring::enable_blackbox_exporter` | `Boolean` | `true` | Enable `prometheus-blackbox-exporter` for ICMP, HTTP, and DNS probes. |
| `homelab::monitoring::blackbox_exporter_port` | `Integer[1, 65535]` | `9115` | Blackbox Exporter listening port on `127.0.0.1`. |
| `homelab::monitoring::blackbox_exporter_log_level` | `Enum['debug', 'info', 'warn', 'error']` | `'warn'` | Blackbox Exporter log level. |
| `homelab::monitoring::dns_recursive_query` | `String[1]` | `'one.one.one.one'` | Domain queried by the `blackbox_dns_recursive` probe. |
| `homelab::monitoring::icmp_targets` | `Array[String[1]]` | `[]` | Critical ICMP probe targets (fires `critical` alert on failure). |
| `homelab::monitoring::icmp_warning_targets` | `Array[String[1]]` | `[]` | Non-critical LAN ICMP targets (fires `warning` alert on failure). |
| `homelab::monitoring::http_targets` | `Array[String[1]]` | `[]` | HTTP health endpoints probed by Blackbox Exporter. |
| `homelab::monitoring::heartbeat_url` | `Optional[String[1]]` | `undef` | External dead-man's-switch URL (encrypted in `secrets.eyaml`). |
| `homelab::monitoring::heartbeat_interval` | `String[1]` | `'5min'` | Systemd timer interval for external heartbeat pings. |
| `homelab::monitoring::enable_speedtest` | `Boolean` | `false` | Enable periodic Cloudflare ISP speed & latency test timer. |
| `homelab::monitoring::speedtest_schedule` | `String[1]` | `'*-*-* 00/6:15:00'` | Systemd `OnCalendar` schedule for ISP speedtests. |
| `homelab::monitoring::speedtest_download_mb` | `Integer[5, 200]` | `25` | Download payload size in MB per speedtest run. |
| `homelab::monitoring::speedtest_upload_mb` | `Integer[2, 100]` | `10` | Upload payload size in MB per speedtest run. |
| `homelab::monitoring::speedtest_latency_probes` | `Integer[3, 30]` | `10` | Number of RTT latency probes per speedtest run. |
| `homelab::monitoring::enable_docker_stats` | `Boolean` | `true` | Enable `homelab-docker-stats.timer` exporting container CPU/RAM/OOM/restarts. |
| `homelab::monitoring::docker_stats_interval` | `String[1]` | `'1min'` | Timer interval for Docker stats collection. |
| `homelab::monitoring::enable_smart_stats` | `Boolean` | `true` | Enable `homelab-smart-stats.timer` exporting NVMe/SATA SMART metrics. |
| `homelab::monitoring::smart_stats_interval` | `String[1]` | `'15min'` | Timer interval for SMART stats collection. |

## Related Documentation

[`victoriametrics.md`](victoriametrics.md) · [`grafana.md`](grafana.md) · [`../ARCHITECTURE.md`](../ARCHITECTURE.md)
