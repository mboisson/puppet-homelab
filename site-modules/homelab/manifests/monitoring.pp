# Installs bare-metal prometheus-node-exporter (host CPU temps, RAM, NVMe I/O,
# filesystems, systemd units) and prometheus-blackbox-exporter (ICMP, HTTP, and
# DNS probes) from Ubuntu APT, bound strictly to 127.0.0.1 for VictoriaMetrics.
class homelab::monitoring (
  Boolean $enabled                         = true,
  Boolean $enable_node_exporter            = true,
  Integer[1, 65535] $node_exporter_port    = 9100,
  Boolean $enable_blackbox_exporter        = true,
  Integer[1, 65535] $blackbox_exporter_port = 9115,
  Enum['debug', 'info', 'warn', 'error'] $blackbox_exporter_log_level = 'warn',
  String[1] $dns_recursive_query           = 'one.one.one.one',
  Array[String[1]] $icmp_targets           = [],
  Array[String[1]] $icmp_warning_targets   = [],
  Array[String[1]] $http_targets           = [],
  Optional[String[1]] $heartbeat_url       = undef,
  String[1] $heartbeat_interval            = '5min',
  Boolean $enable_speedtest                = false,
  String[1] $speedtest_schedule            = '*-*-* 00/6:15:00',
  Integer[5, 200] $speedtest_download_mb   = 25,
  Integer[2, 100] $speedtest_upload_mb     = 10,
  Integer[3, 30] $speedtest_latency_probes = 10,
  Boolean $enable_docker_stats             = true,
  String[1] $docker_stats_interval         = '1min',
  Boolean $enable_smart_stats              = true,
  String[1] $smart_stats_interval          = '15min',
) {
  homelab::systemd_reload { 'monitoring': }
  if $enabled and $enable_node_exporter {
    package { 'prometheus-node-exporter':
      ensure => installed,
    }

    file { '/var/lib/prometheus/node-exporter':
      ensure  => directory,
      owner   => 'prometheus',
      group   => 'prometheus',
      mode    => '0775',
      require => Package['prometheus-node-exporter'],
    }

    file { '/etc/default/prometheus-node-exporter':
      ensure  => file,
      owner   => 'root',
      group   => 'root',
      mode    => '0644',
      content => "# Managed by Puppet (homelab::monitoring)\nARGS=\"--web.listen-address=127.0.0.1:${node_exporter_port} --collector.systemd --collector.textfile.directory=/var/lib/prometheus/node-exporter\"\n",
      require => Package['prometheus-node-exporter'],
      notify  => Service['prometheus-node-exporter'],
    }

    file { '/etc/systemd/system/prometheus-node-exporter.service.d':
      ensure => directory,
      owner  => 'root',
      group  => 'root',
      mode   => '0755',
    }

    file { '/etc/systemd/system/prometheus-node-exporter.service.d/homelab.conf':
      ensure  => file,
      owner   => 'root',
      group   => 'root',
      mode    => '0644',
      content => epp('homelab/node-exporter-override.conf.epp'),
      require => [
        Package['prometheus-node-exporter'],
        File['/etc/systemd/system/prometheus-node-exporter.service.d'],
      ],
      notify  => [
        Homelab::Systemd_reload['monitoring'],
        Service['prometheus-node-exporter'],
      ],
    }

    service { 'prometheus-node-exporter':
      ensure  => running,
      enable  => true,
      require => [
        Package['prometheus-node-exporter'],
        File['/var/lib/prometheus/node-exporter'],
        File['/etc/default/prometheus-node-exporter'],
        File['/etc/systemd/system/prometheus-node-exporter.service.d/homelab.conf'],
        Homelab::Systemd_reload['monitoring'],
      ],
    }
  }

  if $enabled and $enable_blackbox_exporter {
    package { 'prometheus-blackbox-exporter':
      ensure => installed,
    }

    $portal_local_host = lookup('homelab::portal::local_host', String[1], 'first', 'home')

    file { '/etc/prometheus/blackbox.yml':
      ensure  => file,
      owner   => 'root',
      group   => 'prometheus',
      mode    => '0640',
      content => epp('homelab/blackbox.yml.epp', {
        'dns_local_query'     => "${portal_local_host}.${homelab::local_domain}",
        'dns_recursive_query' => $dns_recursive_query,
      }),
      require => Package['prometheus-blackbox-exporter'],
      notify  => Service['prometheus-blackbox-exporter'],
    }

    file { '/etc/default/prometheus-blackbox-exporter':
      ensure  => file,
      owner   => 'root',
      group   => 'root',
      mode    => '0644',
      content => "# Managed by Puppet (homelab::monitoring)\nARGS=\"--web.listen-address=127.0.0.1:${blackbox_exporter_port} --config.file=/etc/prometheus/blackbox.yml --log.level=${blackbox_exporter_log_level} --log.prober=${blackbox_exporter_log_level}\"\n",
      require => Package['prometheus-blackbox-exporter'],
      notify  => Service['prometheus-blackbox-exporter'],
    }

    file { '/etc/systemd/system/prometheus-blackbox-exporter.service.d':
      ensure => directory,
      owner  => 'root',
      group  => 'root',
      mode   => '0755',
    }

    file { '/etc/systemd/system/prometheus-blackbox-exporter.service.d/homelab.conf':
      ensure  => file,
      owner   => 'root',
      group   => 'root',
      mode    => '0644',
      content => epp('homelab/blackbox-exporter-override.conf.epp'),
      require => [
        Package['prometheus-blackbox-exporter'],
        File['/etc/systemd/system/prometheus-blackbox-exporter.service.d'],
      ],
      notify  => [
        Homelab::Systemd_reload['monitoring'],
        Service['prometheus-blackbox-exporter'],
      ],
    }

    service { 'prometheus-blackbox-exporter':
      ensure  => running,
      enable  => true,
      require => [
        Package['prometheus-blackbox-exporter'],
        File['/etc/prometheus/blackbox.yml'],
        File['/etc/default/prometheus-blackbox-exporter'],
        File['/etc/systemd/system/prometheus-blackbox-exporter.service.d/homelab.conf'],
        Homelab::Systemd_reload['monitoring'],
      ],
    }
  }

  # Optional external dead-man's-switch heartbeat (e.g. Healthchecks.io).
  # Stays disabled until homelab::monitoring::heartbeat_url is set in data/secrets.eyaml.
  $heartbeat_configured = $enabled and ($heartbeat_url != undef) and ($heartbeat_url !~ /REPLACE_/)
  $heartbeat_env        = '/etc/homelab/heartbeat.env'
  $heartbeat_script     = '/usr/local/sbin/homelab-heartbeat'

  if $heartbeat_configured {
    file { $heartbeat_env:
      ensure    => file,
      owner     => 'root',
      group     => 'root',
      mode      => '0600',
      show_diff => false,
      content   => "HEARTBEAT_URL='${heartbeat_url.regsubst("'", "'\"'\"'", 'G')}'\n",
      require   => File['/etc/homelab'],
    }
  } else {
    file { $heartbeat_env:
      ensure => absent,
    }
  }

  file { $heartbeat_script:
    ensure  => file,
    owner   => 'root',
    group   => 'root',
    mode    => '0750',
    content => epp('homelab/heartbeat.sh.epp', {
      'heartbeat_env' => $heartbeat_env,
    }),
  }

  file { '/etc/systemd/system/homelab-heartbeat.service':
    ensure  => file,
    owner   => 'root',
    group   => 'root',
    mode    => '0644',
    content => epp('homelab/heartbeat.service.epp', {
      'heartbeat_script' => $heartbeat_script,
    }),
    require => File[$heartbeat_script],
    notify  => Homelab::Systemd_reload['monitoring'],
  }

  file { '/etc/systemd/system/homelab-heartbeat.timer':
    ensure  => file,
    owner   => 'root',
    group   => 'root',
    mode    => '0644',
    content => epp('homelab/generic.timer.epp', {
      'description'          => "Periodic external dead-man's-switch heartbeat timer",
      'managed_by'           => 'homelab::monitoring',
      'on_boot_sec'          => '1min',
      'interval'             => $heartbeat_interval,
      'randomized_delay_sec' => '15s',
      'persistent'           => true,
    }),
    require => File['/etc/systemd/system/homelab-heartbeat.service'],
    notify  => [
      Homelab::Systemd_reload['monitoring'],
      Service['homelab-heartbeat.timer'],
    ],
  }

  service { 'homelab-heartbeat.timer':
    ensure  => $heartbeat_configured ? { true => running, default => stopped },
    enable  => $heartbeat_configured,
    require => [
      File['/etc/systemd/system/homelab-heartbeat.service'],
      File['/etc/systemd/system/homelab-heartbeat.timer'],
      Homelab::Systemd_reload['monitoring'],
    ],
  }

  # Periodic ISP speed & latency monitor (0 MB RAM between runs; exports metrics
  # to node_exporter's textfile collector for VictoriaMetrics + Grafana).
  $speedtest_active = $enabled and $enable_node_exporter and $enable_speedtest
  $speedtest_bin    = '/usr/local/sbin/homelab-speedtest'
  $textfile_dir     = '/var/lib/prometheus/node-exporter'

  if $speedtest_active {
    file { $speedtest_bin:
      ensure  => file,
      owner   => 'root',
      group   => 'prometheus',
      mode    => '0750',
      content => epp('homelab/speedtest.py.epp', {
        'textfile_path'  => "${textfile_dir}/isp_speedtest.prom",
        'download_mb'    => $speedtest_download_mb,
        'upload_mb'      => $speedtest_upload_mb,
        'latency_probes' => $speedtest_latency_probes,
      }),
      require => Package['prometheus-node-exporter'],
    }

    file { '/etc/systemd/system/homelab-speedtest.service':
      ensure  => file,
      owner   => 'root',
      group   => 'root',
      mode    => '0644',
      content => epp('homelab/speedtest.service.epp', {
        'speedtest_bin' => $speedtest_bin,
        'textfile_dir'  => $textfile_dir,
      }),
      require => [
        File[$speedtest_bin],
        File[$textfile_dir],
      ],
      notify  => Homelab::Systemd_reload['monitoring'],
    }

    file { '/etc/systemd/system/homelab-speedtest.timer':
      ensure  => file,
      owner   => 'root',
      group   => 'root',
      mode    => '0644',
      content => epp('homelab/generic.timer.epp', {
        'description'          => 'Periodic ISP speed & latency test timer',
        'managed_by'           => 'homelab::monitoring',
        'schedule'             => $speedtest_schedule,
        'randomized_delay_sec' => '10min',
        'persistent'           => true,
      }),
      require => File['/etc/systemd/system/homelab-speedtest.service'],
      notify  => [
        Homelab::Systemd_reload['monitoring'],
        Service['homelab-speedtest.timer'],
      ],
    }

    service { 'homelab-speedtest.timer':
      ensure  => running,
      enable  => true,
      require => [
        File['/etc/systemd/system/homelab-speedtest.service'],
        File['/etc/systemd/system/homelab-speedtest.timer'],
        Homelab::Systemd_reload['monitoring'],
      ],
    }
  } else {
    service { 'homelab-speedtest.timer':
      ensure => stopped,
      enable => false,
    }
  }

  # Lightweight per-container Docker RAM & CPU exporter (0 MB idle RAM between
  # 1-minute runs; feeds the Docker Containers row in Grafana Homelab Overview).
  $docker_stats_active = $enabled and $enable_node_exporter and $enable_docker_stats
  $docker_stats_bin    = '/usr/local/sbin/homelab-docker-stats'
  $docker_stats_prom   = "${textfile_dir}/docker_containers.prom"

  if $docker_stats_active {
    file { $docker_stats_bin:
      ensure  => file,
      owner   => 'root',
      group   => 'root',
      mode    => '0750',
      content => epp('homelab/docker-stats-exporter.py.epp', {
        'textfile_path' => $docker_stats_prom,
      }),
      require => Package['prometheus-node-exporter'],
    }

    file { '/etc/systemd/system/homelab-docker-stats.service':
      ensure  => file,
      owner   => 'root',
      group   => 'root',
      mode    => '0644',
      content => epp('homelab/docker-stats-exporter.service.epp', {
        'exporter_bin' => $docker_stats_bin,
        'textfile_dir' => $textfile_dir,
      }),
      require => [
        File[$docker_stats_bin],
        File[$textfile_dir],
      ],
      notify  => Homelab::Systemd_reload['monitoring'],
    }

    file { '/etc/systemd/system/homelab-docker-stats.timer':
      ensure  => file,
      owner   => 'root',
      group   => 'root',
      mode    => '0644',
      content => epp('homelab/generic.timer.epp', {
        'description'  => 'Periodic Docker container RAM & CPU metrics export',
        'managed_by'   => 'homelab::monitoring',
        'on_boot_sec'  => '1min',
        'interval'     => $docker_stats_interval,
        'accuracy_sec' => '10s',
      }),
      require => File['/etc/systemd/system/homelab-docker-stats.service'],
      notify  => [
        Homelab::Systemd_reload['monitoring'],
        Service['homelab-docker-stats.timer'],
      ],
    }

    service { 'homelab-docker-stats.timer':
      ensure  => running,
      enable  => true,
      require => [
        File['/etc/systemd/system/homelab-docker-stats.service'],
        File['/etc/systemd/system/homelab-docker-stats.timer'],
        Homelab::Systemd_reload['monitoring'],
      ],
    }
  } else {
    service { 'homelab-docker-stats.timer':
      ensure => stopped,
      enable => false,
    }

    file { $docker_stats_prom:
      ensure => absent,
    }
  }

  # Lightweight NVMe & SATA SMART health exporter (0 MB idle RAM between runs;
  # exports wear %, spare %, temp, media errors to VictoriaMetrics & Grafana).
  $smart_stats_active = $enabled and $enable_node_exporter and $enable_smart_stats
  $smart_stats_bin    = '/usr/local/sbin/homelab-smart-stats'
  $smart_stats_prom   = "${textfile_dir}/smart_health.prom"

  if $smart_stats_active {
    file { $smart_stats_bin:
      ensure  => file,
      owner   => 'root',
      group   => 'root',
      mode    => '0750',
      content => epp('homelab/smart-stats-exporter.py.epp', {
        'textfile_path' => $smart_stats_prom,
      }),
      require => Package['prometheus-node-exporter'],
    }

    file { '/etc/systemd/system/homelab-smart-stats.service':
      ensure  => file,
      owner   => 'root',
      group   => 'root',
      mode    => '0644',
      content => epp('homelab/smart-stats-exporter.service.epp', {
        'exporter_bin' => $smart_stats_bin,
        'textfile_dir' => $textfile_dir,
      }),
      require => [
        File[$smart_stats_bin],
        File[$textfile_dir],
      ],
      notify  => Homelab::Systemd_reload['monitoring'],
    }

    file { '/etc/systemd/system/homelab-smart-stats.timer':
      ensure  => file,
      owner   => 'root',
      group   => 'root',
      mode    => '0644',
      content => epp('homelab/generic.timer.epp', {
        'description'  => 'Periodic NVMe & SATA SMART health metrics export',
        'managed_by'   => 'homelab::monitoring',
        'on_boot_sec'  => '2min',
        'interval'     => $smart_stats_interval,
        'accuracy_sec' => '1min',
      }),
      require => File['/etc/systemd/system/homelab-smart-stats.service'],
      notify  => [
        Homelab::Systemd_reload['monitoring'],
        Service['homelab-smart-stats.timer'],
      ],
    }

    service { 'homelab-smart-stats.timer':
      ensure  => running,
      enable  => true,
      require => [
        File['/etc/systemd/system/homelab-smart-stats.service'],
        File['/etc/systemd/system/homelab-smart-stats.timer'],
        Homelab::Systemd_reload['monitoring'],
      ],
    }
  } else {
    service { 'homelab-smart-stats.timer':
      ensure => stopped,
      enable => false,
    }

    file { $smart_stats_prom:
      ensure => absent,
    }
  }
}
