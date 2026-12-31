# Caddy Reverse Proxy & LAN Wildcard TLS

Serves clean split-DNS URLs (`https://<service>.<local_domain>`) on LAN/VPN and optional public URLs (`*.<domain>`) behind Cloudflare Tunnel. With `auto_vhosts: true`, routes for all enabled services are generated automatically; optional Let's Encrypt wildcard LAN TLS is provisioned via Certbot + Cloudflare DNS-01, and any extra CIDRs listed per local vhost automatically feed UFW rules for ports `80`/`443`.

## Quick Reference

- **Puppet class(es):** [`homelab::caddy`](../../site-modules/homelab/manifests/caddy.pp)
- **Default Hiera file(s):** [`data/services/caddy.yaml`](../../data/services/caddy.yaml)
- **Enabled by default:** `local_access: true`
- **External project page(s):** [Caddy Web Server](https://caddyserver.com/) · [Certbot DNS-Cloudflare](https://certbot-dns-cloudflare.readthedocs.io/)

## Main Configuration Options

- **`homelab::caddy::local_access` / `local_tls_enabled`:** Enable LAN reverse proxying and optional wildcard Let's Encrypt HTTPS (`*.<local_domain>`).
- **`homelab::caddy::auto_vhosts`:** Automatically register routes for every enabled Puppet-managed service (`true` by default).
- **`homelab::caddy::local_vhost_extra_allowed_cidrs`:** Extra CIDRs (e.g., VPN subnet) permitted on specific local vhosts; automatically opens UFW ports `80`/`443`.
- **`homelab::caddy::vhosts` / `extra_local_vhosts`:** Override auto-generated vhosts (e.g., `basic_auth`, `enabled: false`) or proxy extra external LAN appliances.

### Example Site Override

```yaml
homelab::caddy::local_access: true
homelab::caddy::local_tls_enabled: true
homelab::caddy::local_vhost_extra_allowed_cidrs:
  grafana: ['192.168.1.0/24']
  home: ['192.168.1.0/24']
```

## All Configuration Options

| Hiera Key | Puppet Type | Default | Description |
| :--- | :--- | :--- | :--- |
| `homelab::caddy::local_access` | `Boolean` | `false` | Serve `*.<local_domain>` virtual hosts on LAN. |
| `homelab::caddy::local_tls_enabled` | `Boolean` | `false` | Terminate Let's Encrypt wildcard TLS (`*.<local_domain>`) on LAN via Certbot Cloudflare DNS-01. |
| `homelab::caddy::auto_vhosts` | `Boolean` | `true` | Automatically generate routes for all enabled services (Grafana, VM, DNS, HA, HealthKit, Hubitat, Router, and LAN apps). |
| `homelab::caddy::http_port` | `Integer[1, 65535]` | `80` | HTTP listening port (also used behind `cloudflared` and for HTTPS 308 redirects). |
| `homelab::caddy::https_port` | `Integer[1, 65535]` | `443` | HTTPS listening port when `local_tls_enabled` is active. |
| `homelab::caddy::cloudflare_api_token` | `Optional[String[1]]` | `undef` | Scoped Cloudflare API token (`Zone:DNS:Edit`) for LAN wildcard TLS (encrypted in `secrets.eyaml`). |
| `homelab::caddy::acme_email` | `Optional[String[1]]` | `undef` | ACME registration email for Certbot (defaults to `homelab::notifications::mail_to`). |
| `homelab::caddy::dns_propagation_seconds` | `Integer[10, 120]` | `30` | Wait time in seconds for Cloudflare DNS-01 TXT propagation. |
| `homelab::caddy::allowed_cidrs` | `Array[String[1]]` | `[]` | Extra firewall-only CIDRs allowed on ports `80`/`443` (CIDRs in `local_vhost_extra_allowed_cidrs` are already added automatically). |
| `homelab::caddy::local_vhost_extra_allowed_cidrs` | `Hash[String[1], Array[String[1]]]` | `{}` | Map of `<local_host> => [CIDRs]` allowed beyond `lan_cidr` and `trusted_vpn_cidrs` on that local vhost (auto-opens UFW). |
| `homelab::caddy::trusted_proxies` | `Array[String[1]]` | `['127.0.0.1/8', '::1']` | Trusted upstream proxy CIDRs for `X-Forwarded-For` handling. |
| `homelab::caddy::vhosts` | `Hash[String[1], Hash]` | `{}` | Explicit dual LAN+remote vhost overrides/additions (`upstream`, `local_host`, `basic_auth`, `legacy_embedded_ui`, `upgrade_insecure_requests`, `enabled`). |
| `homelab::caddy::extra_local_vhosts` | `Hash[String[1], Hash]` | `{}` | Additional LAN-only reverse proxies (`<local_host> => {upstream, extra_headers, upgrade_insecure_requests, redirects, flush_interval}`). |

## Related Documentation

[`../REMOTE_ACCESS.md`](../REMOTE_ACCESS.md) · [`dns.md`](dns.md) · [`portal.md`](portal.md)
