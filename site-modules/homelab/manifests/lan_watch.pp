# Periodic LAN ARP scanner that detects unknown MAC addresses joining the
# local network, emails an alert via Gmail SMTP (reusing homelab::update_alerts
# credentials), and exports online/known device counts to node_exporter's
# textfile collector for VictoriaMetrics + Grafana.
class homelab::lan_watch (
  Boolean $enabled                         = false,
  String[1] $interval                      = '5min',
  Optional[String[1]] $interface           = undef,
  Boolean $ignore_randomized_macs          = false,
  Boolean $email_baseline                  = true,
  Hash[String[1], String[1]] $known_devices = {},
  Array[String[1]] $ignore_macs            = [],
) {
  $config_dir    = '/etc/homelab'
  $config_file   = "${config_dir}/lan-watch.json"
  $state_dir     = '/var/lib/homelab-lan-watch'
  $state_file    = "${state_dir}/known_devices.json"
  $textfile_dir     = '/var/lib/prometheus/node-exporter'
  $textfile_path    = "${textfile_dir}/lan_devices.prom"
  $watch_bin        = '/usr/local/sbin/homelab-lan-watch'
  homelab::systemd_reload { 'lan_watch': }
  $alertmanager_url = $homelab::alertmanager::enabled ? {
    true    => "http://127.0.0.1:${homelab::alertmanager::port}",
    default => undef,
  }
  $router_leases_file = ($homelab::router::enabled and $homelab::router::enable_lan_watch_leases) ? {
    true    => $homelab::router::leases_cache,
    default => undef,
  }

  if $enabled {
    package { 'arp-scan':
      ensure => installed,
    }
  }

  file { $state_dir:
    ensure => directory,
    owner  => 'root',
    group  => 'root',
    mode   => '0750',
  }

  file { $config_file:
    ensure  => file,
    owner   => 'root',
    group   => 'root',
    mode    => '0640',
    content => template('homelab/lan-watch.json.erb'),
    require => File[$config_dir],
  }

  file { $watch_bin:
    ensure  => file,
    owner   => 'root',
    group   => 'root',
    mode    => '0750',
    content => epp('homelab/lan-watch.py.epp', {
      'config_file'   => $config_file,
      'state_file'    => $state_file,
      'textfile_path' => $textfile_path,
    }),
  }

  file { '/etc/systemd/system/homelab-lan-watch.service':
    ensure  => file,
    owner   => 'root',
    group   => 'root',
    mode    => '0644',
    content => epp('homelab/lan-watch.service.epp', {
      'watch_bin'    => $watch_bin,
      'state_dir'    => $state_dir,
      'textfile_dir' => $textfile_dir,
    }),
    require => [
      File[$watch_bin],
      File[$config_file],
      File[$state_dir],
    ],
    notify  => Homelab::Systemd_reload['lan_watch'],
  }

  file { '/etc/systemd/system/homelab-lan-watch.timer':
    ensure  => file,
    owner   => 'root',
    group   => 'root',
    mode    => '0644',
    content => epp('homelab/generic.timer.epp', {
      'description'          => 'Periodic LAN new-device ARP scan timer',
      'managed_by'           => 'homelab::lan_watch',
      'on_boot_sec'          => '2min',
      'interval'             => $interval,
      'randomized_delay_sec' => '15s',
      'persistent'           => false,
    }),
    require => File['/etc/systemd/system/homelab-lan-watch.service'],
    notify  => [
      Homelab::Systemd_reload['lan_watch'],
      Service['homelab-lan-watch.timer'],
    ],
  }

  $timer_require = $enabled ? {
    true    => [
      Package['arp-scan'],
      File['/etc/systemd/system/homelab-lan-watch.service'],
      File['/etc/systemd/system/homelab-lan-watch.timer'],
      Homelab::Systemd_reload['lan_watch'],
    ],
    default => [
      File['/etc/systemd/system/homelab-lan-watch.service'],
      File['/etc/systemd/system/homelab-lan-watch.timer'],
      Homelab::Systemd_reload['lan_watch'],
    ],
  }

  service { 'homelab-lan-watch.timer':
    ensure  => $enabled ? { true => running, default => stopped },
    enable  => $enabled,
    require => $timer_require,
  }
}
