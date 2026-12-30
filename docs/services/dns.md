# Local DNS & Ad-Blocking (AdGuard Home + Unbound)

Pairs bare-metal **AdGuard Home** (`:53` DNS, `:3080` web UI) with a local validating recursive **Unbound** resolver (`127.0.0.1:5335`) for network-wide ad/tracker blocking, true DNSSEC validation, `SSHFP` record passthrough, automatic split-DNS rewrites for all Caddy services, per-device ad-block bypass clients, Prometheus DNS query metrics, and optional weekly blocked-DNS email summaries.

## Quick Reference

- **Puppet class(es):** [`homelab::dns`](../../site-modules/homelab/manifests/dns.pp)
- **Default Hiera file(s):** [`data/services/dns.yaml`](../../data/services/dns.yaml)
- **Enabled by default:** `true`
- **External project page(s):** [AdGuard Home](https://adguard.com/en/adguard-home/overview.html) · [NLnet Labs Unbound](https://nlnetlabs.nl/projects/unbound/about/)

## Main Configuration Options

- **`homelab::dns::blocklists` / `allowlist_domains` / `custom_rules`:** Declarative filter lists, allowlist domains, and custom AdGuard filtering rules.
- **`homelab::dns::bypass_clients`:** Devices (e.g., work laptops) exempted from ad-blocking while keeping DNSSEC and split-DNS.
- **`homelab::dns::split_dns_enabled` / `rewrites`:** Auto-generates `<local_host>.<local_domain>` A records for every enabled service plus any custom rewrites.
- **`homelab::dns::report_enabled`:** Enable weekly email digest of top blocked domains and clients.

### Example Site Override

```yaml
homelab::dns::allowlist_domains:
  - 'analytics.example.org'
homelab::dns::bypass_clients:
  - name: 'Work Laptop'
    ids: ['192.0.2.99']
homelab::dns::report_enabled: true
```

## All Configuration Options

| Hiera Key | Puppet Type | Default | Description |
| :--- | :--- | :--- | :--- |
| `homelab::dns::enabled` | `Boolean` | `true` | Enable AdGuard Home + Unbound. |
| `homelab::dns::version` | `String[1]` | `'v1.0.3'` | Pinned AdGuard Home release tag. |
| `homelab::dns::dns_port` | `Integer[1, 65535]` | `53` | DNS UDP/TCP listening port. |
| `homelab::dns::web_port` | `Integer[1, 65535]` | `3080` | AdGuard Home web UI port (bound to `127.0.0.1` unless `allowed_cidrs` is set). |
| `homelab::dns::local_host` | `String[1]` | `'dns'` | Caddy subdomain under `homelab::local_domain` (default `dns`). |
| `homelab::dns::remote_enabled` | `Boolean` | `false` | Also expose the AdGuard Home UI publicly at `<local_host>.<domain>` when `homelab::remote_access` is `true` (off by default to keep DNS admin LAN/VPN-only and avoid Safe Browsing false positives on login pages). |
| `homelab::dns::unbound_port` | `Integer[1, 65535]` | `5335` | Local Unbound recursive DNSSEC resolver port on `127.0.0.1`. |
| `homelab::dns::admin_user` | `String[1]` | `'admin'` | AdGuard Home web UI admin username. |
| `homelab::dns::admin_password_hash` | `Optional[String[1]]` | `undef` | Bcrypt password hash for the web UI admin user (encrypted in `secrets.eyaml`). |
| `homelab::dns::blocklists` | `Array[Hash]` | `[]` | List of `{name, url, enabled}` filter subscriptions. |
| `homelab::dns::allowlist_domains` | `Array[String[1]]` | `[]` | Domains always permitted (`@@||domain^`). |
| `homelab::dns::custom_rules` | `Array[String[1]]` | `[]` | Extra raw AdGuard filtering rules appended alongside UI rules. |
| `homelab::dns::bypass_clients` | `Array[Hash]` | `[]` | List of `{name, ids}` clients exempted from filtering. |
| `homelab::dns::split_dns_enabled` | `Boolean` | `true` | Automatically generate split-DNS rewrites for all Caddy vhosts and local services. |
| `homelab::dns::local_ip` | `Optional[String[1]]` | `undef` | IPv4 address returned by auto-generated split-DNS rewrites (defaults to host primary IP fact). |
| `homelab::dns::rewrites` | `Array[Hash]` | `[]` | Additional custom `{domain, answer}` DNS rewrites. |
| `homelab::dns::querylog_days` | `Integer[1, 90]` | `14` | AdGuard Home query log retention in days. |
| `homelab::dns::report_enabled` | `Boolean` | `false` | Enable weekly blocked-DNS email summary timer. |
| `homelab::dns::report_schedule` | `String[1]` | `'Sun *-*-* 09:00:00'` | Systemd `OnCalendar` schedule for the DNS report. |
| `homelab::dns::report_period_days` | `Integer[1, 30]` | `7` | Lookback window in days for the DNS report. |
| `homelab::dns::report_top_n` | `Integer[5, 100]` | `25` | Number of top blocked domains/clients included in the email report. |
| `homelab::dns::stats_exporter_enabled` | `Boolean` | `true` | Export AdGuard DNS counters to `node_exporter` textfile metrics. |
| `homelab::dns::stats_exporter_interval` | `String[1]` | `'1min'` | Polling interval for the AdGuard Prometheus stats exporter. |
| `homelab::dns::stats_exporter_top_n` | `Integer[5, 50]` | `15` | Number of top domains/clients exported as metrics. |
| `homelab::dns::allowed_cidrs` | `Array[String[1]]` | `[]` | Extra CIDRs (beyond `lan_cidr`) allowed to reach DNS/UI ports via UFW. |

## Related Documentation

[`../DNS.md`](../DNS.md) · [`caddy.md`](caddy.md)
