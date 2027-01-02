# OS Hardening, Firewall & Automatic Security Updates

Hardens Ubuntu Server LTS by purging `snapd` and unneeded packages, blacklisting unused kernel modules, applying sysctl/NVMe wear tuning, enforcing key-only SSH (with an anti-lockout guardrail when no keys are configured and instant PAM login alerts), configuring UFW + `DOCKER-USER` iptables rules, Fail2ban, hardware watchdog, journald caps, and `unattended-upgrades`.

## Quick Reference

- **Puppet class(es):** [`homelab::hardening`](../../site-modules/homelab/manifests/hardening.pp)
- **Default Hiera file(s):** [`data/services/hardening.yaml`](../../data/services/hardening.yaml)
- **Enabled by default:** `true`
- **External project page(s):** [UFW (Uncomplicated Firewall)](https://launchpad.net/ufw) · [Fail2ban](https://github.com/fail2ban/fail2ban) · [OpenSSH](https://www.openssh.com/)

## Main Configuration Options

- **`homelab::hardening::lan_cidr`:** Primary LAN CIDR automatically allowed through UFW, `DOCKER-USER`, and Caddy local vhosts.
- **`homelab::hardening::trusted_vpn_cidrs`:** Additional fully trusted VPN client CIDRs (e.g., personal IPSec or WireGuard pools) granted the same LAN-equivalent access through UFW (rate-limited SSH + full LAN allow), `DOCKER-USER`, and Caddy local vhosts.
- **`homelab::hardening::ssh_password_auth` / `ssh_port`:** Enforces key-only SSH once `homelab::admin_users` defines at least one SSH key.
- **`homelab::hardening::enable_ssh_login_alerts` / `ssh_login_alert_ignore_ips`:** Sends Alertmanager/SMTP alerts on SSH logins except from trusted workstation IPs.
- **`homelab::hardening::enable_unattended_upgrades`:** Automatically installs Ubuntu and third-party APT security patches without surprise reboots, and overrides `apt-daily.timer` via `/etc/systemd/system/apt-daily.timer.d/homelab.conf` (`05:00` + `30min` jitter) so package lists refresh before `apt-daily-upgrade.timer` (`06:00–07:00`) and `homelab-update-check.timer` (`08:00–08:10`).

### Example Site Override

```yaml
homelab::hardening::lan_cidr: '192.0.2.0/24'
homelab::hardening::trusted_vpn_cidrs:
  - '198.51.100.0/24'
homelab::hardening::ssh_login_alert_ignore_ips:
  - '192.0.2.50'
```

## All Configuration Options

| Hiera Key | Puppet Type | Default | Description |
| :--- | :--- | :--- | :--- |
| `homelab::hardening::enabled` | `Boolean` | `true` | Master toggle for host hardening. |
| `homelab::hardening::remove_snapd` | `Boolean` | `true` | Purge `snapd` and mask snap mounts. |
| `homelab::hardening::purge_packages` | `Array[String[1]]` | `[]` | List of unneeded Ubuntu packages to purge. |
| `homelab::hardening::disabled_kernel_modules` | `Array[String[1]]` | `[]` | Unused kernel modules to blacklist via `/etc/modprobe.d/`. |
| `homelab::hardening::blacklist_usb_storage` | `Boolean` | `false` | Blacklist `usb-storage` kernel module (keep `false` if using USB backup drives). |
| `homelab::hardening::manage_ssh` | `Boolean` | `true` | Manage `/etc/ssh/sshd_config.d/00-homelab-hardening.conf`. |
| `homelab::hardening::ssh_password_auth` | `Boolean` | `false` | Allow SSH password authentication (automatically forced `true` with a warning if no SSH keys are configured). |
| `homelab::hardening::ssh_port` | `Integer[1, 65535]` | `22` | SSH daemon TCP port. |
| `homelab::hardening::manage_firewall` | `Boolean` | `true` | Manage UFW and `DOCKER-USER` iptables firewall rules. |
| `homelab::hardening::lan_cidr` | `String[1]` | `'192.168.1.0/24'` | Primary LAN CIDR trusted by UFW, `DOCKER-USER`, and Caddy. |
| `homelab::hardening::trusted_vpn_cidrs` | `Array[String[1]]` | `[]` | Additional trusted VPN client CIDRs (e.g., IPSec/WireGuard pools) granted LAN-equivalent access across UFW (rate-limited SSH + all ports), `DOCKER-USER`, and Caddy local vhosts. |
| `homelab::hardening::enable_fail2ban` | `Boolean` | `true` | Install and enable Fail2ban SSH jail. |
| `homelab::hardening::enable_unattended_upgrades` | `Boolean` | `true` | Enable automatic APT security updates. |
| `homelab::hardening::unattended_auto_reboot` | `Boolean` | `false` | Allow `unattended-upgrades` to automatically reboot when required. |
| `homelab::hardening::unattended_auto_reboot_time` | `String[1]` | `'04:00'` | Scheduled reboot time (HH:MM) if `unattended_auto_reboot` is `true`. |
| `homelab::hardening::unattended_extra_origins` | `Array[String[1]]` | `[]` | Additional APT origins (e.g., Docker, Grafana, OpenVox) patched automatically. |
| `homelab::hardening::journal_max_use` | `String[1]` | `'200M'` | Maximum disk space cap for systemd journald (`SystemMaxUse`). |
| `homelab::hardening::enable_watchdog` | `Boolean` | `true` | Enable Linux hardware watchdog via systemd. |
| `homelab::hardening::watchdog_sec` | `String[1]` | `'30s'` | Runtime hardware watchdog timeout. |
| `homelab::hardening::reboot_watchdog_sec` | `String[1]` | `'10min'` | Reboot/shutdown hardware watchdog timeout. |
| `homelab::hardening::enable_ssh_login_alerts` | `Boolean` | `true` | Send alerts via PAM hook whenever an SSH session opens. |
| `homelab::hardening::ssh_login_alert_ignore_ips` | `Array[String[1]]` | `[]` | Trusted source IPs excluded from SSH login alerts. |

## Related Documentation

[`../SECURITY.md`](../SECURITY.md)
