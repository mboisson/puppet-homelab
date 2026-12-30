# Core Homelab Profile, Base OS & Smoke Test

The top-level `homelab` profile orchestrates the entire host: timezone, locale, admin users and SSH keys, swapfile, core utilities, the unified `/usr/local/bin/homelab` day-2 CLI, dynamic SSH MOTD banner (`homelab::base`), shared Hubitat inventory, and the end-to-end post-deploy smoke test (`homelab::smoke_test`).

## Quick Reference

- **Puppet class(es):** [`homelab`](../../site-modules/homelab/manifests/init.pp), [`homelab::base`](../../site-modules/homelab/manifests/base.pp), [`homelab::smoke_test`](../../site-modules/homelab/manifests/smoke_test.pp)
- **Default Hiera file(s):** [`data/homelab.yaml`](../../data/homelab.yaml)
- **Enabled by default:** Always enabled
- **External project page(s):** [OpenVox (Puppet 8)](https://voxpupuli.org/openvox/) · [Ubuntu Server LTS](https://ubuntu.com/server)

## Main Configuration Options

- **`homelab::domain` / `homelab::local_domain`:** Public domain (for remote URLs and optional LAN wildcard TLS) and LAN split-DNS zone (default `home.arpa`, or `lan.<domain>`).
- **`homelab::admin_users`:** Linux admin accounts, sudo policy, and SSH public keys provisioned before SSH password auth is disabled.
- **`homelab::remote_access`:** Single travel switch (`false` by default) toggling Cloudflare Tunnel and public `*.<domain>` Caddy routes.
- **`homelab::timezone` / `homelab::swap_size_mb`:** Host IANA timezone and swapfile sizing.
- **`homelab::enable_bluetooth`:** Master toggle for BlueZ, USB dongle power rules, and firmware patches.

### Example Site Override

```yaml
homelab::domain: 'example.com'
homelab::local_domain: "lan.%{lookup('homelab::domain')}"
homelab::timezone: 'America/Toronto'
homelab::remote_access: false
homelab::admin_users:
  admin:
    groups: ['sudo', 'docker']
    sudo_nopasswd: true
    ssh_authorized_keys:
      - 'ssh-ed25519 AAAA... admin@workstation'
```

## All Configuration Options

| Hiera Key | Puppet Type | Default | Description |
| :--- | :--- | :--- | :--- |
| `homelab::domain` | `String[1]` | `'example.com'` | Public root domain used for remote URLs and optional LAN wildcard TLS. |
| `homelab::local_domain` | `String[1]` | `'home.arpa'` | Local DNS zone served by AdGuard Home and Caddy (e.g., `home.arpa` or `lan.example.com`). |
| `homelab::timezone` | `String[1]` | `'UTC'` | System IANA timezone (e.g., `UTC`, `America/Toronto`, `Europe/Paris`). |
| `homelab::base_dir` | `String[1]` | `'/opt/homelab'` | Base directory for Docker Compose stacks and runtime assets. |
| `homelab::enable_bluetooth` | `Boolean` | `false` | Enable `homelab::bluetooth` (BlueZ, USB power rules, firmware patches). |
| `homelab::swap_size_mb` | `Integer[0]` | `4096` | Size of `/swapfile` in MiB (`0` disables swapfile creation). |
| `homelab::remote_access` | `Boolean` | `false` | Expose eligible services publicly via Cloudflare Tunnel (`false` = LAN-only). |
| `homelab::admin_users` | `Hash[String[1], Hash]` | `{}` | Hash of Linux admin users (`shell`, `groups`, `sudo_nopasswd`, `ssh_authorized_keys`). |
| `homelab::hubitat_hubs` | `Hash[String[1], Hash]` | `{}` | Shared Hubitat Elevation hub inventory reused across backups, Git export, live logs, and Caddy. |
| `homelab::base::enable_ssh_motd` | `Boolean` | `true` | Install the dynamic SSH login health banner at `/etc/update-motd.d/99-homelab`. |
| `homelab::smoke_test::extra_allowed_tcp_ports` | `Array[Integer[1, 65535]]` | `[]` | Extra non-ephemeral TCP ports exempted from the unexpected-listener audit in `homelab test`. |

## Related Documentation

[`../INSTALL.md`](../INSTALL.md) · [`../RUNBOOK.md`](../RUNBOOK.md) · [`../ARCHITECTURE.md`](../ARCHITECTURE.md)
