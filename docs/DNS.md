# Local DNS Ad-Blocker & DNSSEC/SSHFP Resolver (`homelab::dns`)

Managed by [`homelab::dns`](../site-modules/homelab/manifests/dns.pp). Pairs **AdGuard Home** (port `53` DNS + port `3080` web UI) with a local **Unbound** recursive resolver (`127.0.0.1:5335`) for network-wide ad/tracker blocking while preserving full cryptographic **DNSSEC** validation and **`SSHFP`** records for work.

---

## 1. Architecture & Why DNSSEC / `SSHFP` Stay Intact

```text
LAN device ──▶ AdGuard Home (:53) ──▶ Unbound (127.0.0.1:5335) ──▶ Root / Authoritative DNS
                 • Ad/tracker filter      • Full DNSSEC validation (sets AD bit)
                 • Per-device bypass      • Preserves SSHFP (RR type 44) intact
                 • Declarative allowlist  • QNAME minimisation + EDNS 1232
```

* **Host OS never deadlocks:** `/etc/systemd/resolved.conf.d/99-homelab-adguard.conf` frees port `53` (`DNSStubListener=no`) while keeping the mini PC itself pointed at `1.1.1.1` / `9.9.9.9` so Puppet, backups, and alerts never break if AdGuard Home restarts.
* **Least-privilege daemon:** AdGuard Home runs as its own unprivileged `adguard` system user with `ProtectSystem=strict` and **only** `CAP_NET_BIND_SERVICE` (just to bind `:53`).
* **Non-destructive reconciliation:** `/usr/local/sbin/adguardhome-reconcile` updates Puppet-managed settings in `/etc/adguardhome/AdGuardHome.yaml` without clobbering blocklist `last_updated` timestamps or ad-hoc rules/clients added in the web UI.

---

## 2. Managing Device Bypasses & Allowlists (`data/homelab.yaml` / `data/services/*.yaml`)

### Skip Ad-Blocking for Specific Devices (`bypass_clients`)
Exempt a work laptop or any device by IP or MAC address—it still gets local Unbound DNSSEC + `SSHFP` validation with all ad/tracker filters disabled:

```yaml
homelab::dns::bypass_clients:
  - name: 'Work MacBook'
    ids:
      - '192.168.1.50'
```

*(Give the device a DHCP reservation on your router so its LAN IP stays fixed, or list its MAC address if on the same L2 subnet.)*

### Allowlist Domains (`allowlist_domains` & `custom_rules`)
Add false-positive domains in [`data/homelab.yaml` / `data/services/*.yaml`](../data/homelab.yaml) (rendered into AdGuard Home as `@@||<domain>^$important` inside Puppet-managed markers, preserving any ad-hoc rules added via the UI):

```yaml
homelab::dns::allowlist_domains:
  - 'example-shop.com'
  - 'metrics.work-tool.example'
```

### Automatic Local Split-DNS (`*.home.arpa`)

Enabled by default (`homelab::dns::split_dns_enabled: true`, `homelab::caddy::local_access: true`, `homelab::local_domain: 'home.arpa'`). Puppet automatically creates matching **AdGuard Home DNS rewrites** (pointing to the mini PC's LAN IP via `$facts['networking']['ip']`, or `homelab::dns::local_ip` if overridden) and **Caddy HTTP virtual hosts** for every web service defined in `homelab::caddy::vhosts`—no port numbers needed on LAN and no HTTPS/HSTS conflict with `*.example.com`:

| Local LAN URL | Target Service |
| :--- | :--- |
| `http://ha.home.arpa` | Home Assistant (Primary, `:8123`) |
| `http://ha-secondary.home.arpa` | Home Assistant (Secondary, `:9000`) |
| `http://grafana.home.arpa` | Grafana OSS (`:3000`) |
| `http://vm.home.arpa` | VictoriaMetrics (`:8428`) |
| `http://dns.home.arpa` | AdGuard Home UI (`:3080`) |
| `http://health.home.arpa/collect` | HealthKit Ingester (`:5353`) |
| `http://hubitat.home.arpa` | Hubitat (`192.168.1.33`) |
| `http://routeur.home.arpa` | Router (`192.168.1.1`) |

*(Caddy serves `*.home.arpa` on LAN port `80` even while `homelab::remote_access: false` keeps `cloudflared` and `*.example.com` completely off. Add extra custom rewrites anytime under `homelab::dns::rewrites` in [`data/homelab.yaml` / `data/services/*.yaml`](../data/homelab.yaml).)*

---

## 3. Periodic Blocked-DNS Statistics Email Report

`homelab-dns-report.timer` runs weekly on **Sunday at `09:00`** (configurable via `homelab::dns::report_schedule` and `report_period_days`) and emails a digest via your existing Gmail SMTP setup:

* Overall total queries, blocked queries, block rate %, unique blocked hosts, and average response time
* **Top 25 Blocked Domains** along with the filter rule that triggered each block (easy to spot false positives for `allowlist_domains`)
* **Top Blocked by Client IP** (highlights which device is hitting blocked domains most)
* **Bypassed Clients Summary** (confirms exempted devices show 0 blocked)

```bash
# Preview the report without emailing
sudo /usr/local/sbin/homelab-dns-report --dry-run

# Preview just the last 24 hours
sudo /usr/local/sbin/homelab-dns-report --dry-run --days 1

# Send the report email immediately
sudo /usr/local/sbin/homelab-dns-report
```

---

## 4. Testing Before Switching Your Router's DNS

Nothing on your LAN uses AdGuard Home until you point a device or your router's DHCP DNS to `<mini-pc-ip>`. Verify everything from your Mac first:

```bash
# 1. Confirm DNSSEC validation (look for `ad` in flags and NOERROR):
dig @<mini-pc-ip> +dnssec cloudflare.com

# 2. Confirm DNSSEC rejects bogus signatures (must return SERVFAIL):
dig @<mini-pc-ip> +dnssec dnssec-failed.org

# 3. Confirm SSHFP records & AD flag pass through intact for work:
dig @<mini-pc-ip> +dnssec SSHFP <your-work-ssh-host>

# 4. Confirm an ad domain is blocked (returns 0.0.0.0):
dig @<mini-pc-ip> doubleclick.net

# 5. Confirm local split-DNS resolves to the mini PC and Caddy routes it:
dig @<mini-pc-ip> +short ha.home.arpa
curl -I -H 'Host: grafana.home.arpa' http://<mini-pc-ip>/
```

Once verified, set `<mini-pc-ip>` as your **Primary DNS** in your router's LAN DHCP settings (`http://192.168.1.1`). You can open the AdGuard Home web UI anytime on LAN/VPN at `http://dns.home.arpa` or `http://<mini-pc-ip>:3080` (public exposure at `https://dns.example.com` is disabled by default; opt in with `homelab::dns::remote_enabled: true` when [remote access](REMOTE_ACCESS.md) is enabled).

*(Optional: set a login password for the AdGuard Home web UI by encrypting a bcrypt hash as `homelab::dns::admin_password_hash` in [`data/secrets.eyaml`](../examples/site-config/data/secrets.eyaml.example); see [`SECRETS.md`](SECRETS.md).)*
