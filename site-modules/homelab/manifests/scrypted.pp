# Manages Scrypted (Apple HomeKit Secure Video bridge for RTSP/ONVIF cameras)
# as a hardened Docker Compose container.
#
# Uses host networking so Apple HomeKit mDNS/Bonjour discovery and dynamic HAP
# ports work natively on the LAN (protected by UFW's default-deny policy, which
# permits only the local LAN CIDR and optional allowed_cidrs).
#
# Toggling homelab::scrypted::enabled to false cleanly stops and removes the
# container, removes its Docker image, disables its auto-update timer, and
# removes its Caddy route, split-DNS rewrite, portal card, blackbox probe, and
# nightly backup hook — reclaiming 100% of RAM, CPU, and image disk space while
# preserving /var/lib/scrypted config & HomeKit pairings on disk.
class homelab::scrypted (
  Boolean $enabled                  = false,
  String[1] $image                  = 'ghcr.io/koush/scrypted:latest',
  String[1] $container_name         = 'scrypted',
  String[1] $data_dir               = '/var/lib/scrypted',
  Integer[1, 65535] $http_port      = 11080,
  Integer[1, 65535] $https_port     = 10443,
  String[1] $local_host             = 'scrypted',
  String[1] $memory_limit           = '1g',
  Boolean $enable_hwaccel           = false,
  Boolean $auto_update              = false,
  String[1] $auto_update_schedule   = 'Sun *-*-* 03:45:00',
  Array[String[1]] $allowed_cidrs   = [],
) {
  $compose_dir  = "${homelab::base_dir}/scrypted"
  $compose_file = "${compose_dir}/compose.yml"
  homelab::systemd_reload { 'scrypted': }

  if $enabled {
    file { [$compose_dir, $data_dir]:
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
      content => epp('homelab/scrypted-compose.yml.epp', {
        'image'          => $image,
        'container_name' => $container_name,
        'data_dir'       => $data_dir,
        'timezone'       => $homelab::timezone,
        'memory_limit'   => $memory_limit,
        'enable_hwaccel' => $enable_hwaccel,
      }),
      require => File[$compose_dir, $data_dir],
      notify  => Exec['scrypted_compose_up'],
    }

    exec { 'scrypted_compose_up':
      command     => "/usr/bin/docker compose -f ${compose_file} up -d --remove-orphans",
      refreshonly => true,
      timeout     => 900,
      require     => [
        File[$compose_file],
        File[$data_dir],
      ],
    }

    exec { 'scrypted_ensure_running':
      command  => "/usr/bin/docker compose -f ${compose_file} up -d",
      unless   => "/usr/bin/docker ps --filter 'name=^/${container_name}$' --filter 'status=running' --format '{{.Names}}' | /usr/bin/grep -qx '${container_name}'",
      provider => 'shell',
      timeout  => 900,
      require  => [
        File[$compose_file],
        File[$data_dir],
        Exec['scrypted_compose_up'],
      ],
    }

    homelab::firewall_rule { 'scrypted_http':
      port          => $http_port,
      allowed_cidrs => $allowed_cidrs,
      comment       => 'Scrypted HTTP UI',
    }

    homelab::firewall_rule { 'scrypted_https':
      port          => $https_port,
      allowed_cidrs => $allowed_cidrs,
      comment       => 'Scrypted HTTPS UI',
    }
  } else {
    exec { 'scrypted_compose_down':
      command  => "if [ -f '${compose_file}' ]; then /usr/bin/docker compose -f '${compose_file}' down --remove-orphans --rmi all || true; fi; /usr/bin/docker rm -f '${container_name}' >/dev/null 2>&1 || true; /usr/bin/docker image rm -f '${image}' >/dev/null 2>&1 || true",
      onlyif   => "/usr/bin/docker ps -a --filter 'name=^/${container_name}$' --format '{{.Names}}' | /usr/bin/grep -qx '${container_name}' || /usr/bin/docker image inspect '${image}' >/dev/null 2>&1",
      provider => 'shell',
      timeout  => 300,
    }

    file { $compose_file:
      ensure  => absent,
      require => Exec['scrypted_compose_down'],
    }
  }

  # Optional scheduled container auto-updates (disabled by default and always
  # stopped/disabled when homelab::scrypted::enabled is false).
  $timer_active = $enabled and $auto_update

  file { '/etc/systemd/system/scrypted-update.service':
    ensure  => file,
    owner   => 'root',
    group   => 'root',
    mode    => '0644',
    content => epp('homelab/docker-compose-update.service.epp', {
      'service_label' => 'Scrypted',
      'compose_file'  => $compose_file,
    }),
    notify  => Homelab::Systemd_reload['scrypted'],
  }

  file { '/etc/systemd/system/scrypted-update.timer':
    ensure  => file,
    owner   => 'root',
    group   => 'root',
    mode    => '0644',
    content => epp('homelab/generic.timer.epp', {
      'description'          => 'Weekly Scrypted container update timer',
      'managed_by'           => 'homelab::scrypted',
      'schedule'             => $auto_update_schedule,
      'randomized_delay_sec' => '10m',
      'persistent'           => true,
    }),
    require => File['/etc/systemd/system/scrypted-update.service'],
    notify  => [
      Homelab::Systemd_reload['scrypted'],
      Service['scrypted-update.timer'],
    ],
  }

  service { 'scrypted-update.timer':
    ensure  => $timer_active ? { true => running, default => stopped },
    enable  => $timer_active,
    require => [
      File['/etc/systemd/system/scrypted-update.service'],
      File['/etc/systemd/system/scrypted-update.timer'],
      Homelab::Systemd_reload['scrypted'],
    ],
  }
}
