# Manages local DNS ad-blocking and DNSSEC/SSHFP-validating resolution using:
#   - Unbound (bare-metal APT, 127.0.0.1:5335): true DNSSEC-validating recursive
#     resolver that preserves SSHFP records and sets the AD bit.
#   - AdGuard Home (bare-metal static binary, :53 DNS + :3080 web UI): network-wide
#     ad/tracker blocking with declarative allowlists, per-device bypass clients
#     (e.g. work laptops), local DNS rewrites, and a scheduled email summary of
#     blocked queries sent via the existing Gmail SMTP configuration.
class homelab::dns (
  Boolean $enabled                             = true,
  String[1] $version                           = 'v1.0.3',
  Integer[1, 65535] $dns_port                  = 53,
  Integer[1, 65535] $web_port                  = 3080,
  String[1] $local_host                        = 'dns',
  Boolean $remote_enabled                      = false,
  Integer[1, 65535] $unbound_port              = 5335,
  String[1] $admin_user                        = 'admin',
  Optional[String[1]] $admin_password_hash     = undef,
  Array[Hash] $blocklists                      = [],
  Array[String[1]] $allowlist_domains          = [],
  Array[String[1]] $custom_rules               = [],
  Array[Hash] $bypass_clients                  = [],
  Boolean $split_dns_enabled                   = true,
  Optional[String[1]] $local_ip                = undef,
  Array[Hash] $rewrites                        = [],
  Integer[1, 90] $querylog_days                = 14,
  Boolean $report_enabled                      = false,
  String[1] $report_schedule                   = 'Sun *-*-* 09:00:00',
  Integer[1, 30] $report_period_days           = 7,
  Integer[5, 100] $report_top_n                = 25,
  Boolean $stats_exporter_enabled              = true,
  String[1] $stats_exporter_interval           = '1min',
  Integer[5, 50] $stats_exporter_top_n         = 15,
  Array[String[1]] $allowed_cidrs              = [],
) {
  $arch            = $facts['os']['architecture']
  $active_bin      = '/usr/local/bin/AdGuardHome'
  $versioned_bin   = "/usr/local/bin/AdGuardHome-${version}"
  $install_script  = '/usr/local/sbin/adguardhome-install'
  $reconcile_bin   = '/usr/local/sbin/adguardhome-reconcile'
  $report_bin      = '/usr/local/sbin/homelab-dns-report'
  $stats_bin       = '/usr/local/sbin/homelab-adguard-stats'
  $stats_state_dir = '/var/lib/homelab-adguard-stats'
  $textfile_dir    = '/var/lib/prometheus/node-exporter'
  $stats_prom      = "${textfile_dir}/adguard.prom"
  $config_dir      = '/etc/adguardhome'
  $data_dir        = '/var/lib/adguardhome'
  $desired_file    = '/etc/homelab/adguardhome-desired.json'
  homelab::systemd_reload { 'dns': }

  $effective_local_ip = $local_ip ? {
    undef   => $facts['networking']['ip'],
    default => $local_ip,
  }

  # Auto-generate split-DNS rewrites (<local_host>.<local_domain> -> host LAN IP)
  # for every effective Caddy vhost (auto-generated + manual), local-only service
  # proxy, portal, and Alertmanager, merged with any custom rewrites.
  $vhost_rewrites = ($split_dns_enabled and $effective_local_ip != undef) ? {
    true    => $homelab::caddy::effective_vhosts.reduce([]) |$memo, $pair| {
      $cfg = $pair[1]
      if $cfg['local_host'] {
        $memo + [{
          'domain' => "${cfg['local_host']}.${homelab::local_domain}",
          'answer' => $effective_local_ip,
        }]
      } else {
        $memo
      }
    },
    default => [],
  }
  $portal_rewrites = ($split_dns_enabled and $effective_local_ip != undef and $homelab::portal::enabled) ? {
    true    => [{
      'domain' => "${homelab::portal::local_host}.${homelab::local_domain}",
      'answer' => $effective_local_ip,
    }],
    default => [],
  }
  $am_rewrites = ($split_dns_enabled and $effective_local_ip != undef and $homelab::alertmanager::enabled) ? {
    true    => [{
      'domain' => "${homelab::alertmanager::local_host}.${homelab::local_domain}",
      'answer' => $effective_local_ip,
    }],
    default => [],
  }
  $local_vhost_rewrites = ($split_dns_enabled and $effective_local_ip != undef) ? {
    true    => keys($homelab::caddy::effective_local_vhosts).reduce([]) |$memo, $lh| {
      $memo + [{
        'domain' => "${lh}.${homelab::local_domain}",
        'answer' => $effective_local_ip,
      }]
    },
    default => [],
  }
  $all_rewrites = $vhost_rewrites + $portal_rewrites + $am_rewrites + $local_vhost_rewrites + $rewrites

  if $enabled {
    # -------------------------------------------------------------------------
    # 1. Free port 53 from Ubuntu systemd-resolved while keeping host DNS safe
    # -------------------------------------------------------------------------
    file { '/etc/systemd/resolved.conf.d':
      ensure => directory,
      owner  => 'root',
      group  => 'root',
      mode   => '0755',
    }

    file { '/etc/systemd/resolved.conf.d/99-homelab-adguard.conf':
      ensure  => file,
      owner   => 'root',
      group   => 'root',
      mode    => '0644',
      content => epp('homelab/resolved-homelab.conf.epp'),
      require => File['/etc/systemd/resolved.conf.d'],
      notify  => Exec['dns_restart_systemd_resolved'],
    }

    exec { 'dns_restart_systemd_resolved':
      command     => '/usr/bin/systemctl restart systemd-resolved',
      refreshonly => true,
      provider    => 'shell',
    }

    file { '/etc/resolv.conf':
      ensure  => link,
      target  => '/run/systemd/resolve/resolv.conf',
      force   => true,
      require => Exec['dns_restart_systemd_resolved'],
    }

    # -------------------------------------------------------------------------
    # 2. Local Unbound DNSSEC-validating recursive resolver (127.0.0.1:5335)
    # -------------------------------------------------------------------------
    package { ['unbound', 'dns-root-data', 'python3-yaml']:
      ensure => installed,
    }

    file { '/etc/unbound/unbound.conf.d/homelab.conf':
      ensure       => file,
      owner        => 'root',
      group        => 'root',
      mode         => '0644',
      content      => epp('homelab/unbound-homelab.conf.epp', {
        'unbound_port' => $unbound_port,
      }),
      validate_cmd => '/usr/sbin/unbound-checkconf %',
      require      => Package['unbound', 'dns-root-data'],
      notify       => Service['unbound'],
    }

    service { 'unbound':
      ensure  => running,
      enable  => true,
      require => [
        Package['unbound', 'dns-root-data'],
        File['/etc/unbound/unbound.conf.d/homelab.conf'],
      ],
    }

    # -------------------------------------------------------------------------
    # 3. AdGuard Home (dedicated unprivileged user, CAP_NET_BIND_SERVICE only)
    # -------------------------------------------------------------------------
    group { 'adguard':
      ensure => present,
      system => true,
    }

    user { 'adguard':
      ensure     => present,
      system     => true,
      gid        => 'adguard',
      home       => $data_dir,
      shell      => '/usr/sbin/nologin',
      managehome => false,
      require    => Group['adguard'],
    }

    file { [$config_dir, $data_dir]:
      ensure  => directory,
      owner   => 'adguard',
      group   => 'adguard',
      mode    => '0750',
      require => User['adguard'],
    }

    file { $install_script:
      ensure  => file,
      owner   => 'root',
      group   => 'root',
      mode    => '0750',
      content => epp('homelab/adguardhome-install.sh.epp', {
        'arch'       => $arch,
        'active_bin' => $active_bin,
      }),
    }

    exec { "adguardhome_install_${version}":
      command  => "${install_script} ${version}",
      unless   => "/usr/bin/test \"\$(readlink -f ${active_bin} 2>/dev/null)\" = \"${versioned_bin}\"",
      provider => 'shell',
      require  => File[$install_script],
    }

    file { $desired_file:
      ensure    => file,
      owner     => 'root',
      group     => 'root',
      mode      => '0600',
      show_diff => false,
      content   => template('homelab/adguardhome-desired.json.erb'),
      require   => File['/etc/homelab'],
    }

    file { $reconcile_bin:
      ensure  => file,
      owner   => 'root',
      group   => 'root',
      mode    => '0750',
      content => epp('homelab/adguardhome-reconcile.py.epp'),
    }

    exec { 'adguardhome_reconcile_config':
      command => $reconcile_bin,
      unless  => "${reconcile_bin} --check",
      require => [
        Package['python3-yaml'],
        User['adguard'],
        File[$config_dir],
        File[$data_dir],
        File[$desired_file],
        File[$reconcile_bin],
      ],
      notify  => Service['adguardhome'],
    }

    file { '/etc/systemd/system/adguardhome.service':
      ensure  => file,
      owner   => 'root',
      group   => 'root',
      mode    => '0644',
      content => epp('homelab/adguardhome.service.epp', {
        'active_bin' => $active_bin,
        'config_dir' => $config_dir,
        'data_dir'   => $data_dir,
      }),
      require => [
        User['adguard'],
        Exec["adguardhome_install_${version}"],
        Exec['adguardhome_reconcile_config'],
      ],
      notify  => [
        Homelab::Systemd_reload['dns'],
        Service['adguardhome'],
      ],
    }

    service { 'adguardhome':
      ensure  => running,
      enable  => true,
      require => [
        Service['unbound'],
        File['/etc/systemd/resolved.conf.d/99-homelab-adguard.conf'],
        Exec['dns_restart_systemd_resolved'],
        File['/etc/resolv.conf'],
        File['/etc/systemd/system/adguardhome.service'],
        Exec['adguardhome_reconcile_config'],
        Homelab::Systemd_reload['dns'],
      ],
    }

    # Optional extra CIDR rules (primary LAN CIDR is already open).
    homelab::firewall_rule { 'dns_udp':
      port          => $dns_port,
      proto         => 'udp',
      allowed_cidrs => $allowed_cidrs,
      comment       => 'AdGuard Home DNS (UDP)',
    }

    homelab::firewall_rule { 'dns_tcp':
      port          => $dns_port,
      proto         => 'tcp',
      allowed_cidrs => $allowed_cidrs,
      comment       => 'AdGuard Home DNS (TCP)',
    }

    # -------------------------------------------------------------------------
    # 4. Scheduled Blocked-DNS Statistics Email Report
    # -------------------------------------------------------------------------
    file { $report_bin:
      ensure  => file,
      owner   => 'root',
      group   => 'root',
      mode    => '0750',
      content => epp('homelab/dns-report.py.epp', {
        'data_dir'     => $data_dir,
        'desired_file' => $desired_file,
        'period_days'  => $report_period_days,
        'top_n'        => $report_top_n,
      }),
    }

    file { '/etc/systemd/system/homelab-dns-report.service':
      ensure  => file,
      owner   => 'root',
      group   => 'root',
      mode    => '0644',
      content => epp('homelab/dns-report.service.epp', {
        'report_bin' => $report_bin,
      }),
      require => File[$report_bin],
      notify  => Homelab::Systemd_reload['dns'],
    }

    file { '/etc/systemd/system/homelab-dns-report.timer':
      ensure  => file,
      owner   => 'root',
      group   => 'root',
      mode    => '0644',
      content => epp('homelab/generic.timer.epp', {
        'description'          => 'Scheduled AdGuard Home blocked-DNS summary email timer',
        'managed_by'           => 'homelab::dns',
        'schedule'             => $report_schedule,
        'randomized_delay_sec' => '10min',
        'persistent'           => true,
      }),
      require => File['/etc/systemd/system/homelab-dns-report.service'],
      notify  => [
        Homelab::Systemd_reload['dns'],
        Service['homelab-dns-report.timer'],
      ],
    }

    service { 'homelab-dns-report.timer':
      ensure  => $report_enabled ? { true => running, default => stopped },
      enable  => $report_enabled,
      require => [
        File['/etc/systemd/system/homelab-dns-report.service'],
        File['/etc/systemd/system/homelab-dns-report.timer'],
        Homelab::Systemd_reload['dns'],
      ],
    }

    # -------------------------------------------------------------------------
    # 5. Lightweight AdGuard Home Prometheus Textfile Exporter (0 MB idle RAM)
    # -------------------------------------------------------------------------
    $stats_active = $stats_exporter_enabled and $homelab::monitoring::enabled and $homelab::monitoring::enable_node_exporter

    if $stats_active {
      file { $stats_state_dir:
        ensure => directory,
        owner  => 'root',
        group  => 'root',
        mode   => '0750',
      }

      file { $stats_bin:
        ensure  => file,
        owner   => 'root',
        group   => 'root',
        mode    => '0750',
        content => epp('homelab/adguard-stats-exporter.py.epp', {
          'data_dir'         => $data_dir,
          'desired_file'     => $desired_file,
          'textfile_path'    => $stats_prom,
          'state_file'       => "${stats_state_dir}/state.json",
          'dhcp_leases_file' => '/var/lib/homelab-router/dhcp_leases.json',
          'top_n'            => $stats_exporter_top_n,
        }),
        require => File[$stats_state_dir],
      }

      file { '/etc/systemd/system/homelab-adguard-stats.service':
        ensure  => file,
        owner   => 'root',
        group   => 'root',
        mode    => '0644',
        content => epp('homelab/adguard-stats-exporter.service.epp', {
          'exporter_bin' => $stats_bin,
          'data_dir'     => $data_dir,
          'textfile_dir' => $textfile_dir,
          'state_dir'    => $stats_state_dir,
        }),
        require => [
          File[$stats_bin],
          File[$stats_state_dir],
          File[$data_dir],
        ],
        notify  => Homelab::Systemd_reload['dns'],
      }

      file { '/etc/systemd/system/homelab-adguard-stats.timer':
        ensure  => file,
        owner   => 'root',
        group   => 'root',
        mode    => '0644',
        content => epp('homelab/generic.timer.epp', {
          'description'  => 'Periodic AdGuard Home DNS metrics export',
          'managed_by'   => 'homelab::dns',
          'on_boot_sec'  => '1min',
          'interval'     => $stats_exporter_interval,
          'accuracy_sec' => '10s',
        }),
        require => File['/etc/systemd/system/homelab-adguard-stats.service'],
        notify  => [
          Homelab::Systemd_reload['dns'],
          Service['homelab-adguard-stats.timer'],
        ],
      }

      service { 'homelab-adguard-stats.timer':
        ensure  => running,
        enable  => true,
        require => [
          File['/etc/systemd/system/homelab-adguard-stats.service'],
          File['/etc/systemd/system/homelab-adguard-stats.timer'],
          Homelab::Systemd_reload['dns'],
        ],
      }
    } else {
      service { 'homelab-adguard-stats.timer':
        ensure => stopped,
        enable => false,
      }

      file { $stats_prom:
        ensure => absent,
      }
    }
  } else {
    service { ['adguardhome', 'unbound', 'homelab-dns-report.timer', 'homelab-adguard-stats.timer']:
      ensure => stopped,
      enable => false,
    }

    file { $stats_prom:
      ensure => absent,
    }
  }
}
