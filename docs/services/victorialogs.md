# VictoriaLogs (Centralized Log Aggregation)

Lightweight, bare-metal centralized log store with built-in LogsQL UI (`/select/vmui/`) and auto-provisioned Grafana datasource. Ships host `journald` via `systemd-journal-upload`, Docker container logs via a stdlib Python shipper, optional LAN syslog (UDP/TCP `:1514`), and Hubitat Elevation live WebSocket logs.

![VictoriaLogs VMUI](../images/victorialogs.png)

## Quick Reference

- **Puppet class(es):** [`homelab::victorialogs`](../../site-modules/homelab/manifests/victorialogs.pp)
- **Default Hiera file(s):** [`data/services/victorialogs.yaml`](../../data/services/victorialogs.yaml)
- **Enabled by default:** `false` (opt-in)
- **External project page(s):** [VictoriaLogs Docs](https://docs.victoriametrics.com/victorialogs/) · [LogsQL Reference](https://docs.victoriametrics.com/victorialogs/logsql/)

## Main Configuration Options

- **`homelab::victorialogs::enabled` / `retention_period`:** Toggle VictoriaLogs + shippers and configure retention (`90d` default).
- **`homelab::victorialogs::enable_journald_upload` / `enable_docker_logs`:** Collect host systemd journald and Docker container stdout/stderr logs.
- **`homelab::victorialogs::enable_syslog_udp` / `enable_hubitat_logs`:** Receive router/appliance syslog on `:1514` and stream Hubitat live logs from `homelab::hubitat_hubs`.

### Example Site Override

```yaml
homelab::victorialogs::enabled: true
homelab::victorialogs::retention_period: '90d'
homelab::victorialogs::enable_syslog_udp: true
homelab::victorialogs::enable_hubitat_logs: true
```

## All Configuration Options

| Hiera Key | Puppet Type | Default | Description |
| :--- | :--- | :--- | :--- |
| `homelab::victorialogs::enabled` | `Boolean` | `false` | Enable VictoriaLogs, log shippers, Caddy route, and Grafana datasource. |
| `homelab::victorialogs::version` | `String[1]` | `'v1.57.0'` | Pinned VictoriaLogs GitHub release tag. |
| `homelab::victorialogs::bind_addr` | `String[1]` | `'127.0.0.1'` | HTTP bind address (`127.0.0.1` behind Caddy). |
| `homelab::victorialogs::port` | `Integer[1, 65535]` | `9428` | HTTP API and `/select/vmui/` port. |
| `homelab::victorialogs::local_host` | `String[1]` | `'logs'` | Caddy subdomain under `homelab::local_domain` (default `logs`). |
| `homelab::victorialogs::retention_period` | `String[1]` | `'90d'` | Log retention period (e.g., `30d`, `90d`). |
| `homelab::victorialogs::data_dir` | `String[1]` | `'/var/lib/victorialogs'` | On-disk log storage directory. |
| `homelab::victorialogs::auto_update` | `Boolean` | `true` | Enable automatic weekly `v1.x` binary updates (SHA-256 verified, retains previous binary for rollback; set `false` to enforce pinned `version`). |
| `homelab::victorialogs::auto_update_schedule` | `String[1]` | `'Sun *-*-* 03:15:00'` | Systemd `OnCalendar` schedule for auto-updates. |
| `homelab::victorialogs::enable_journald_upload` | `Boolean` | `true` | Stream host systemd journald into VictoriaLogs via `systemd-journal-upload`. |
| `homelab::victorialogs::enable_docker_logs` | `Boolean` | `true` | Run `homelab-docker-logs` to ship all Docker container logs. |
| `homelab::victorialogs::docker_poll_interval` | `Integer[5, 300]` | `15` | Polling interval in seconds for the Docker log shipper. |
| `homelab::victorialogs::docker_exclude_containers` | `Array[String[1]]` | `[]` | Container names excluded from Docker log shipping. |
| `homelab::victorialogs::enable_syslog_udp` | `Boolean` | `false` | Listen for RFC 3164/5424 syslog over UDP on `syslog_port`. |
| `homelab::victorialogs::enable_syslog_tcp` | `Boolean` | `false` | Listen for syslog over TCP on `syslog_port`. |
| `homelab::victorialogs::syslog_bind_addr` | `String[1]` | `'0.0.0.0'` | Bind address for syslog listeners. |
| `homelab::victorialogs::syslog_port` | `Integer[1, 65535]` | `1514` | UDP/TCP port for incoming syslog (default `1514`). |
| `homelab::victorialogs::enable_hubitat_logs` | `Boolean` | `false` | Run `hubitat2logs@<name>` WebSocket shippers for enabled `homelab::hubitat_hubs`. |
| `homelab::victorialogs::hubitat_instances` | `Hash[String[1], Hash]` | `{}` | Optional per-hub overrides for Hubitat log shipping (normally inherited from `homelab::hubitat_hubs`). |
| `homelab::victorialogs::allowed_cidrs` | `Array[String[1]]` | `[]` | Extra CIDRs allowed to reach HTTP/syslog ports directly via UFW. |

## Related Documentation

[`grafana.md`](grafana.md) · [`hubitat.md`](hubitat.md) · [`router.md`](router.md)
