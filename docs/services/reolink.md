# Reolink Local API Health Poller (`homelab::reolink`)

Polls **one or more** Reolink Home Hubs, NVRs, or standalone cameras via their local HTTP/HTTPS JSON API (`/cgi-bin/api.cgi`) on a periodic systemd timer (backed by [`homelab::job`](jobs.md)) using Python stdlib only. Exports Prometheus textfile metrics via `node_exporter` for hub/camera reachability, model/firmware metadata, storage health/capacity, and per-channel online status.

## Quick Reference

- **Puppet class:** [`homelab::reolink`](../../site-modules/homelab/manifests/reolink.pp)
- **Default Hiera file(s):** [`data/services/reolink.yaml`](../../data/services/reolink.yaml)
- **Enabled by default:** `false` (opt-in)
- **External project page(s):** [Reolink](https://reolink.com/)

## Configuration Highlights

- **Single Home Hub / NVR or multiple standalone cameras:** Configure any number of targets under `homelab::reolink::instances` (deep-merged from `secrets.eyaml`). Every exported metric carries a `target="<instance>"` label so multiple independent cameras never collide.
- **Shared or per-instance credentials:** Set `default_username` / `default_password` for uniform camera fleets, or override `username` / `password` per instance.
- **Built-in Grafana dashboard:** Automatically provisions **Reolink — Cameras & Storage** (`uid: reolink-health`) into `Infrastructure` when `homelab::reolink::enabled: true` (multi-target `$target` variable supporting hubs, NVRs, and standalone cameras).
- **Built-in alerts (feature-gated):** Automatically enables `HomelabReolinkPollerFailed`, `HomelabReolinkStorageError` (critical), `HomelabReolinkStorageFull`, and `HomelabReolinkChannelOffline` in `data/services/alerts.yaml`.

### Example — Single Home Hub

```yaml
homelab::reolink::enabled: true
homelab::reolink::instances:
  home_hub:
    host: '192.0.2.140'
    port: 80
    username: 'admin'
    # password set encrypted in secrets.eyaml
```

### Example — Multiple Independent Cameras

```yaml
homelab::reolink::enabled: true
homelab::reolink::default_username: 'admin'
# default_password set encrypted in secrets.eyaml
homelab::reolink::instances:
  front_door:
    host: '192.0.2.171'
  driveway:
    host: '192.0.2.172'
    use_https: true
    verify_tls: false
```

## All Configuration Options

| Hiera Key | Puppet Type | Default | Description |
| :--- | :--- | :--- | :--- |
| `homelab::reolink::enabled` | `Boolean` | `false` | Master toggle for the Reolink API health poller and alerts. |
| `homelab::reolink::default_username` | `String[1]` | `'admin'` | Default Reolink API username when omitted on an instance. |
| `homelab::reolink::default_password` | `Optional[String[1]]` | `undef` | Default Reolink API password (encrypted in `secrets.eyaml`). |
| `homelab::reolink::interval` | `String[1]` | `'2min'` | Polling interval (`OnUnitActiveSec`). |
| `homelab::reolink::timeout_sec` | `Integer[5, 60]` | `15` | Per-request HTTP timeout in seconds. |
| `homelab::reolink::storage_warn_pct` | `Integer[1, 99]` | `90` | Used-storage percentage threshold for `HomelabReolinkStorageFull`. |
| `homelab::reolink::instances` | `Hash[String[1], Hash]` | `{}` | Deep-merged map of targets (`host`, `port`, `use_https`, `verify_tls`, `username`, `password`, `timeout_sec`, `enabled`). |

## Exported Metrics

- `homelab_reolink_scrape_ok{target}`
- `homelab_reolink_last_scrape_timestamp{target}`
- `homelab_reolink_hub_info{target,model,firmware,hardware}`
- `homelab_reolink_hdd_status{target,hdd,name}`
- `homelab_reolink_hdd_capacity_bytes{target,hdd,name}`
- `homelab_reolink_hdd_free_bytes{target,hdd,name}`
- `homelab_reolink_hdd_used_ratio{target,hdd,name}`
- `homelab_reolink_channel_online{target,channel,name}`

## Related Documentation

[`scrypted.md`](scrypted.md) · [`jobs.md`](jobs.md) · [`../RUNBOOK.md`](../RUNBOOK.md)
