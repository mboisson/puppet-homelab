# Homelab Startpage Portal

A zero-idle-RAM static startpage served directly by Caddy (`https://home.<local_domain>`, plus optional travel mode at `https://home.<domain>`) displaying grouped service cards, live status dots, host/NVMe/ISP/VPN telemetry via a read-only `/api/vm/query` proxy, an active Alertmanager banner via `/api/alerts`, `/` keyboard search, and dark/light themes.

![Homelab Startpage Portal](../images/portal.png)

## Quick Reference

- **Puppet class(es):** [`homelab::portal`](../../site-modules/homelab/manifests/portal.pp)
- **Default Hiera file(s):** [`data/services/portal.yaml`](../../data/services/portal.yaml)
- **Enabled by default:** `true`
- **External project page(s):** [Caddy File Server](https://caddyserver.com/docs/caddyfile/directives/file_server)

## Main Configuration Options

- **`homelab::portal::page_title` / `sections`:** Portal title and declarative service card groups (feature-gated automatically on enabled services).
- **`homelab::portal::wan_probe_target` / `vpn_probe_target`:** Configurable ICMP probe targets displayed in the header network telemetry tile.
- **`homelab::portal::remote_enabled` / `inherit_basic_auth_from`:** Expose portal in travel mode while reusing `vm`'s `basic_auth` credentials.

### Example Site Override

```yaml
homelab::portal::page_title: 'My Homelab'
homelab::portal::wan_probe_target: '1.1.1.1'
homelab::portal::wan_probe_label: 'WAN'
```

## All Configuration Options

| Hiera Key | Puppet Type | Default | Description |
| :--- | :--- | :--- | :--- |
| `homelab::portal::enabled` | `Boolean` | `true` | Enable the static startpage portal. |
| `homelab::portal::local_host` | `String[1]` | `'home'` | LAN subdomain under `homelab::local_domain` (default `home`). |
| `homelab::portal::remote_enabled` | `Boolean` | `true` | Also serve the portal in travel mode when `homelab::remote_access` is `true`. |
| `homelab::portal::public_host` | `Optional[String[1]]` | `undef` | Public hostname in travel mode (defaults to `<local_host>.<domain>`). |
| `homelab::portal::basic_auth` | `Hash[String[1], String[1]]` | `{}` | Explicit Caddy `basic_auth` credentials for remote portal access. |
| `homelab::portal::inherit_basic_auth_from` | `Optional[String[1]]` | `undef` | Caddy vhost key whose `basic_auth` is reused when `basic_auth` is empty (e.g., `vm.<domain>`). |
| `homelab::portal::page_title` | `String[1]` | `'Homelab'` | Browser title and header label shown on the startpage. |
| `homelab::portal::web_root` | `String[1]` | `'/var/www/homelab-portal'` | Filesystem directory where static portal assets and `config.json` are deployed. |
| `homelab::portal::refresh_sec` | `Integer[10, 300]` | `30` | Frontend polling interval in seconds for live telemetry and probe status. |
| `homelab::portal::wan_probe_target` | `String[1]` | `'1.1.1.1'` | Blackbox ICMP target shown in the header WAN latency readout. |
| `homelab::portal::wan_probe_label` | `String[1]` | `'1.1.1.1 WAN'` | Display label for the WAN latency readout. |
| `homelab::portal::vpn_probe_target` | `Optional[String[1]]` | `undef` | Optional secondary ICMP target (e.g., VPN bridge IP) shown alongside WAN. |
| `homelab::portal::vpn_probe_label` | `String[1]` | `'VPN Bridge'` | Display label for the optional VPN probe readout. |
| `homelab::portal::sections` | `Array[Hash]` | `[]` | Ordered list of `{title, items}` card sections rendered into `config.json`. |

## Related Documentation

[`caddy.md`](caddy.md) · [`../ARCHITECTURE.md`](../ARCHITECTURE.md)
