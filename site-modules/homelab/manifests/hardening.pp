# Slims and hardens an Ubuntu LTS homelab server without breaking Docker,
# Home Assistant (host networking / BLE), VictoriaMetrics, Caddy, or cloudflared.
class homelab::hardening (
  Boolean $enabled                         = true,
  Boolean $remove_snapd                    = true,
  Array[String[1]] $purge_packages         = [],
  Array[String[1]] $disabled_kernel_modules = [],
  Boolean $blacklist_usb_storage           = false,
  Boolean $manage_ssh                      = true,
  Boolean $ssh_password_auth               = false,
  Integer[1, 65535] $ssh_port              = 22,
  Boolean $manage_firewall                 = true,
  String[1] $lan_cidr                      = '192.168.1.0/24',
  Array[String[1]] $trusted_vpn_cidrs      = [],
  Boolean $enable_fail2ban                 = true,
  Boolean $enable_unattended_upgrades            = true,
  Boolean $unattended_auto_reboot                = false,
  String[1] $unattended_auto_reboot_time         = '04:00',
  Array[String[1]] $unattended_extra_origins     = [],
  String[1] $journal_max_use                     = '200M',
  Enum['debug', 'info', 'notice', 'warning', 'err'] $systemd_log_level = 'notice',
  Boolean $enable_watchdog                       = true,
  String[1] $watchdog_sec                        = '30s',
  String[1] $reboot_watchdog_sec                 = '10min',
  Boolean $enable_ssh_login_alerts               = true,
  Array[String[1]] $ssh_login_alert_ignore_ips   = [],
) {
  $trusted_cidrs = unique([$lan_cidr] + $trusted_vpn_cidrs)

  if $enabled {
    # -------------------------------------------------------------------------
    # 1. Slimming: purge unnecessary packages & block snapd from returning
    # -------------------------------------------------------------------------
    if $remove_snapd {
      file { '/etc/apt/preferences.d/nosnap.pref':
        ensure  => file,
        owner   => 'root',
        group   => 'root',
        mode    => '0644',
        content => "Package: snapd\nPin: release a=*\nPin-Priority: -10\n",
      }

      $all_purge_packages = unique($purge_packages + ['snapd'])

      exec { 'hardening_cleanup_snap_dirs':
        command     => '/usr/bin/rm -rf /snap /var/snap /var/lib/snapd /var/cache/snapd /usr/lib/snapd',
        refreshonly => true,
        subscribe   => Package['snapd'],
      }
    } else {
      $all_purge_packages = unique($purge_packages)
    }

    if $all_purge_packages.length > 0 {
      package { $all_purge_packages:
        ensure => purged,
        notify => Exec['hardening_apt_autoremove'],
      }
      if $remove_snapd {
        File['/etc/apt/preferences.d/nosnap.pref'] -> Package['snapd']
      }
    }

    exec { 'hardening_apt_autoremove':
      command     => '/usr/bin/apt-get autoremove --purge -y && /usr/bin/apt-get clean && /usr/bin/systemctl daemon-reload && /usr/bin/systemctl reset-failed',
      environment => ['DEBIAN_FRONTEND=noninteractive'],
      refreshonly => true,
      provider    => 'shell',
    }

    file { '/etc/default/motd-news':
      ensure  => file,
      owner   => 'root',
      group   => 'root',
      mode    => '0644',
      content => "ENABLED=0\n",
    }

    # Disable cloud-init cleanly via its official flag file instead of purging
    # the package (purging cloud-init can remove /etc/netplan/50-cloud-init.yaml
    # and strand a headless box without DHCP on its next reboot).
    file { '/etc/cloud':
      ensure => directory,
      owner  => 'root',
      group  => 'root',
      mode   => '0755',
    }

    file { '/etc/cloud/cloud-init.disabled':
      ensure  => file,
      owner   => 'root',
      group   => 'root',
      mode    => '0644',
      content => "# Managed by Puppet (homelab::hardening)\n",
      require => File['/etc/cloud'],
    }

    # Safety net: if /etc/netplan/ ever ends up with zero YAML configs, seed a
    # resilient DHCP config on en* so the next reboot can never lose LAN access.
    exec { 'hardening_ensure_netplan_exists':
      command  => "umask 077 && printf 'network:\\n  version: 2\\n  renderer: networkd\\n  ethernets:\\n    eth-all:\\n      match:\\n        name: \"en*\"\\n      dhcp4: true\\n      dhcp-identifier: mac\\n      optional: true\\n' > /etc/netplan/01-homelab-dhcp.yaml && chmod 0600 /etc/netplan/01-homelab-dhcp.yaml",
      onlyif   => '/usr/bin/test -d /etc/netplan',
      unless   => '/usr/bin/find /etc/netplan -maxdepth 1 -type f -name "*.yaml" | /usr/bin/grep -q .',
      provider => 'shell',
    }

    # -------------------------------------------------------------------------
    # 2. Kernel module blacklist (prevents auto-load and manual modprobe)
    # -------------------------------------------------------------------------
    $snap_modules      = $remove_snapd ? { true => ['squashfs'], default => [] }
    $bt_modules        = $homelab::enable_bluetooth ? { false => ['bluetooth', 'btusb'], default => [] }
    $usb_store_modules = $blacklist_usb_storage ? { true => ['usb-storage'], default => [] }
    $final_modules     = $disabled_kernel_modules + $snap_modules + $bt_modules + $usb_store_modules

    file { '/etc/modprobe.d/99-homelab-hardening.conf':
      ensure  => file,
      owner   => 'root',
      group   => 'root',
      mode    => '0644',
      content => epp('homelab/modprobe-hardening.conf.epp', {
        'modules' => $final_modules,
      }),
      notify  => Exec['hardening_update_initramfs'],
    }

    exec { 'hardening_update_initramfs':
      command     => '/usr/sbin/update-initramfs -u',
      refreshonly => true,
    }

    # -------------------------------------------------------------------------
    # 3. Kernel & network sysctl hardening (Docker-compatible)
    # -------------------------------------------------------------------------
    file { '/etc/sysctl.d/99-homelab-hardening.conf':
      ensure  => file,
      owner   => 'root',
      group   => 'root',
      mode    => '0644',
      content => epp('homelab/sysctl-hardening.conf.epp'),
      notify  => Exec['hardening_sysctl_reload'],
    }

    exec { 'hardening_sysctl_reload':
      command     => '/usr/sbin/sysctl --system',
      refreshonly => true,
    }

    # -------------------------------------------------------------------------
    # 4. Disable core dumps & cap systemd-journald disk usage
    # -------------------------------------------------------------------------
    file { '/etc/security/limits.d/99-homelab-no-coredumps.conf':
      ensure  => file,
      owner   => 'root',
      group   => 'root',
      mode    => '0644',
      content => "* hard core 0\n* soft core 0\n",
    }

    file { '/etc/systemd/journald.conf.d':
      ensure => directory,
      owner  => 'root',
      group  => 'root',
      mode   => '0755',
    }

    file { '/etc/systemd/journald.conf.d/99-homelab.conf':
      ensure  => file,
      owner   => 'root',
      group   => 'root',
      mode    => '0644',
      content => epp('homelab/journald-limits.conf.epp', {
        'journal_max_use' => $journal_max_use,
      }),
      require => File['/etc/systemd/journald.conf.d'],
      notify  => Exec['hardening_restart_journald'],
    }

    exec { 'hardening_restart_journald':
      command     => '/usr/bin/systemctl restart systemd-journald',
      refreshonly => true,
    }

    # -------------------------------------------------------------------------
    # 5. OpenSSH hardening (00- prefix wins over Ubuntu 50-cloud-init.conf)
    # -------------------------------------------------------------------------
    if $manage_ssh {
      package { 'openssh-server':
        ensure => installed,
      }

      file { '/etc/ssh/sshd_config.d':
        ensure  => directory,
        owner   => 'root',
        group   => 'root',
        mode    => '0755',
        require => Package['openssh-server'],
      }

      # Safety guardrail: do not disable SSH password authentication if no
      # admin user has SSH authorized_keys configured in Hiera.
      $has_admin_ssh_keys = $homelab::admin_users.any |$_, $cfg| {
        $keys = $cfg['ssh_authorized_keys'] ? { undef => [], default => $cfg['ssh_authorized_keys'] }
        $keys.length > 0
      }
      $effective_ssh_password_auth = (!$ssh_password_auth and !$has_admin_ssh_keys) ? {
        true    => true,
        default => $ssh_password_auth,
      }
      if !$ssh_password_auth and !$has_admin_ssh_keys {
        notify { 'homelab_ssh_password_auth_guardrail':
          message => 'homelab::hardening: keeping SSH PasswordAuthentication enabled because no homelab::admin_users SSH authorized_keys are configured.',
        }
      }

      file { '/etc/ssh/sshd_config.d/00-homelab-hardening.conf':
        ensure       => file,
        owner        => 'root',
        group        => 'root',
        mode         => '0600',
        content      => epp('homelab/sshd-hardening.conf.epp', {
          'password_auth' => $effective_ssh_password_auth,
          'port'          => $ssh_port,
        }),
        validate_cmd => '/bin/sh -c "mkdir -p /run/sshd && /usr/sbin/sshd -t -f %"',
        require      => File['/etc/ssh/sshd_config.d'],
        notify       => Exec['hardening_reload_ssh'],
      }

      exec { 'hardening_reload_ssh':
        command     => '/usr/bin/systemctl daemon-reload && if /usr/bin/systemctl is-active -q ssh.socket; then /usr/bin/systemctl restart ssh.socket; else /usr/bin/systemctl reload-or-restart ssh; fi',
        refreshonly => true,
        provider    => 'shell',
      }

      # Instant PAM sshd login notifications (non-blocking double-fork hook)
      $ssh_alert_script = '/usr/local/sbin/homelab-ssh-login-alert'
      $pam_hook_line    = "session optional pam_exec.so seteuid ${ssh_alert_script}"

      file { $ssh_alert_script:
        ensure  => $enable_ssh_login_alerts ? { true => file, default => absent },
        owner   => 'root',
        group   => 'root',
        mode    => '0750',
        content => epp('homelab/ssh-login-alert.py.epp', {
          'ignore_ips_csv' => $ssh_login_alert_ignore_ips.join(','),
        }),
      }

      if $enable_ssh_login_alerts {
        exec { 'hardening_pam_sshd_login_alert_add':
          command  => "printf '\\n# Managed by Puppet (homelab::hardening)\\n%s\\n' '${pam_hook_line}' >> /etc/pam.d/sshd",
          unless   => "/usr/bin/grep -qF '${ssh_alert_script}' /etc/pam.d/sshd",
          onlyif   => '/usr/bin/test -f /etc/pam.d/sshd',
          provider => 'shell',
          require  => [
            Package['openssh-server'],
            File[$ssh_alert_script],
          ],
        }
      } else {
        exec { 'hardening_pam_sshd_login_alert_remove':
          command  => "/usr/bin/sed -i '\\|${ssh_alert_script}|d' /etc/pam.d/sshd",
          onlyif   => "/usr/bin/test -f /etc/pam.d/sshd && /usr/bin/grep -qF '${ssh_alert_script}' /etc/pam.d/sshd",
          provider => 'shell',
          require  => Package['openssh-server'],
        }
      }
    }

    # -------------------------------------------------------------------------
    # 5b. Linux hardware watchdog (auto-reboots on kernel hang/panic)
    # -------------------------------------------------------------------------
    file { '/etc/systemd/system.conf.d':
      ensure => directory,
      owner  => 'root',
      group  => 'root',
      mode   => '0755',
    }

    if $enable_watchdog {
      file { '/etc/systemd/system.conf.d/99-homelab-watchdog.conf':
        ensure  => file,
        owner   => 'root',
        group   => 'root',
        mode    => '0644',
        content => epp('homelab/systemd-watchdog.conf.epp', {
          'watchdog_sec'        => $watchdog_sec,
          'reboot_watchdog_sec' => $reboot_watchdog_sec,
        }),
        require => File['/etc/systemd/system.conf.d'],
        notify  => Exec['hardening_systemd_reexec'],
      }
    } else {
      file { '/etc/systemd/system.conf.d/99-homelab-watchdog.conf':
        ensure => absent,
        notify => Exec['hardening_systemd_reexec'],
      }
    }

    file { '/etc/systemd/system.conf.d/99-homelab-loglevel.conf':
      ensure  => file,
      owner   => 'root',
      group   => 'root',
      mode    => '0644',
      content => "# Managed by Puppet (homelab::hardening)\n# Suppresses routine info-level Starting/Finished/Deactivated timer chatter\n# from PID 1 (init.scope) while keeping notice/warning/error events and all\n# individual service stdout/stderr logs intact.\n[Manager]\nLogLevel=${systemd_log_level}\n",
      require => File['/etc/systemd/system.conf.d'],
      notify  => Exec['hardening_systemd_reexec'],
    }

    exec { 'hardening_systemd_reexec':
      command     => '/usr/bin/systemctl daemon-reexec',
      refreshonly => true,
    }

    # -------------------------------------------------------------------------
    # 6. Host firewall (UFW): allow SSH + LAN before enabling
    # -------------------------------------------------------------------------
    if $manage_firewall {
      package { 'ufw':
        ensure => installed,
      }

      exec { 'hardening_ufw_defaults':
        command  => '/usr/sbin/ufw default deny incoming && /usr/sbin/ufw default allow outgoing',
        unless   => '/usr/sbin/ufw status verbose | /usr/bin/grep -q "Default: deny (incoming), allow (outgoing)"',
        provider => 'shell',
        require  => Package['ufw'],
      }

      exec { 'hardening_ufw_allow_ssh':
        command  => "/usr/sbin/ufw insert 1 limit from ${lan_cidr} to any port ${ssh_port} proto tcp comment 'Rate-limited SSH (LAN)' || /usr/sbin/ufw limit from ${lan_cidr} to any port ${ssh_port} proto tcp comment 'Rate-limited SSH (LAN)'",
        unless   => "/usr/sbin/ufw status | /usr/bin/grep -qE '^${ssh_port}/tcp[[:space:]]+LIMIT[[:space:]]+${lan_cidr}([[:space:]]|\$)'",
        provider => 'shell',
        require  => Exec['hardening_ufw_defaults'],
      }

      exec { 'hardening_ufw_allow_lan':
        command  => "/usr/sbin/ufw allow from ${lan_cidr} comment 'Local homelab LAN'",
        unless   => "/usr/sbin/ufw status | /usr/bin/grep -qE '^Anywhere[[:space:]]+ALLOW[[:space:]]+${lan_cidr}([[:space:]]|\$)'",
        provider => 'shell',
        require  => Exec['hardening_ufw_allow_ssh'],
      }

      exec { 'hardening_ufw_enable':
        command  => '/usr/sbin/ufw --force enable',
        unless   => '/usr/sbin/ufw status | /usr/bin/grep -q "^Status: active"',
        provider => 'shell',
        require  => [
          Exec['hardening_ufw_allow_ssh'],
          Exec['hardening_ufw_allow_lan'],
        ],
      }

      $trusted_vpn_cidrs.each |$cidr| {
        if $cidr != $lan_cidr {
          exec { "hardening_ufw_allow_ssh_vpn_${cidr}":
            command  => "/usr/sbin/ufw insert 1 limit from ${cidr} to any port ${ssh_port} proto tcp comment 'Rate-limited SSH (Trusted VPN)' || /usr/sbin/ufw limit from ${cidr} to any port ${ssh_port} proto tcp comment 'Rate-limited SSH (Trusted VPN)'",
            unless   => "/usr/sbin/ufw status | /usr/bin/grep -qE '^${ssh_port}/tcp( \\(v6\\))?[[:space:]]+LIMIT[[:space:]]+${cidr}([[:space:]]|\$)'",
            provider => 'shell',
            require  => Exec['hardening_ufw_enable'],
          }

          exec { "hardening_ufw_allow_vpn_${cidr}":
            command  => "/usr/sbin/ufw allow from ${cidr} comment 'Trusted VPN'",
            unless   => "/usr/sbin/ufw status | /usr/bin/grep -qE '^Anywhere( \\(v6\\))?[[:space:]]+ALLOW[[:space:]]+${cidr}([[:space:]]|\$)'",
            provider => 'shell',
            require  => Exec["hardening_ufw_allow_ssh_vpn_${cidr}"],
          }
        }
      }
    }

    # -------------------------------------------------------------------------
    # 7. Fail2ban (SSH brute-force protection)
    # -------------------------------------------------------------------------
    if $enable_fail2ban {
      package { 'fail2ban':
        ensure => installed,
      }

      # Remove legacy .conf filename (sorted before Ubuntu's defaults-debian.conf).
      file { '/etc/fail2ban/jail.d/99-homelab-sshd.conf':
        ensure => absent,
        notify => Service['fail2ban'],
      }

      # .local loads after all .conf files (including defaults-debian.conf).
      file { '/etc/fail2ban/jail.d/99-homelab-sshd.local':
        ensure  => file,
        owner   => 'root',
        group   => 'root',
        mode    => '0644',
        content => "[sshd]\nenabled = true\nport = ${ssh_port}\nbackend = systemd\nmaxretry = 5\nbantime = 1h\nfindtime = 10m\n",
        require => Package['fail2ban'],
        notify  => Service['fail2ban'],
      }

      service { 'fail2ban':
        ensure  => running,
        enable  => true,
        require => [
          Package['fail2ban'],
          File['/etc/fail2ban/jail.d/99-homelab-sshd.local'],
        ],
      }
    }

    # -------------------------------------------------------------------------
    # 8. Automatic Ubuntu security upgrades
    # -------------------------------------------------------------------------
    if $enable_unattended_upgrades {
      package { 'unattended-upgrades':
        ensure => installed,
      }

      file { '/etc/apt/apt.conf.d/20auto-upgrades':
        ensure  => file,
        owner   => 'root',
        group   => 'root',
        mode    => '0644',
        content => "APT::Periodic::Update-Package-Lists \"1\";\nAPT::Periodic::Unattended-Upgrade \"1\";\nAPT::Periodic::AutocleanInterval \"7\";\n",
        require => Package['unattended-upgrades'],
      }

      file { '/etc/apt/apt.conf.d/51homelab-unattended-upgrades':
        ensure  => file,
        owner   => 'root',
        group   => 'root',
        mode    => '0644',
        content => epp('homelab/unattended-upgrades.conf.epp', {
          'auto_reboot'            => $unattended_auto_reboot,
          'auto_reboot_time'       => $unattended_auto_reboot_time,
          'extra_origins_patterns' => $unattended_extra_origins,
        }),
        require => Package['unattended-upgrades'],
      }

      homelab::systemd_reload { 'hardening': }

      file { '/etc/systemd/system/apt-daily.timer.d':
        ensure => directory,
        owner  => 'root',
        group  => 'root',
        mode   => '0755',
      }

      file { '/etc/systemd/system/apt-daily.timer.d/homelab.conf':
        ensure  => file,
        owner   => 'root',
        group   => 'root',
        mode    => '0644',
        content => "# Managed by Puppet (homelab::hardening)\n# Refresh APT package lists before apt-daily-upgrade.timer (06:00-07:00) and\n# homelab-update-check.timer (08:00-08:10) instead of Ubuntu's 12h random window.\n[Timer]\nOnCalendar=\nOnCalendar=*-*-* 05:00\nRandomizedDelaySec=30min\n",
        require => [
          Package['unattended-upgrades'],
          File['/etc/systemd/system/apt-daily.timer.d'],
        ],
        notify  => [
          Homelab::Systemd_reload['hardening'],
          Service['apt-daily.timer'],
        ],
      }

      service { 'apt-daily.timer':
        ensure  => running,
        enable  => true,
        require => [
          Package['unattended-upgrades'],
          File['/etc/systemd/system/apt-daily.timer.d/homelab.conf'],
          Homelab::Systemd_reload['hardening'],
        ],
      }

      service { 'apt-daily-upgrade.timer':
        ensure  => running,
        enable  => true,
        require => Package['unattended-upgrades'],
      }
    }
  }
}
