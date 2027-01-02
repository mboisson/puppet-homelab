# Manages single-node VictoriaLogs bare metal as a hardened systemd service
# (centralized structured logs for host journald, Docker containers, Hubitat
# live logsocket, and optional ASUS router syslog over LAN UDP/TCP).
#
# Downloads the pinned official static binary from GitHub Releases with SHA-256
# verification and keeps the previous binary for rollback. Newer releases are
# reported by homelab::update_alerts.
#
# Toggling homelab::victorialogs::enabled to false stops and disables
# VictoriaLogs and all log shippers, removes the Grafana datasource, Caddy
# route, split-DNS rewrite, portal card, scrape job, and blackbox probe while
# preserving /var/lib/victorialogs on disk.
class homelab::victorialogs (
  Boolean $enabled                             = false,
  String[1] $version                           = 'v1.57.0',
  String[1] $bind_addr                         = '127.0.0.1',
  Integer[1, 65535] $port                      = 9428,
  String[1] $local_host                        = 'logs',
  String[1] $retention_period                  = '90d',
  String[1] $data_dir                          = '/var/lib/victorialogs',
  Boolean $auto_update                         = true,
  String[1] $auto_update_schedule              = 'Sun *-*-* 03:15:00',
  Boolean $enable_journald_upload              = true,
  Boolean $enable_docker_logs                  = true,
  Integer[5, 300] $docker_poll_interval        = 15,
  Array[String[1]] $docker_exclude_containers  = [],
  Boolean $enable_syslog_udp                   = false,
  Boolean $enable_syslog_tcp                   = false,
  Boolean $enable_syslog_filter                = true,
  String[1] $syslog_bind_addr                  = '0.0.0.0',
  Integer[1, 65535] $syslog_port               = 1514,
  Integer[1, 65535] $syslog_internal_port      = 15140,
  Boolean $enable_hubitat_logs                 = false,
  Hash[String[1], Hash] $hubitat_instances     = {},
  Boolean $enable_anomaly_stats                = true,
  String[1] $anomaly_stats_interval            = '5min',
  Integer[1] $anomaly_emitter_floor            = 300,
  Integer[1] $anomaly_signature_min_hits       = 3,
  Array[String[1]] $allowed_cidrs              = [],
) {
  $arch            = $facts['os']['architecture']
  $config_dir      = '/etc/victorialogs'
  $listen_addr     = "${bind_addr}:${port}"
  $active_bin      = '/usr/local/bin/victoria-logs-prod'
  $versioned_bin   = "/usr/local/bin/victoria-logs-prod-${version}"
  $update_script   = '/usr/local/sbin/victorialogs-update'
  $docker_shipper  = '/usr/local/sbin/homelab-docker-logs'
  $docker_state    = '/var/lib/homelab-docker-logs'
  $hubitat_shipper = '/usr/local/sbin/hubitat2logs'
  $hubitat_cfg     = '/etc/homelab/hubitat-logs.json'
  $syslog_relay    = '/usr/local/sbin/homelab-syslog-relay'
  $log_stats_bin   = '/usr/local/sbin/homelab-log-stats'
  $textfile_dir    = '/var/lib/prometheus/node-exporter'
  $log_stats_prom  = "${textfile_dir}/victorialogs_stats.prom"
  $ingest_url      = "http://127.0.0.1:${port}"
  $syslog_relay_active = $enable_syslog_udp and $enable_syslog_filter
  $syslog_udp_addr = $enable_syslog_udp ? {
    true    => ($enable_syslog_filter ? { true => "127.0.0.1:${syslog_internal_port}", default => "${syslog_bind_addr}:${syslog_port}" }),
    default => undef,
  }
  $syslog_tcp_addr = $enable_syslog_tcp ? { true => "${syslog_bind_addr}:${syslog_port}", default => undef }

  $shared_log_hubs = $homelab::hubitat_hubs.filter |$_, $cfg| {
    ($cfg['enabled'] != false) and ($cfg['logs_enabled'] != false) and ($cfg['url'] =~ String[1])
  }
  $all_log_names = unique(keys($shared_log_hubs) + keys($hubitat_instances))
  $enabled_hubitat_logs = $all_log_names.reduce({}) |$memo, $name| {
    $base_cfg = $shared_log_hubs[$name] ? { undef => {}, default => $shared_log_hubs[$name] }
    $ovr_cfg  = $hubitat_instances[$name] ? { undef => {}, default => $hubitat_instances[$name] }
    $merged   = $base_cfg + $ovr_cfg
    $is_on    = ($ovr_cfg != {}) ? {
      true    => ($merged['enabled'] != false) and ($merged['logs_enabled'] != false),
      default => true,
    }
    if $is_on and ($merged['url'] =~ String[1]) {
      $memo + { $name => $merged }
    } else {
      $memo
    }
  }
  $shared_hubitat_hubs = $homelab::hubitat_hubs
  $all_known_hubs      = unique(keys($homelab::hubitat_hubs) + keys($hubitat_instances))

  homelab::systemd_reload { 'victorialogs': }

  if $enabled {
    group { 'victorialogs':
      ensure => present,
      system => true,
    }

    user { 'victorialogs':
      ensure     => present,
      system     => true,
      gid        => 'victorialogs',
      home       => $data_dir,
      shell      => '/usr/sbin/nologin',
      managehome => false,
      require    => Group['victorialogs'],
    }

    file { $config_dir:
      ensure => directory,
      owner  => 'root',
      group  => 'victorialogs',
      mode   => '0750',
    }

    file { $data_dir:
      ensure  => directory,
      owner   => 'victorialogs',
      group   => 'victorialogs',
      mode    => '0750',
      require => User['victorialogs'],
    }

    file { $update_script:
      ensure  => file,
      owner   => 'root',
      group   => 'root',
      mode    => '0750',
      content => epp('homelab/victorialogs-update.sh.epp', {
        'arch'       => $arch,
        'active_bin' => $active_bin,
      }),
    }

    $install_unless = $auto_update ? {
      true    => "/usr/bin/test -x ${active_bin}",
      default => "/usr/bin/test \"\$(readlink -f ${active_bin} 2>/dev/null)\" = \"${versioned_bin}\"",
    }

    exec { "victorialogs_install_${version}":
      command  => "${update_script} ${version}",
      unless   => $install_unless,
      provider => 'shell',
      require  => File[$update_script],
    }

    file { '/etc/systemd/system/victorialogs.service':
      ensure  => file,
      owner   => 'root',
      group   => 'root',
      mode    => '0644',
      content => epp('homelab/victorialogs.service.epp', {
        'active_bin'       => $active_bin,
        'data_dir'         => $data_dir,
        'listen_addr'      => $listen_addr,
        'retention_period' => $retention_period,
        'syslog_udp_addr'  => $syslog_udp_addr,
        'syslog_tcp_addr'  => $syslog_tcp_addr,
      }),
      require => [
        User['victorialogs'],
        Exec["victorialogs_install_${version}"],
        File[$data_dir],
      ],
      notify  => [
        Homelab::Systemd_reload['victorialogs'],
        Service['victorialogs'],
      ],
    }

    service { 'victorialogs':
      ensure  => running,
      enable  => true,
      require => [
        File['/etc/systemd/system/victorialogs.service'],
        Homelab::Systemd_reload['victorialogs'],
      ],
    }

    # Optional scheduled VictoriaLogs auto-updates (disabled by default).
    file { '/etc/systemd/system/victorialogs-update.service':
      ensure  => file,
      owner   => 'root',
      group   => 'root',
      mode    => '0644',
      content => epp('homelab/victorialogs-update.service.epp', {
        'update_script' => $update_script,
      }),
      require => File[$update_script],
      notify  => Homelab::Systemd_reload['victorialogs'],
    }

    file { '/etc/systemd/system/victorialogs-update.timer':
      ensure  => file,
      owner   => 'root',
      group   => 'root',
      mode    => '0644',
      content => epp('homelab/generic.timer.epp', {
        'description'          => 'Weekly VictoriaLogs auto-update timer',
        'managed_by'           => 'homelab::victorialogs',
        'schedule'             => $auto_update_schedule,
        'randomized_delay_sec' => '15m',
        'persistent'           => true,
      }),
      require => File['/etc/systemd/system/victorialogs-update.service'],
      notify  => [
        Homelab::Systemd_reload['victorialogs'],
        Service['victorialogs-update.timer'],
      ],
    }

    service { 'victorialogs-update.timer':
      ensure  => $auto_update ? { true => running, default => stopped },
      enable  => $auto_update,
      require => [
        File['/etc/systemd/system/victorialogs-update.service'],
        File['/etc/systemd/system/victorialogs-update.timer'],
        Homelab::Systemd_reload['victorialogs'],
      ],
    }

    if $bind_addr != '127.0.0.1' {
      homelab::firewall_rule { 'victorialogs_http':
        port          => $port,
        allowed_cidrs => $allowed_cidrs,
        comment       => 'VictoriaLogs HTTP',
      }
    }

    if $enable_syslog_udp {
      homelab::firewall_rule { 'victorialogs_syslog_udp':
        port          => $syslog_port,
        proto         => 'udp',
        allowed_cidrs => $allowed_cidrs,
        comment       => 'VictoriaLogs Syslog (UDP)',
      }
    }

    if $enable_syslog_tcp {
      homelab::firewall_rule { 'victorialogs_syslog_tcp':
        port          => $syslog_port,
        proto         => 'tcp',
        allowed_cidrs => $allowed_cidrs,
        comment       => 'VictoriaLogs Syslog (TCP)',
      }
    }

    # -------------------------------------------------------------------------
    # 1. Host journald -> VictoriaLogs (native systemd-journal-upload)
    # -------------------------------------------------------------------------
    if $enable_journald_upload {
      package { 'systemd-journal-remote':
        ensure => installed,
      }

      file { '/etc/systemd/journal-upload.conf':
        ensure  => file,
        owner   => 'root',
        group   => 'root',
        mode    => '0644',
        content => epp('homelab/journal-upload.conf.epp', {
          'ingest_url' => "${ingest_url}/insert/journald",
        }),
        require => Package['systemd-journal-remote'],
        notify  => Service['systemd-journal-upload'],
      }

      file { '/etc/systemd/system/systemd-journal-upload.service.d':
        ensure  => directory,
        owner   => 'root',
        group   => 'root',
        mode    => '0755',
        require => Package['systemd-journal-remote'],
      }

      file { '/etc/systemd/system/systemd-journal-upload.service.d/homelab.conf':
        ensure  => file,
        owner   => 'root',
        group   => 'root',
        mode    => '0644',
        content => "# Managed by Puppet (homelab::victorialogs)\n[Unit]\nAfter=victorialogs.service\nWants=victorialogs.service\n\n[Service]\nRestart=always\nRestartSec=5s\n",
        require => File['/etc/systemd/system/systemd-journal-upload.service.d'],
        notify  => [
          Homelab::Systemd_reload['victorialogs'],
          Service['systemd-journal-upload'],
        ],
      }

      service { 'systemd-journal-upload':
        ensure  => running,
        enable  => true,
        require => [
          Service['victorialogs'],
          File['/etc/systemd/journal-upload.conf'],
          File['/etc/systemd/system/systemd-journal-upload.service.d/homelab.conf'],
          Homelab::Systemd_reload['victorialogs'],
        ],
      }
    } else {
      service { 'systemd-journal-upload':
        ensure => stopped,
        enable => false,
      }
    }

    # -------------------------------------------------------------------------
    # 2. Docker container logs -> VictoriaLogs (lightweight stdlib shipper)
    # -------------------------------------------------------------------------
    if $enable_docker_logs {
      file { $docker_state:
        ensure => directory,
        owner  => 'root',
        group  => 'root',
        mode   => '0750',
      }

      file { $docker_shipper:
        ensure  => file,
        owner   => 'root',
        group   => 'root',
        mode    => '0750',
        content => epp('homelab/docker-logs-shipper.py.epp', {
          'vl_url'        => $ingest_url,
          'state_file'    => "${docker_state}/state.json",
          'poll_interval' => $docker_poll_interval,
          'exclude_list'  => $docker_exclude_containers.join(','),
        }),
        require => File[$docker_state],
        notify  => Service['homelab-docker-logs'],
      }

      file { '/etc/systemd/system/homelab-docker-logs.service':
        ensure  => file,
        owner   => 'root',
        group   => 'root',
        mode    => '0644',
        content => epp('homelab/docker-logs-shipper.service.epp', {
          'shipper_bin' => $docker_shipper,
          'state_dir'   => $docker_state,
        }),
        require => File[$docker_shipper],
        notify  => [
          Homelab::Systemd_reload['victorialogs'],
          Service['homelab-docker-logs'],
        ],
      }

      service { 'homelab-docker-logs':
        ensure  => running,
        enable  => true,
        require => [
          Service['victorialogs'],
          File['/etc/systemd/system/homelab-docker-logs.service'],
          Homelab::Systemd_reload['victorialogs'],
        ],
      }
    } else {
      service { 'homelab-docker-logs':
        ensure => stopped,
        enable => false,
      }
    }

    # -------------------------------------------------------------------------
    # 3. Hubitat live logsocket -> VictoriaLogs (pure-Python RFC 6455 WS client)
    # -------------------------------------------------------------------------
    file { $hubitat_shipper:
      ensure  => file,
      owner   => 'root',
      group   => 'root',
      mode    => '0750',
      content => epp('homelab/hubitat-logs-shipper.py.epp', {
        'vl_url'      => $ingest_url,
        'config_file' => $hubitat_cfg,
        'timezone'    => $homelab::timezone,
      }),
    }

    file { '/etc/systemd/system/hubitat2logs@.service':
      ensure  => file,
      owner   => 'root',
      group   => 'root',
      mode    => '0644',
      content => epp('homelab/hubitat-logs-shipper.service.epp', {
        'shipper_bin' => $hubitat_shipper,
      }),
      require => File[$hubitat_shipper],
      notify  => Homelab::Systemd_reload['victorialogs'],
    }

    if $enable_hubitat_logs and $enabled_hubitat_logs.length > 0 {
      file { $hubitat_cfg:
        ensure    => file,
        owner     => 'root',
        group     => 'root',
        mode      => '0600',
        show_diff => false,
        content   => template('homelab/hubitat-logs.json.erb'),
        require   => File['/etc/homelab'],
      }

      $enabled_hubitat_logs.each |$hub_name, $_cfg| {
        service { "hubitat2logs@${hub_name}":
          ensure    => running,
          enable    => true,
          require   => [
            Service['victorialogs'],
            File[$hubitat_cfg],
            File['/etc/systemd/system/hubitat2logs@.service'],
            Homelab::Systemd_reload['victorialogs'],
          ],
          subscribe => [
            File[$hubitat_shipper],
            File[$hubitat_cfg],
            File['/etc/systemd/system/hubitat2logs@.service'],
          ],
        }
      }
    }

    $all_known_hubs.each |$hub_name| {
      if !$enable_hubitat_logs or !($hub_name in $enabled_hubitat_logs) {
        service { "hubitat2logs@${hub_name}":
          ensure => stopped,
          enable => false,
        }
      }
    }
    # -------------------------------------------------------------------------
    # 4. LAN UDP syslog filter/normalizer -> VictoriaLogs (optional)
    # -------------------------------------------------------------------------
    if $syslog_relay_active {
      file { $syslog_relay:
        ensure  => file,
        owner   => 'root',
        group   => 'victorialogs',
        mode    => '0750',
        content => epp('homelab/syslog-relay.py.epp', {
          'listen_addr'  => $syslog_bind_addr,
          'listen_port'  => $syslog_port,
          'forward_addr' => '127.0.0.1',
          'forward_port' => $syslog_internal_port,
        }),
        require => Group['victorialogs'],
        notify  => Service['homelab-syslog-relay'],
      }

      file { '/etc/systemd/system/homelab-syslog-relay.service':
        ensure  => file,
        owner   => 'root',
        group   => 'root',
        mode    => '0644',
        content => epp('homelab/syslog-relay.service.epp', {
          'relay_bin' => $syslog_relay,
        }),
        require => File[$syslog_relay],
        notify  => [
          Homelab::Systemd_reload['victorialogs'],
          Service['homelab-syslog-relay'],
        ],
      }

      service { 'homelab-syslog-relay':
        ensure  => running,
        enable  => true,
        require => [
          Service['victorialogs'],
          File['/etc/systemd/system/homelab-syslog-relay.service'],
          Homelab::Systemd_reload['victorialogs'],
        ],
      }
    } else {
      service { 'homelab-syslog-relay':
        ensure => stopped,
        enable => false,
      }
    }

    # -------------------------------------------------------------------------
    # 5. Periodic VictoriaLogs anomaly & volume stats -> node_exporter textfile
    # -------------------------------------------------------------------------
    if $enable_anomaly_stats {
      file { $log_stats_bin:
        ensure  => file,
        owner   => 'root',
        group   => 'root',
        mode    => '0755',
        content => epp('homelab/log-stats.py.epp', {
          'query_url'          => $ingest_url,
          'textfile_path'      => $log_stats_prom,
          'emitter_floor'      => $anomaly_emitter_floor,
          'signature_min_hits' => $anomaly_signature_min_hits,
        }),
      }

      homelab::job { 'log-stats':
        enabled               => true,
        unit_name             => 'homelab-log-stats',
        description           => 'Export VictoriaLogs rolling volume, error bursts, and new error signatures',
        managed_by            => 'homelab::victorialogs',
        source                => { 'type' => 'local', 'path' => $log_stats_bin },
        interval              => $anomaly_stats_interval,
        on_boot_sec           => '3min',
        randomized_delay_sec  => '30s',
        timeout_sec           => 120,
        protect_home          => true,
        protect_system_strict => true,
        read_write_paths      => [$textfile_dir],
        after_units           => ['victorialogs.service', 'prometheus-node-exporter.service'],
        wants_units           => ['victorialogs.service'],
        extra_require         => [
          File[$log_stats_bin],
          Service['victorialogs'],
        ],
      }
    } else {
      homelab::job { 'log-stats':
        enabled    => false,
        unit_name  => 'homelab-log-stats',
        managed_by => 'homelab::victorialogs',
      }
    }
  } else {
    homelab::job { 'log-stats':
      enabled    => false,
      unit_name  => 'homelab-log-stats',
      managed_by => 'homelab::victorialogs',
    }

    service { [
      'victorialogs',
      'victorialogs-update.timer',
      'systemd-journal-upload',
      'homelab-docker-logs',
      'homelab-syslog-relay',
    ]:
      ensure => stopped,
      enable => false,
    }

    $all_known_hubs.each |$hub_name| {
      service { "hubitat2logs@${hub_name}":
        ensure => stopped,
        enable => false,
      }
    }
  }
}
