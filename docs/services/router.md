# Router Telemetry, Backups & Security Audit (ASUSWRT-Merlin)

Integrates an ASUSWRT / ASUSWRT-Merlin router over key-only LAN SSH locked down to a forced probe command (`scripts/router-homelab-probe.sh`). Exports 1-minute CPU/Wi-Fi temperature, RAM, uptime, WAN/LAN/VPN throughput, client count, and AiMesh node metrics; caches DHCP hostnames for `lan_watch`; folds nightly `nvram`/`/jffs` backups into Restic; audits UPnP, WAN exposure, and firmware updates; and auto-registers a Caddy reverse proxy with `legacy_embedded_ui: true`.

## Quick Reference

- **Puppet class(es):** [`homelab::router`](../../site-modules/homelab/manifests/router.pp)
- **Default Hiera file(s):** [`data/services/router.yaml`](../../data/services/router.yaml)
- **Enabled by default:** `false` (opt-in)
- **External project page(s):** [ASUSWRT-Merlin](https://www.asuswrt-merlin.net/)

## Main Configuration Options

- **`homelab::router::enabled` / `host` / `ssh_user` / `ssh_host_key`:** Enable router integration and pin its LAN IP and SSH host key (private key in `secrets.eyaml`).
- **`homelab::router::local_host`:** Caddy LAN subdomain for the router UI (default `router`, e.g., `routeur`).
- **`homelab::router::tracked_ifaces` / `expected_aimesh_nodes`:** Network interfaces to graph and expected online AiMesh node count (`0` disables node-down alerts).
- **`homelab::router::enable_backup` / `enable_audit` / `allowed_vserver_ports`:** Toggle nightly config backup and daily UPnP/NAT/firmware security audits.

### Example Site Override

```yaml
homelab::router::enabled: true
homelab::router::host: '192.0.2.1'
homelab::router::local_host: 'router'
homelab::router::ssh_user: 'admin'
homelab::router::expected_aimesh_nodes: 1
```

## All Configuration Options

| Hiera Key | Puppet Type | Default | Description |
| :--- | :--- | :--- | :--- |
| `homelab::router::enabled` | `Boolean` | `false` | Enable router telemetry, backups, audits, and auto-generated Caddy proxy. |
| `homelab::router::host` | `String[1]` | `'192.168.1.1'` | Router LAN IP address or hostname. |
| `homelab::router::local_host` | `String[1]` | `'router'` | Caddy subdomain under `homelab::local_domain` (default `router`). |
| `homelab::router::ssh_port` | `Integer[1, 65535]` | `22` | Router SSH port. |
| `homelab::router::ssh_user` | `String[1]` | `'admin'` | Router SSH username. |
| `homelab::router::ssh_key_path` | `String[1]` | `'/etc/homelab/router_ssh_key'` | Path on host for the dedicated Ed25519 private key. |
| `homelab::router::ssh_key_content` | `Optional[String[1]]` | `undef` | Dedicated Ed25519 private key content (encrypted in `secrets.eyaml`). |
| `homelab::router::ssh_host_key` | `Optional[String[1]]` | `undef` | Pinned SSH host public key (`<ip> ssh-... AAAA...`). |
| `homelab::router::use_forced_command` | `Boolean` | `true` | Use forced-command tokens compatible with `scripts/router-homelab-probe.sh`. |
| `homelab::router::enable_stats` | `Boolean` | `true` | Enable 1-minute Prometheus telemetry timer (`homelab-router-stats.timer`). |
| `homelab::router::stats_interval` | `String[1]` | `'1min'` | Telemetry collection interval. |
| `homelab::router::enable_backup` | `Boolean` | `true` | Include nightly `nvram.cfg` + `/jffs` backup in `homelab-backup`. |
| `homelab::router::enable_audit` | `Boolean` | `true` | Run daily UPnP, WAN HTTP/SSH, NAT port-forward, and firmware update audit. |
| `homelab::router::enable_lan_watch_leases` | `Boolean` | `true` | Share cached router DHCP leases with `homelab-lan-watch`. |
| `homelab::router::allowed_vserver_ports` | `Array[String[1]]` | `[]` | Expected NAT port-forward ports exempted from security audit alerts. |
| `homelab::router::tracked_ifaces` | `Array[String[1]]` | `['br0', 'tun21', 'wgs1']` | Router network interfaces tracked for byte/drop throughput metrics. |
| `homelab::router::alert_temp_celsius` | `Integer[50, 105]` | `85` | Router CPU temperature threshold (C) for `HomelabRouterTempHigh`. |
| `homelab::router::expected_aimesh_nodes` | `Integer[0]` | `0` | Expected online AiMesh satellite count (`0` disables `HomelabRouterAiMeshNodeDown`). |

## Related Documentation

[`lan_watch.md`](lan_watch.md) · [`backup.md`](backup.md) · [`caddy.md`](caddy.md) · [`../ARCHITECTURE.md`](../ARCHITECTURE.md)
