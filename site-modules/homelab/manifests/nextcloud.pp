# Manages Nextcloud (private file sync, sharing, and CalDAV/CardDAV server)
# as a declarative, hardened 3-container Docker Compose stack:
#   - nextcloud (nextcloud:35-apache, bound strictly to 127.0.0.1:<port>)
#   - nextcloud-db (postgres:16-alpine, internal bridge network only)
#   - nextcloud-redis (redis:7-alpine, internal bridge network only)
#
# Exposed LAN-only via Caddy at http://<local_host>.<homelab::local_domain>
# (default http://cloud.home.arpa) with /.well-known/{caldav,carddav} redirects.
# Background jobs run via a 5-minute systemd timer (no extra cron container).
#
# Toggling homelab::nextcloud::enabled to false stops & removes all 3 containers
# and their Docker images, disables cron/update timers, and removes Caddy, DNS,
# Portal, blackbox probe, update check, and backup hooks while preserving
# /var/lib/nextcloud on disk.
class homelab::nextcloud (
  Boolean $enabled                       = false,
  String[1] $image                       = 'nextcloud:35-apache',
  String[1] $db_image                    = 'postgres:16-alpine',
  String[1] $redis_image                 = 'redis:7-alpine',
  String[1] $container_name              = 'nextcloud',
  String[1] $db_container_name           = 'nextcloud-db',
  String[1] $redis_container_name        = 'nextcloud-redis',
  String[1] $data_dir                    = '/var/lib/nextcloud',
  Integer[1, 65535] $port                = 8080,
  String[1] $local_host                  = 'cloud',
  String[1] $memory_limit                = '1g',
  String[1] $db_memory_limit             = '512m',
  String[1] $redis_memory_limit          = '192m',
  String[1] $php_memory_limit            = '512M',
  String[1] $php_upload_limit            = '2G',
  String[1] $db_name                     = 'nextcloud',
  String[1] $db_user                     = 'nextcloud',
  Optional[String[1]] $db_password       = undef,
  String[1] $admin_user                  = 'admin',
  Optional[String[1]] $admin_password    = undef,
  Optional[String[1]] $default_phone_region = undef,
  Integer[0, 23] $maintenance_window_utc = 1,
  Integer[1, 100] $chunk_upload_mb       = 50,
  Array[String[1]] $trusted_proxies      = ['127.0.0.1', '::1', '172.16.0.0/12'],
  Boolean $enable_smtp                   = true,
  Boolean $enable_totp_app               = true,
  Boolean $backup_data                   = true,
  Boolean $auto_update                   = true,
  String[1] $auto_update_schedule        = 'Sun *-*-* 04:45:00',
) {
  $compose_dir    = "${homelab::base_dir}/nextcloud"
  $compose_file   = "${compose_dir}/compose.yml"
  $env_file       = '/etc/homelab/nextcloud.env'
  $db_env_file    = '/etc/homelab/nextcloud-db.env'
  $secrets_env    = '/etc/homelab/nextcloud-secrets.env'
  $provision_cfg  = '/etc/homelab/nextcloud-provision.json'
  $provision_bin  = '/usr/local/sbin/nextcloud-provision'
  $local_fqdn     = "${local_host}.${homelab::local_domain}"
  $local_scheme   = $homelab::local_scheme
  homelab::systemd_reload { 'nextcloud': }

  $smtp_host      = $homelab::notifications::effective_smtp_host
  $smtp_port      = $homelab::notifications::effective_smtp_port
  $smtp_use_ssl   = $homelab::notifications::effective_smtp_use_ssl
  $smtp_user      = $homelab::notifications::effective_smtp_user
  $smtp_password  = $homelab::notifications::effective_smtp_password
  $effective_from = $homelab::notifications::effective_mail_from
  $smtp_ready     = $enable_smtp and $homelab::notifications::smtp_ready

  $has_admin_pw  = ($admin_password != undef) and ($admin_password !~ /REPLACE_/)
  $has_db_pw     = ($db_password != undef) and ($db_password !~ /REPLACE_/)
  $lan_ip        = $facts['networking']['ip']

  $trusted_domains = unique(
    [$local_fqdn, '127.0.0.1', 'localhost'] + ($lan_ip ? { undef => [], default => [$lan_ip] })
  )

  if $enabled {
    file { [$compose_dir, $data_dir]:
      ensure => directory,
      owner  => 'root',
      group  => 'root',
      mode   => '0750',
    }

    # Official nextcloud:*-apache runs PHP/Apache workers as www-data (UID/GID 33).
    file { ["${data_dir}/html", "${data_dir}/data"]:
      ensure  => directory,
      owner   => '33',
      group   => '33',
      mode    => '0750',
      require => File[$data_dir],
    }

    # Official postgres:16-alpine runs as postgres (UID/GID 70).
    file { "${data_dir}/postgres":
      ensure  => directory,
      owner   => '70',
      group   => '70',
      mode    => '0700',
      require => File[$data_dir],
    }

    # Internal-only PostgreSQL + Redis credentials. Uses explicit db_password
    # from data/secrets.eyaml if set, otherwise generates host-local 256-bit
    # random secrets once on first boot.
    if $has_db_pw {
      file { $secrets_env:
        ensure    => file,
        owner     => 'root',
        group     => 'root',
        mode      => '0600',
        show_diff => false,
        content   => "POSTGRES_PASSWORD=${db_password}\nREDIS_HOST_PASSWORD=${db_password}\n",
        require   => File['/etc/homelab'],
        notify    => Exec['nextcloud_compose_up'],
      }
    } else {
      exec { 'nextcloud_generate_internal_secrets':
        command  => "umask 077 && DB_PW=\$(/usr/bin/openssl rand -hex 24) && RD_PW=\$(/usr/bin/openssl rand -hex 24) && printf 'POSTGRES_PASSWORD=%s\\nREDIS_HOST_PASSWORD=%s\\n' \"\${DB_PW}\" \"\${RD_PW}\" > '${secrets_env}' && /usr/bin/chown root:root '${secrets_env}' && /usr/bin/chmod 0600 '${secrets_env}'",
        creates  => $secrets_env,
        provider => 'shell',
        require  => File['/etc/homelab'],
        before   => Exec['nextcloud_compose_up'],
      }
    }

    file { $db_env_file:
      ensure  => file,
      owner   => 'root',
      group   => 'root',
      mode    => '0600',
      content => epp('homelab/nextcloud-db.env.epp', {
        'db_name'  => $db_name,
        'db_user'  => $db_user,
        'timezone' => $homelab::timezone,
      }),
      require => File['/etc/homelab'],
      notify  => Exec['nextcloud_compose_up'],
    }

    file { $env_file:
      ensure    => file,
      owner     => 'root',
      group     => 'root',
      mode      => '0600',
      show_diff => false,
      content   => epp('homelab/nextcloud.env.epp', {
        'timezone'         => $homelab::timezone,
        'db_name'          => $db_name,
        'db_user'          => $db_user,
        'php_memory_limit' => $php_memory_limit,
        'php_upload_limit' => $php_upload_limit,
        'trusted_domains'  => $trusted_domains,
        'trusted_proxies'  => $trusted_proxies,
        'admin_user'       => $admin_user,
        'admin_password'   => $has_admin_pw ? { true => $admin_password, default => undef },
      }),
      require   => File['/etc/homelab'],
      notify    => Exec['nextcloud_compose_up'],
    }

    file { $compose_file:
      ensure  => file,
      owner   => 'root',
      group   => 'root',
      mode    => '0644',
      content => epp('homelab/nextcloud-compose.yml.epp', {
        'image'                => $image,
        'db_image'             => $db_image,
        'redis_image'          => $redis_image,
        'container_name'       => $container_name,
        'db_container_name'    => $db_container_name,
        'redis_container_name' => $redis_container_name,
        'data_dir'             => $data_dir,
        'port'                 => $port,
        'env_file'             => $env_file,
        'db_env_file'          => $db_env_file,
        'secrets_env'          => $secrets_env,
        'db_name'              => $db_name,
        'db_user'              => $db_user,
        'memory_limit'         => $memory_limit,
        'db_memory_limit'      => $db_memory_limit,
        'redis_memory_limit'   => $redis_memory_limit,
      }),
      require => [
        File[$compose_dir, $data_dir, "${data_dir}/html", "${data_dir}/data", "${data_dir}/postgres", $env_file, $db_env_file],
      ],
      notify  => Exec['nextcloud_compose_up'],
    }

    exec { 'nextcloud_compose_up':
      command     => "/usr/bin/docker compose -f ${compose_file} up -d --remove-orphans",
      refreshonly => true,
      timeout     => 600,
      require     => [
        File[$compose_file],
        File[$env_file],
        File[$db_env_file],
      ],
    }

    exec { 'nextcloud_ensure_running':
      command  => "/usr/bin/docker compose -f ${compose_file} up -d",
      unless   => "/usr/bin/docker ps --filter 'name=^/${container_name}$' --filter 'status=running' --format '{{.Names}}' | /usr/bin/grep -qx '${container_name}' && /usr/bin/docker ps --filter 'name=^/${db_container_name}$' --filter 'status=running' --format '{{.Names}}' | /usr/bin/grep -qx '${db_container_name}' && /usr/bin/docker ps --filter 'name=^/${redis_container_name}$' --filter 'status=running' --format '{{.Names}}' | /usr/bin/grep -qx '${redis_container_name}'",
      provider => 'shell',
      timeout  => 600,
      require  => [
        File[$compose_file],
        Exec['nextcloud_compose_up'],
      ],
    }

    # Declarative post-boot occ configuration (trusted domains/proxies, SMTP,
    # Redis, chunked uploads, brute-force protection, cron mode, TOTP 2FA).
    file { $provision_cfg:
      ensure    => file,
      owner     => 'root',
      group     => 'root',
      mode      => '0600',
      show_diff => false,
      content   => template('homelab/nextcloud-provision.json.erb'),
      require   => File['/etc/homelab'],
    }

    file { $provision_bin:
      ensure  => file,
      owner   => 'root',
      group   => 'root',
      mode    => '0750',
      content => epp('homelab/nextcloud-provision.py.epp', {
        'config_file' => $provision_cfg,
      }),
      require => File[$provision_cfg],
    }

    exec { 'nextcloud_provision':
      command => $provision_bin,
      unless  => "${provision_bin} --check",
      timeout => 300,
      require => [
        Exec['nextcloud_ensure_running'],
        File[$provision_cfg],
        File[$provision_bin],
      ],
    }

    # 5-minute systemd timer driving Nextcloud background jobs (avoids an extra
    # always-running cron container).
    file { '/etc/systemd/system/nextcloud-cron.service':
      ensure  => file,
      owner   => 'root',
      group   => 'root',
      mode    => '0644',
      content => epp('homelab/nextcloud-cron.service.epp', {
        'container_name' => $container_name,
      }),
      require => Exec['nextcloud_ensure_running'],
      notify  => Homelab::Systemd_reload['nextcloud'],
    }

    file { '/etc/systemd/system/nextcloud-cron.timer':
      ensure  => file,
      owner   => 'root',
      group   => 'root',
      mode    => '0644',
      content => epp('homelab/generic.timer.epp', {
        'description'  => 'Nextcloud 5-minute background cron timer',
        'managed_by'   => 'homelab::nextcloud',
        'on_boot_sec'  => '3min',
        'interval'     => '5min',
        'accuracy_sec' => '30s',
      }),
      require => File['/etc/systemd/system/nextcloud-cron.service'],
      notify  => [
        Homelab::Systemd_reload['nextcloud'],
        Service['nextcloud-cron.timer'],
      ],
    }

    service { 'nextcloud-cron.timer':
      ensure  => running,
      enable  => true,
      require => [
        File['/etc/systemd/system/nextcloud-cron.service'],
        File['/etc/systemd/system/nextcloud-cron.timer'],
        Homelab::Systemd_reload['nextcloud'],
      ],
    }
  } else {
    service { 'nextcloud-cron.timer':
      ensure => stopped,
      enable => false,
    }

    exec { 'nextcloud_compose_down':
      command  => "if [ -f '${compose_file}' ]; then /usr/bin/docker compose -f '${compose_file}' down --remove-orphans --rmi all || true; fi; /usr/bin/docker rm -f '${container_name}' '${db_container_name}' '${redis_container_name}' >/dev/null 2>&1 || true; /usr/bin/docker image rm -f '${image}' '${db_image}' '${redis_image}' >/dev/null 2>&1 || true",
      onlyif   => "/usr/bin/docker ps -a --format '{{.Names}}' | /usr/bin/grep -Eqx '${container_name}|${db_container_name}|${redis_container_name}' || /usr/bin/docker image inspect '${image}' >/dev/null 2>&1 || /usr/bin/docker image inspect '${db_image}' >/dev/null 2>&1 || /usr/bin/docker image inspect '${redis_image}' >/dev/null 2>&1",
      provider => 'shell',
      timeout  => 300,
    }

    file { [$compose_file, $env_file, $db_env_file, $provision_cfg]:
      ensure  => absent,
      require => Exec['nextcloud_compose_down'],
    }
  }

  $timer_active = $enabled and $auto_update

  file { '/etc/systemd/system/nextcloud-update.service':
    ensure  => file,
    owner   => 'root',
    group   => 'root',
    mode    => '0644',
    content => epp('homelab/docker-compose-update.service.epp', {
      'service_label' => 'Nextcloud',
      'compose_file'  => $compose_file,
    }),
    notify  => Homelab::Systemd_reload['nextcloud'],
  }

  file { '/etc/systemd/system/nextcloud-update.timer':
    ensure  => file,
    owner   => 'root',
    group   => 'root',
    mode    => '0644',
    content => epp('homelab/generic.timer.epp', {
      'description'          => 'Weekly Nextcloud container update timer',
      'managed_by'           => 'homelab::nextcloud',
      'schedule'             => $auto_update_schedule,
      'randomized_delay_sec' => '10m',
      'persistent'           => true,
    }),
    require => File['/etc/systemd/system/nextcloud-update.service'],
    notify  => [
      Homelab::Systemd_reload['nextcloud'],
      Service['nextcloud-update.timer'],
    ],
  }

  service { 'nextcloud-update.timer':
    ensure  => $timer_active ? { true => running, default => stopped },
    enable  => $timer_active,
    require => [
      File['/etc/systemd/system/nextcloud-update.service'],
      File['/etc/systemd/system/nextcloud-update.timer'],
      Homelab::Systemd_reload['nextcloud'],
    ],
  }
}
