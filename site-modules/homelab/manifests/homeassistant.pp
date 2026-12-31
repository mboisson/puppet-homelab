# Manages two (or more) Home Assistant Docker containers via Docker Compose,
# opens per-instance firewall rules, and ensures `trusted_proxies` is configured
# in each instance's configuration.yaml so Caddy/cloudflared works cleanly.
class homelab::homeassistant (
  String[1] $image                    = 'ghcr.io/home-assistant/home-assistant:stable',
  Array[String[1]] $trusted_proxies   = ['127.0.0.1', '::1', '172.16.0.0/12'],
  Boolean $auto_update                = false,
  String[1] $auto_update_schedule     = 'Sun *-*-* 03:30:00',
  Hash[String[1], Hash] $instances    = {},
) {
  $compose_dir   = "${homelab::base_dir}/homeassistant"
  $compose_file  = "${compose_dir}/compose.yml"
  $proxy_helper  = '/usr/local/sbin/ha-ensure-trusted-proxies'
  $proxies_arg   = $trusted_proxies.reduce('') |$memo, $p| { "${memo} ${p}" }
  homelab::systemd_reload { 'homeassistant': }

  file { ['/var/lib/homeassistant', $compose_dir]:
    ensure => directory,
    owner  => 'root',
    group  => 'root',
    mode   => '0755',
  }

  file { $proxy_helper:
    ensure  => file,
    owner   => 'root',
    group   => 'root',
    mode    => '0750',
    content => epp('homelab/ha-ensure-trusted-proxies.py.epp'),
  }

  $instances.each |$name, $cfg| {
    file { $cfg['config_dir']:
      ensure  => directory,
      owner   => 'root',
      group   => 'root',
      mode    => '0755',
      require => File['/var/lib/homeassistant'],
    }
  }

  $needs_dbus_apparmor = $instances.any |$_, $cfg| { $cfg['mount_dbus'] == true }
  $apparmor_profile    = '/etc/apparmor.d/docker-homelab-ha-dbus'

  if $needs_dbus_apparmor {
    file { $apparmor_profile:
      ensure  => file,
      owner   => 'root',
      group   => 'root',
      mode    => '0644',
      content => epp('homelab/ha-apparmor-dbus.epp'),
      notify  => Exec['homelab_ha_apparmor_reload'],
    }

    exec { 'homelab_ha_apparmor_load':
      command  => "/usr/sbin/apparmor_parser -r -W ${apparmor_profile}",
      onlyif   => '/usr/bin/test -d /sys/kernel/security/apparmor && /usr/bin/test -x /usr/sbin/apparmor_parser',
      unless   => "/usr/bin/grep -q '^docker-homelab-ha-dbus ' /sys/kernel/security/apparmor/profiles",
      provider => 'shell',
      require  => File[$apparmor_profile],
    }

    exec { 'homelab_ha_apparmor_reload':
      command     => "/usr/sbin/apparmor_parser -r -W ${apparmor_profile}",
      onlyif      => '/usr/bin/test -d /sys/kernel/security/apparmor && /usr/bin/test -x /usr/sbin/apparmor_parser',
      refreshonly => true,
      provider    => 'shell',
      require     => File[$apparmor_profile],
    }
  }

  $apparmor_req = $needs_dbus_apparmor ? {
    true    => [Exec['homelab_ha_apparmor_load'], Exec['homelab_ha_apparmor_reload']],
    default => [],
  }

  file { $compose_file:
    ensure  => file,
    owner   => 'root',
    group   => 'root',
    mode    => '0644',
    content => epp('homelab/homeassistant-compose.yml.epp', {
      'image'     => $image,
      'timezone'  => $homelab::timezone,
      'instances' => $instances,
    }),
    require => File[$compose_dir],
    notify  => Exec['homeassistant_compose_up'],
  }

  $manage_docker_fw = ($homelab::hardening::enabled and $homelab::hardening::manage_firewall)
  $fw_req = $manage_docker_fw ? {
    true    => [Service['homelab-docker-firewall']],
    default => [],
  }
  $http_files = $instances.map |$_, $cfg| { File["${cfg['config_dir']}/http_homelab.yaml"] }

  # Starts/recreates containers whenever compose.yml changes.
  exec { 'homeassistant_compose_up':
    command     => "/usr/bin/docker compose -f ${compose_file} up -d --remove-orphans",
    refreshonly => true,
    timeout     => 900,
    require     => [File[$compose_file]] + $http_files + $fw_req + $apparmor_req,
  }

  # Ensures all configured Home Assistant containers stay running, have
  # trusted_proxies configured, and open any per-instance firewall rules.
  $instances.each |$name, $cfg| {
    $cname      = $cfg['container_name']
    $config_dir = $cfg['config_dir']

    file { "${config_dir}/http_homelab.yaml":
      ensure  => file,
      owner   => 'root',
      group   => 'root',
      mode    => '0644',
      content => epp('homelab/ha-http.yaml.epp', {
        'trusted_proxies' => $trusted_proxies,
      }),
      require => File[$config_dir],
      notify  => Exec["homeassistant_restart_${name}"],
    }

    exec { "homeassistant_ensure_running_${name}":
      command  => "/usr/bin/docker compose -f ${compose_file} up -d ${name}",
      unless   => "/usr/bin/docker ps --filter 'name=^/${cname}$' --filter 'status=running' --format '{{.Names}}' | /usr/bin/grep -qx '${cname}'",
      provider => 'shell',
      timeout  => 900,
      require  => [
        File[$compose_file],
        File[$config_dir],
        File["${config_dir}/http_homelab.yaml"],
        Exec['homeassistant_compose_up'],
      ] + $fw_req + $apparmor_req,
    }

    $internal_port = ($cfg['network_mode'] == 'host') ? {
      true    => $cfg['port'],
      default => 8123,
    }

    exec { "homeassistant_trusted_proxies_${name}":
      command => "${proxy_helper} --server-port ${internal_port} ${config_dir}${proxies_arg}",
      unless  => "${proxy_helper} --check --server-port ${internal_port} ${config_dir}${proxies_arg}",
      require => [
        File[$proxy_helper],
        File["${config_dir}/http_homelab.yaml"],
        Exec["homeassistant_ensure_running_${name}"],
      ],
      notify  => Exec["homeassistant_restart_${name}"],
    }

    exec { "homeassistant_restart_${name}":
      command     => "/usr/bin/docker compose -f ${compose_file} restart ${name}",
      refreshonly => true,
      require     => Exec["homeassistant_ensure_running_${name}"],
    }

    $inst_cidrs = $cfg['allowed_cidrs'] ? { undef => [], default => $cfg['allowed_cidrs'] }
    homelab::firewall_rule { "homeassistant_${name}":
      port          => $cfg['port'],
      allowed_cidrs => $inst_cidrs,
      comment       => "Home Assistant (${name})",
    }
  }

  # Enforce DOCKER-USER iptables rules so bridge-mode containers (which bypass
  # UFW via Docker's NAT/FORWARD chains) still respect LAN & allowed_cidrs.
  if $homelab::hardening::enabled and $homelab::hardening::manage_firewall {
    $docker_fw_script = '/usr/local/sbin/homelab-docker-firewall'

    file { $docker_fw_script:
      ensure  => file,
      owner   => 'root',
      group   => 'root',
      mode    => '0750',
      content => epp('homelab/docker-firewall.sh.epp', {
        'lan_cidr'          => $homelab::hardening::lan_cidr,
        'trusted_vpn_cidrs' => $homelab::hardening::trusted_vpn_cidrs,
        'instances'         => $instances,
      }),
      notify  => Service['homelab-docker-firewall'],
    }

    file { '/etc/systemd/system/homelab-docker-firewall.service':
      ensure  => file,
      owner   => 'root',
      group   => 'root',
      mode    => '0644',
      content => epp('homelab/docker-firewall.service.epp', {
        'fw_script' => $docker_fw_script,
      }),
      require => File[$docker_fw_script],
      notify  => [
        Homelab::Systemd_reload['homeassistant'],
        Service['homelab-docker-firewall'],
      ],
    }

    service { 'homelab-docker-firewall':
      ensure  => running,
      enable  => true,
      require => [
        File[$docker_fw_script],
        File['/etc/systemd/system/homelab-docker-firewall.service'],
        Homelab::Systemd_reload['homeassistant'],
        Exec['hardening_ufw_enable'],
      ],
    }
  }

  # Optional scheduled container auto-updates (disabled by default; enable via
  # homelab::homeassistant::auto_update: true).
  file { '/etc/systemd/system/homeassistant-update.service':
    ensure  => file,
    owner   => 'root',
    group   => 'root',
    mode    => '0644',
    content => epp('homelab/homeassistant-update.service.epp', {
      'compose_file' => $compose_file,
    }),
    require => File[$compose_file],
    notify  => Homelab::Systemd_reload['homeassistant'],
  }

  file { '/etc/systemd/system/homeassistant-update.timer':
    ensure  => file,
    owner   => 'root',
    group   => 'root',
    mode    => '0644',
    content => epp('homelab/generic.timer.epp', {
      'description'          => 'Scheduled Home Assistant container update timer',
      'managed_by'           => 'homelab::homeassistant',
      'schedule'             => $auto_update_schedule,
      'randomized_delay_sec' => '15min',
      'persistent'           => true,
    }),
    require => File['/etc/systemd/system/homeassistant-update.service'],
    notify  => [
      Homelab::Systemd_reload['homeassistant'],
      Service['homeassistant-update.timer'],
    ],
  }

  service { 'homeassistant-update.timer':
    ensure  => $auto_update ? { true => running, default => stopped },
    enable  => $auto_update,
    require => [
      File['/etc/systemd/system/homeassistant-update.service'],
      File['/etc/systemd/system/homeassistant-update.timer'],
      Homelab::Systemd_reload['homeassistant'],
    ],
  }
}
