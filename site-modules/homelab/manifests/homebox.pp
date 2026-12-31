# Manages Homebox (lightweight Go + SQLite home inventory, warranty tracker,
# and recurring maintenance scheduler) as a rootless, hardened Docker Compose
# container bound strictly to 127.0.0.1 and exposed on LAN via Caddy at
# http://<local_host>.<homelab::local_domain> (default http://inventory.home.arpa).
#
# Reuses encrypted Gmail SMTP credentials from homelab::update_alerts so email
# notifications work with zero extra secrets. Toggling homelab::homebox::enabled
# to false stops & removes the container and its Docker image, disables its
# update timer, and removes its Caddy vhost, split-DNS rewrite, portal card,
# blackbox probe, update check, and backup hook while preserving /var/lib/homebox.
class homelab::homebox (
  Boolean $enabled                       = false,
  String[1] $image                       = 'ghcr.io/sysadminsmedia/homebox:latest-rootless',
  String[1] $container_name              = 'homebox',
  String[1] $data_dir                    = '/var/lib/homebox',
  Integer[1, 65535] $port                = 3100,
  String[1] $local_host                  = 'inventory',
  String[1] $memory_limit                = '256m',
  Enum['debug', 'info', 'warn', 'error'] $log_level = 'warn',
  Integer[1, 100] $max_upload_mb         = 25,
  Boolean $allow_registration            = false,
  Boolean $enable_smtp                   = true,
  String[1] $admin_name                  = 'Admin',
  Optional[String[1]] $admin_email       = undef,
  Optional[String[1]] $admin_password    = undef,
  String[1] $currency                    = 'USD',
  Boolean $enable_pushover_notifier      = false,
  Optional[String[1]] $api_key_pepper    = undef,
  Boolean $auto_update                   = false,
  String[1] $auto_update_schedule        = 'Sun *-*-* 04:00:00',
) {
  $compose_dir    = "${homelab::base_dir}/homebox"
  $compose_file   = "${compose_dir}/compose.yml"
  $env_file       = '/etc/homelab/homebox.env'
  $pepper_env     = '/etc/homelab/homebox-pepper.env'
  $provision_cfg  = '/etc/homelab/homebox-provision.json'
  $provision_bin  = '/usr/local/sbin/homebox-provision'
  homelab::systemd_reload { 'homebox': }

  $smtp_host             = $homelab::notifications::effective_smtp_host
  $smtp_port             = $homelab::notifications::effective_smtp_port
  $smtp_user             = $homelab::notifications::effective_smtp_user
  $smtp_password         = $homelab::notifications::effective_smtp_password
  $effective_from        = $homelab::notifications::effective_mail_from
  $mail_to               = $homelab::notifications::effective_mail_to
  $effective_admin_email = ($admin_email != undef) ? { true => $admin_email, default => $mail_to }
  $smtp_ready            = $enable_smtp and $homelab::notifications::smtp_ready

  $pushover_user_key  = $homelab::notifications::effective_pushover_user_key
  $pushover_api_token = $homelab::notifications::effective_pushover_api_token
  $pushover_ready     = $enable_pushover_notifier and $homelab::notifications::pushover_ready

  if $enabled {
    file { $compose_dir:
      ensure => directory,
      owner  => 'root',
      group  => 'root',
      mode   => '0750',
    }

    # ghcr.io/sysadminsmedia/homebox:latest-rootless runs as unprivileged UID/GID 65532.
    file { $data_dir:
      ensure => directory,
      owner  => '65532',
      group  => '65532',
      mode   => '0750',
    }

    file { $env_file:
      ensure    => file,
      owner     => 'root',
      group     => 'root',
      mode      => '0600',
      show_diff => false,
      content   => epp('homelab/homebox.env.epp', {
        'timezone'           => $homelab::timezone,
        'log_level'          => $log_level,
        'max_upload_mb'      => $max_upload_mb,
        'allow_registration' => $allow_registration,
        'smtp_ready'         => $smtp_ready,
        'smtp_host'          => $smtp_host,
        'smtp_port'          => $smtp_port,
        'smtp_user'          => $smtp_user,
        'smtp_password'      => $smtp_password,
        'mail_from'          => $effective_from,
      }),
      require   => File['/etc/homelab'],
      notify    => Exec['homebox_compose_up'],
    }

    # Homebox requires HBOX_AUTH_API_KEY_PEPPER (>= 32 bytes). Uses explicit
    # api_key_pepper from Hiera if provided, otherwise generates a stable
    # host-local 48-byte random value once.
    if $api_key_pepper != undef {
      file { $pepper_env:
        ensure    => file,
        owner     => 'root',
        group     => 'root',
        mode      => '0600',
        show_diff => false,
        content   => "HBOX_AUTH_API_KEY_PEPPER=${api_key_pepper}\n",
        require   => File['/etc/homelab'],
        notify    => Exec['homebox_compose_up'],
      }
    } else {
      exec { 'homebox_generate_api_key_pepper':
        command  => "umask 077 && printf 'HBOX_AUTH_API_KEY_PEPPER=%s\\n' \"\$(/usr/bin/openssl rand -base64 48 | /usr/bin/tr -d '\\n')\" > '${pepper_env}' && /usr/bin/chown root:root '${pepper_env}' && /usr/bin/chmod 0600 '${pepper_env}'",
        creates  => $pepper_env,
        provider => 'shell',
        require  => File['/etc/homelab'],
        before   => Exec['homebox_compose_up'],
      }
    }

    file { $compose_file:
      ensure  => file,
      owner   => 'root',
      group   => 'root',
      mode    => '0644',
      content => epp('homelab/homebox-compose.yml.epp', {
        'image'          => $image,
        'container_name' => $container_name,
        'data_dir'       => $data_dir,
        'port'           => $port,
        'env_file'       => $env_file,
        'pepper_env'     => $pepper_env,
        'memory_limit'   => $memory_limit,
      }),
      require => File[$compose_dir, $data_dir, $env_file],
      notify  => Exec['homebox_compose_up'],
    }

    exec { 'homebox_compose_up':
      command     => "/usr/bin/docker compose -f ${compose_file} up -d --remove-orphans",
      refreshonly => true,
      timeout     => 600,
      require     => [
        File[$compose_file],
        File[$data_dir],
        File[$env_file],
      ],
    }

    exec { 'homebox_ensure_running':
      command  => "/usr/bin/docker compose -f ${compose_file} up -d",
      unless   => "/usr/bin/docker ps --filter 'name=^/${container_name}$' --filter 'status=running' --format '{{.Names}}' | /usr/bin/grep -qx '${container_name}'",
      provider => 'shell',
      timeout  => 600,
      require  => [
        File[$compose_file],
        File[$data_dir],
        File[$env_file],
        Exec['homebox_compose_up'],
      ],
    }

    # Pre-provision initial user, CAD currency, and Pushover notifier via
    # Homebox's official REST API (no-ops cleanly until admin_password is set).
    file { $provision_cfg:
      ensure    => file,
      owner     => 'root',
      group     => 'root',
      mode      => '0600',
      show_diff => false,
      content   => template('homelab/homebox-provision.json.erb'),
      require   => File['/etc/homelab'],
    }

    file { $provision_bin:
      ensure  => file,
      owner   => 'root',
      group   => 'root',
      mode    => '0750',
      content => epp('homelab/homebox-provision.py.epp', {
        'config_file' => $provision_cfg,
      }),
      require => File[$provision_cfg],
    }

    exec { 'homebox_provision':
      command => $provision_bin,
      unless  => "${provision_bin} --check",
      timeout => 180,
      require => [
        Exec['homebox_ensure_running'],
        File[$provision_cfg],
        File[$provision_bin],
      ],
    }
  } else {
    exec { 'homebox_compose_down':
      command  => "if [ -f '${compose_file}' ]; then /usr/bin/docker compose -f '${compose_file}' down --remove-orphans --rmi all || true; fi; /usr/bin/docker rm -f '${container_name}' >/dev/null 2>&1 || true; /usr/bin/docker image rm -f '${image}' >/dev/null 2>&1 || true",
      onlyif   => "/usr/bin/docker ps -a --filter 'name=^/${container_name}$' --format '{{.Names}}' | /usr/bin/grep -qx '${container_name}' || /usr/bin/docker image inspect '${image}' >/dev/null 2>&1",
      provider => 'shell',
      timeout  => 300,
    }

    file { [$compose_file, $env_file, $provision_cfg]:
      ensure  => absent,
      require => Exec['homebox_compose_down'],
    }
  }

  $timer_active = $enabled and $auto_update

  file { '/etc/systemd/system/homebox-update.service':
    ensure  => file,
    owner   => 'root',
    group   => 'root',
    mode    => '0644',
    content => epp('homelab/docker-compose-update.service.epp', {
      'service_label' => 'Homebox',
      'compose_file'  => $compose_file,
    }),
    notify  => Homelab::Systemd_reload['homebox'],
  }

  file { '/etc/systemd/system/homebox-update.timer':
    ensure  => file,
    owner   => 'root',
    group   => 'root',
    mode    => '0644',
    content => epp('homelab/generic.timer.epp', {
      'description'          => 'Weekly Homebox container update timer',
      'managed_by'           => 'homelab::homebox',
      'schedule'             => $auto_update_schedule,
      'randomized_delay_sec' => '10m',
      'persistent'           => true,
    }),
    require => File['/etc/systemd/system/homebox-update.service'],
    notify  => [
      Homelab::Systemd_reload['homebox'],
      Service['homebox-update.timer'],
    ],
  }

  service { 'homebox-update.timer':
    ensure  => $timer_active ? { true => running, default => stopped },
    enable  => $timer_active,
    require => [
      File['/etc/systemd/system/homebox-update.service'],
      File['/etc/systemd/system/homebox-update.timer'],
      Homelab::Systemd_reload['homebox'],
    ],
  }
}
