# Manages Wallos (lightweight personal subscription & renewal tracker) as a
# hardened Docker Compose container bound strictly to 127.0.0.1 and exposed on
# LAN via Caddy at http://<local_host>.<homelab::local_domain> (default
# http://subs.home.arpa).
#
# Toggling homelab::wallos::enabled to false stops & removes the container and
# its Docker image, disables its update timer, and removes its Caddy vhost,
# split-DNS rewrite, portal card, blackbox probe, update check, and backup hook
# while preserving /var/lib/wallos on disk.
class homelab::wallos (
  Boolean $enabled                         = false,
  String[1] $image                         = 'bellamy/wallos:latest',
  String[1] $container_name                = 'wallos',
  String[1] $data_dir                      = '/var/lib/wallos',
  Integer[1, 65535] $port                  = 8282,
  String[1] $local_host                    = 'subs',
  String[1] $memory_limit                  = '256m',
  String[1] $admin_username                = 'admin',
  Optional[String[1]] $admin_email         = undef,
  Optional[String[1]] $admin_password      = undef,
  String[1] $currency                      = 'USD',
  String[1] $language                      = 'en',
  Boolean $allow_registration              = false,
  Boolean $enable_smtp_notifications       = true,
  Boolean $enable_pushover_notifications   = false,
  Boolean $auto_update                     = false,
  String[1] $auto_update_schedule          = 'Sun *-*-* 04:15:00',
) {
  $compose_dir   = "${homelab::base_dir}/wallos"
  $compose_file  = "${compose_dir}/compose.yml"
  $db_dir        = "${data_dir}/db"
  $logos_dir     = "${data_dir}/logos"
  $provision_cfg = '/etc/homelab/wallos-provision.json'
  $provision_bin = '/usr/local/sbin/wallos-provision'
  homelab::systemd_reload { 'wallos': }

  $smtp_host             = $homelab::notifications::effective_smtp_host
  $smtp_port             = $homelab::notifications::effective_smtp_port
  $smtp_use_ssl          = $homelab::notifications::effective_smtp_use_ssl
  $smtp_user             = $homelab::notifications::effective_smtp_user
  $smtp_password         = $homelab::notifications::effective_smtp_password
  $effective_from        = $homelab::notifications::effective_mail_from
  $mail_to               = $homelab::notifications::effective_mail_to
  $effective_admin_email = ($admin_email != undef) ? { true => $admin_email, default => $mail_to }
  $smtp_ready            = $enable_smtp_notifications and $homelab::notifications::smtp_ready

  $pushover_user_key  = $homelab::notifications::effective_pushover_user_key
  $pushover_api_token = $homelab::notifications::effective_pushover_api_token
  $pushover_ready     = $enable_pushover_notifications and $homelab::notifications::pushover_ready

  if $enabled {
    file { [$compose_dir, $data_dir]:
      ensure => directory,
      owner  => 'root',
      group  => 'root',
      mode   => '0755',
    }

    # bellamy/wallos is Alpine-based where www-data is UID/GID 82.
    file { [$db_dir, $logos_dir]:
      ensure  => directory,
      owner   => '82',
      group   => '82',
      mode    => '0750',
      require => File[$data_dir],
    }

    file { $compose_file:
      ensure  => file,
      owner   => 'root',
      group   => 'root',
      mode    => '0644',
      content => epp('homelab/wallos-compose.yml.epp', {
        'image'          => $image,
        'container_name' => $container_name,
        'db_dir'         => $db_dir,
        'logos_dir'      => $logos_dir,
        'port'           => $port,
        'timezone'       => $homelab::timezone,
        'memory_limit'   => $memory_limit,
      }),
      require => File[$compose_dir, $db_dir, $logos_dir],
      notify  => Exec['wallos_compose_up'],
    }

    exec { 'wallos_compose_up':
      command     => "/usr/bin/docker compose -f ${compose_file} up -d --remove-orphans",
      refreshonly => true,
      timeout     => 600,
      require     => [
        File[$compose_file],
        File[$db_dir],
        File[$logos_dir],
      ],
    }

    exec { 'wallos_ensure_running':
      command  => "/usr/bin/docker compose -f ${compose_file} up -d",
      unless   => "/usr/bin/docker ps --filter 'name=^/${container_name}$' --filter 'status=running' --format '{{.Names}}' | /usr/bin/grep -qx '${container_name}'",
      provider => 'shell',
      timeout  => 600,
      require  => [
        File[$compose_file],
        File[$db_dir],
        File[$logos_dir],
        Exec['wallos_compose_up'],
      ],
    }

    # Pre-provision initial user + CAD currency via Wallos's official JSON
    # registration endpoint, then defensively sync Gmail SMTP, Pushover keys,
    # and registrations_open=0 in wallos.db (no-ops until admin_password is set).
    file { $provision_cfg:
      ensure    => file,
      owner     => 'root',
      group     => 'root',
      mode      => '0600',
      show_diff => false,
      content   => template('homelab/wallos-provision.json.erb'),
      require   => File['/etc/homelab'],
    }

    file { $provision_bin:
      ensure  => file,
      owner   => 'root',
      group   => 'root',
      mode    => '0750',
      content => epp('homelab/wallos-provision.py.epp', {
        'config_file' => $provision_cfg,
      }),
      require => File[$provision_cfg],
    }

    exec { 'wallos_provision':
      command => $provision_bin,
      unless  => "${provision_bin} --check",
      timeout => 120,
      require => [
        Exec['wallos_ensure_running'],
        File[$provision_cfg],
        File[$provision_bin],
      ],
    }
  } else {
    exec { 'wallos_compose_down':
      command  => "if [ -f '${compose_file}' ]; then /usr/bin/docker compose -f '${compose_file}' down --remove-orphans --rmi all || true; fi; /usr/bin/docker rm -f '${container_name}' >/dev/null 2>&1 || true; /usr/bin/docker image rm -f '${image}' >/dev/null 2>&1 || true",
      onlyif   => "/usr/bin/docker ps -a --filter 'name=^/${container_name}$' --format '{{.Names}}' | /usr/bin/grep -qx '${container_name}' || /usr/bin/docker image inspect '${image}' >/dev/null 2>&1",
      provider => 'shell',
      timeout  => 300,
    }

    file { [$compose_file, $provision_cfg]:
      ensure  => absent,
      require => Exec['wallos_compose_down'],
    }
  }

  $timer_active = $enabled and $auto_update

  file { '/etc/systemd/system/wallos-update.service':
    ensure  => file,
    owner   => 'root',
    group   => 'root',
    mode    => '0644',
    content => epp('homelab/docker-compose-update.service.epp', {
      'service_label' => 'Wallos',
      'compose_file'  => $compose_file,
    }),
    notify  => Homelab::Systemd_reload['wallos'],
  }

  file { '/etc/systemd/system/wallos-update.timer':
    ensure  => file,
    owner   => 'root',
    group   => 'root',
    mode    => '0644',
    content => epp('homelab/generic.timer.epp', {
      'description'          => 'Weekly Wallos container update timer',
      'managed_by'           => 'homelab::wallos',
      'schedule'             => $auto_update_schedule,
      'randomized_delay_sec' => '10m',
      'persistent'           => true,
    }),
    require => File['/etc/systemd/system/wallos-update.service'],
    notify  => [
      Homelab::Systemd_reload['wallos'],
      Service['wallos-update.timer'],
    ],
  }

  service { 'wallos-update.timer':
    ensure  => $timer_active ? { true => running, default => stopped },
    enable  => $timer_active,
    require => [
      File['/etc/systemd/system/wallos-update.service'],
      File['/etc/systemd/system/wallos-update.timer'],
      Homelab::Systemd_reload['wallos'],
    ],
  }
}
