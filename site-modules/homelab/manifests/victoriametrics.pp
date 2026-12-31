# Manages single-node VictoriaMetrics bare metal as a hardened systemd service
# (replaces Prometheus + InfluxDB). Downloads the pinned official static binary
# from GitHub Releases with SHA-256 verification and keeps the previous binary
# for rollback. Newer releases are reported by homelab::update_alerts.
class homelab::victoriametrics (
  String[1] $version                 = 'v1.159.0',
  String[1] $bind_addr               = '127.0.0.1',
  Integer[1, 65535] $port            = 8428,
  String[1] $local_host              = 'vm',
  String[1] $retention_period        = '1y',
  String[1] $data_dir                = '/var/lib/victoriametrics',
  String[1] $scrape_interval         = '30s',
  Boolean $influx_skip_single_field  = false,
  Boolean $auto_update               = true,
  String[1] $auto_update_schedule    = 'Sun *-*-* 03:00:00',
  Array[Hash] $extra_scrape_configs  = [],
  Array[String[1]] $allowed_cidrs    = [],
) {
  $arch          = $facts['os']['architecture']
  $config_dir    = '/etc/victoriametrics'
  $scrape_file   = "${config_dir}/scrape.yml"
  $admin_env     = "${config_dir}/admin.env"
  $listen_addr   = "${bind_addr}:${port}"
  $active_bin    = '/usr/local/bin/victoria-metrics-prod'
  $versioned_bin = "/usr/local/bin/victoria-metrics-prod-${version}"
  $update_script = '/usr/local/sbin/victoriametrics-update'
  homelab::systemd_reload { 'victoriametrics': }

  group { 'victoriametrics':
    ensure => present,
    system => true,
  }

  user { 'victoriametrics':
    ensure     => present,
    system     => true,
    gid        => 'victoriametrics',
    home       => $data_dir,
    shell      => '/usr/sbin/nologin',
    managehome => false,
    require    => Group['victoriametrics'],
  }

  file { $config_dir:
    ensure => directory,
    owner  => 'root',
    group  => 'victoriametrics',
    mode   => '0750',
  }

  file { $data_dir:
    ensure  => directory,
    owner   => 'victoriametrics',
    group   => 'victoriametrics',
    mode    => '0750',
    require => User['victoriametrics'],
  }

  file { $update_script:
    ensure  => file,
    owner   => 'root',
    group   => 'root',
    mode    => '0750',
    content => epp('homelab/victoriametrics-update.sh.epp', {
      'arch'       => $arch,
      'active_bin' => $active_bin,
    }),
  }

  # When auto_update is false, enforce the exact pinned $version; when true,
  # only bootstrap the binary if missing so Puppet does not downgrade newer
  # releases installed by victoriametrics-update.timer.
  $install_unless = $auto_update ? {
    true    => "/usr/bin/test -x ${active_bin}",
    default => "/usr/bin/test \"\$(readlink -f ${active_bin} 2>/dev/null)\" = \"${versioned_bin}\"",
  }

  exec { "victoriametrics_install_${version}":
    command  => "${update_script} ${version}",
    unless   => $install_unless,
    provider => 'shell',
    require  => File[$update_script],
  }

  $scrypted_http_targets = $homelab::scrypted::enabled ? {
    true    => ["http://127.0.0.1:${homelab::scrypted::http_port}"],
    default => [],
  }
  $homebox_http_targets = $homelab::homebox::enabled ? {
    true    => ["http://127.0.0.1:${homelab::homebox::port}/api/v1/status"],
    default => [],
  }
  $wallos_http_targets = $homelab::wallos::enabled ? {
    true    => ["http://127.0.0.1:${homelab::wallos::port}/health.php"],
    default => [],
  }
  $speedtest_http_targets = $homelab::lan_speedtest::enabled ? {
    true    => ["http://127.0.0.1:${homelab::lan_speedtest::port}"],
    default => [],
  }
  $vl_enabled = lookup('homelab::victorialogs::enabled', Boolean, 'first', true)
  $vl_port    = lookup('homelab::victorialogs::port', Integer[1, 65535], 'first', 9428)
  $am_enabled = lookup('homelab::alertmanager::enabled', Boolean, 'first', true)
  $am_port    = lookup('homelab::alertmanager::port', Integer[1, 65535], 'first', 9093)
  $vl_http_targets = $vl_enabled ? {
    true    => ["http://127.0.0.1:${vl_port}/health"],
    default => [],
  }
  $nextcloud_http_targets = $homelab::nextcloud::enabled ? {
    true    => ["http://127.0.0.1:${homelab::nextcloud::port}/status.php"],
    default => [],
  }
  $all_blackbox_http_targets = unique($homelab::monitoring::http_targets + $scrypted_http_targets + $homebox_http_targets + $wallos_http_targets + $speedtest_http_targets + $vl_http_targets + $nextcloud_http_targets)

  $dns_enabled      = lookup('homelab::dns::enabled', Boolean, 'first', true)
  $dns_port         = lookup('homelab::dns::dns_port', Integer[1, 65535], 'first', 53)
  $dns_unbound_port = lookup('homelab::dns::unbound_port', Integer[1, 65535], 'first', 5335)

  file { $scrape_file:
    ensure  => file,
    owner   => 'root',
    group   => 'victoriametrics',
    mode    => '0640',
    content => epp('homelab/victoriametrics-scrape.yml.epp', {
      'scrape_interval'          => $scrape_interval,
      'vm_port'                  => $port,
      'vl_enabled'               => $vl_enabled,
      'vl_port'                  => $vl_port,
      'am_enabled'               => $am_enabled,
      'am_port'                  => $am_port,
      'hubitat_instances'        => $homelab::hubitat2prom::active ? { true => $homelab::hubitat2prom::instances, default => {} },
      'node_exporter_enabled'    => $homelab::monitoring::enabled and $homelab::monitoring::enable_node_exporter,
      'node_exporter_port'       => $homelab::monitoring::node_exporter_port,
      'blackbox_enabled'         => $homelab::monitoring::enabled and $homelab::monitoring::enable_blackbox_exporter,
      'blackbox_port'            => $homelab::monitoring::blackbox_exporter_port,
      'blackbox_icmp_targets'         => $homelab::monitoring::icmp_targets,
      'blackbox_icmp_warning_targets' => $homelab::monitoring::icmp_warning_targets,
      'blackbox_http_targets'         => $all_blackbox_http_targets,
      'dns_enabled'              => $dns_enabled,
      'dns_port'                 => $dns_port,
      'dns_unbound_port'         => $dns_unbound_port,
      'extra_scrape_configs'     => $extra_scrape_configs,
    }),
    require => File[$config_dir],
    notify  => Exec['victoriametrics_reload_scrape'],
  }

  # Generate a host-local random auth key protecting destructive admin HTTP
  # endpoints (/api/v1/admin/tsdb/delete_series, /-/reload) on LAN/OpenVPN.
  exec { 'victoriametrics_generate_admin_key':
    command  => "umask 027 && printf 'VM_ADMIN_KEY=%s\\n' \"\$(/usr/bin/openssl rand -hex 24)\" > ${admin_env} && /usr/bin/chown root:victoriametrics ${admin_env} && /usr/bin/chmod 0640 ${admin_env}",
    creates  => $admin_env,
    provider => 'shell',
    require  => [
      File[$config_dir],
      Group['victoriametrics'],
    ],
  }

  file { '/etc/systemd/system/victoriametrics.service':
    ensure  => file,
    owner   => 'root',
    group   => 'root',
    mode    => '0644',
    content => epp('homelab/victoriametrics.service.epp', {
      'active_bin'               => $active_bin,
      'data_dir'                 => $data_dir,
      'listen_addr'              => $listen_addr,
      'retention_period'         => $retention_period,
      'scrape_file'              => $scrape_file,
      'admin_env'                => $admin_env,
      'influx_skip_single_field' => $influx_skip_single_field,
    }),
    require => [
      User['victoriametrics'],
      Exec["victoriametrics_install_${version}"],
      Exec['victoriametrics_generate_admin_key'],
      File[$data_dir],
      File[$scrape_file],
    ],
    notify  => [
      Homelab::Systemd_reload['victoriametrics'],
      Service['victoriametrics'],
    ],
  }

  service { 'victoriametrics':
    ensure  => running,
    enable  => true,
    require => [
      File['/etc/systemd/system/victoriametrics.service'],
      Homelab::Systemd_reload['victoriametrics'],
    ],
  }

  exec { 'victoriametrics_reload_scrape':
    command     => '/usr/bin/systemctl reload victoriametrics',
    refreshonly => true,
    require     => Service['victoriametrics'],
  }

  # Optional scheduled VictoriaMetrics auto-updates (disabled by default;
  # enable via homelab::victoriametrics::auto_update: true).
  file { '/etc/systemd/system/victoriametrics-update.service':
    ensure  => file,
    owner   => 'root',
    group   => 'root',
    mode    => '0644',
    content => epp('homelab/victoriametrics-update.service.epp', {
      'update_script' => $update_script,
    }),
    require => File[$update_script],
    notify  => Homelab::Systemd_reload['victoriametrics'],
  }

  file { '/etc/systemd/system/victoriametrics-update.timer':
    ensure  => file,
    owner   => 'root',
    group   => 'root',
    mode    => '0644',
    content => epp('homelab/generic.timer.epp', {
      'description'          => 'Scheduled VictoriaMetrics release update timer',
      'managed_by'           => 'homelab::victoriametrics',
      'schedule'             => $auto_update_schedule,
      'randomized_delay_sec' => '15min',
      'persistent'           => true,
    }),
    require => File['/etc/systemd/system/victoriametrics-update.service'],
    notify  => [
      Homelab::Systemd_reload['victoriametrics'],
      Service['victoriametrics-update.timer'],
    ],
  }

  service { 'victoriametrics-update.timer':
    ensure  => $auto_update ? { true => running, default => stopped },
    enable  => $auto_update,
    require => [
      File['/etc/systemd/system/victoriametrics-update.service'],
      File['/etc/systemd/system/victoriametrics-update.timer'],
      Homelab::Systemd_reload['victoriametrics'],
    ],
  }

  homelab::firewall_rule { 'victoriametrics':
    port          => $port,
    allowed_cidrs => $allowed_cidrs,
    comment       => 'VictoriaMetrics',
  }
}
