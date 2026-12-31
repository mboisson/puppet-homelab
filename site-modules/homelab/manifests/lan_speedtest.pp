# Manages OpenSpeedTest (stateless HTML5/Nginx LAN & Wi-Fi speed test) as a
# hardened Docker Compose container bound strictly to 127.0.0.1 and exposed on
# LAN via Caddy at http://<local_host>.<homelab::local_domain> (default
# http://speed.home.arpa) with unbuffered streaming (flush_interval -1).
#
# Unlike homelab-speedtest.timer (which tests WAN ISP bandwidth to Cloudflare),
# this measures local Wi-Fi and Ethernet throughput between any phone/laptop
# and the mini PC. Stateless (~15 MB RAM idle, no database to back up).
#
# Toggling homelab::lan_speedtest::enabled to false stops & removes the
# container and its Docker image, disables its update timer, and removes its
# Caddy vhost, split-DNS rewrite, portal card, blackbox probe, and update check.
class homelab::lan_speedtest (
  Boolean $enabled                  = false,
  String[1] $image                  = 'openspeedtest/latest',
  String[1] $container_name         = 'openspeedtest',
  Integer[1, 65535] $port           = 3001,
  String[1] $local_host             = 'speed',
  String[1] $memory_limit           = '128m',
  Boolean $auto_update              = true,
  String[1] $auto_update_schedule   = 'Sun *-*-* 04:30:00',
) {
  $compose_dir  = "${homelab::base_dir}/lan-speedtest"
  $compose_file = "${compose_dir}/compose.yml"
  homelab::systemd_reload { 'lan_speedtest': }

  if $enabled {
    file { $compose_dir:
      ensure => directory,
      owner  => 'root',
      group  => 'root',
      mode   => '0750',
    }

    file { $compose_file:
      ensure  => file,
      owner   => 'root',
      group   => 'root',
      mode    => '0644',
      content => epp('homelab/lan-speedtest-compose.yml.epp', {
        'image'          => $image,
        'container_name' => $container_name,
        'port'           => $port,
        'timezone'       => $homelab::timezone,
        'memory_limit'   => $memory_limit,
      }),
      require => File[$compose_dir],
      notify  => Exec['lan_speedtest_compose_up'],
    }

    exec { 'lan_speedtest_compose_up':
      command     => "/usr/bin/docker compose -f ${compose_file} up -d --remove-orphans",
      refreshonly => true,
      timeout     => 600,
      require     => File[$compose_file],
    }

    exec { 'lan_speedtest_ensure_running':
      command  => "/usr/bin/docker compose -f ${compose_file} up -d",
      unless   => "/usr/bin/docker ps --filter 'name=^/${container_name}$' --filter 'status=running' --format '{{.Names}}' | /usr/bin/grep -qx '${container_name}'",
      provider => 'shell',
      timeout  => 600,
      require  => [
        File[$compose_file],
        Exec['lan_speedtest_compose_up'],
      ],
    }
  } else {
    exec { 'lan_speedtest_compose_down':
      command  => "if [ -f '${compose_file}' ]; then /usr/bin/docker compose -f '${compose_file}' down --remove-orphans --rmi all || true; fi; /usr/bin/docker rm -f '${container_name}' >/dev/null 2>&1 || true; /usr/bin/docker image rm -f '${image}' >/dev/null 2>&1 || true",
      onlyif   => "/usr/bin/docker ps -a --filter 'name=^/${container_name}$' --format '{{.Names}}' | /usr/bin/grep -qx '${container_name}' || /usr/bin/docker image inspect '${image}' >/dev/null 2>&1",
      provider => 'shell',
      timeout  => 300,
    }

    file { $compose_file:
      ensure  => absent,
      require => Exec['lan_speedtest_compose_down'],
    }
  }

  $timer_active = $enabled and $auto_update

  file { '/etc/systemd/system/lan-speedtest-update.service':
    ensure  => file,
    owner   => 'root',
    group   => 'root',
    mode    => '0644',
    content => epp('homelab/docker-compose-update.service.epp', {
      'service_label' => 'LAN Speedtest (OpenSpeedTest)',
      'compose_file'  => $compose_file,
    }),
    notify  => Homelab::Systemd_reload['lan_speedtest'],
  }

  file { '/etc/systemd/system/lan-speedtest-update.timer':
    ensure  => file,
    owner   => 'root',
    group   => 'root',
    mode    => '0644',
    content => epp('homelab/generic.timer.epp', {
      'description'          => 'Weekly LAN Speedtest (OpenSpeedTest) container update timer',
      'managed_by'           => 'homelab::lan_speedtest',
      'schedule'             => $auto_update_schedule,
      'randomized_delay_sec' => '10m',
      'persistent'           => true,
    }),
    require => File['/etc/systemd/system/lan-speedtest-update.service'],
    notify  => [
      Homelab::Systemd_reload['lan_speedtest'],
      Service['lan-speedtest-update.timer'],
    ],
  }

  service { 'lan-speedtest-update.timer':
    ensure  => $timer_active ? { true => running, default => stopped },
    enable  => $timer_active,
    require => [
      File['/etc/systemd/system/lan-speedtest-update.service'],
      File['/etc/systemd/system/lan-speedtest-update.timer'],
      Homelab::Systemd_reload['lan_speedtest'],
    ],
  }
}
