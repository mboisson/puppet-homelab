# Automated encrypted multi-destination backups using Restic.
#
# Takes a single consistent, zero-downtime snapshot pass per run:
#   - VictoriaMetrics via its HTTP /snapshot/create API (cleaned up via EXIT trap)
#   - Home Assistant instances via online sqlite3 .backup + config dir
#   - Grafana via online sqlite3 .backup of /var/lib/grafana/grafana.db
#
# Then uploads to every enabled target (e.g. cloudflare_r2 + local_lan), prunes
# old snapshots per retention policy, verifies integrity weekly, and reports
# backup freshness/errors to homelab::update_alerts.
class homelab::backup (
  Boolean $enabled                  = true,
  String[1] $run_schedule           = '*-*-* 02:30:00',
  String[1] $check_schedule         = 'Sun *-*-* 04:30:00',
  String[1] $verify_schedule        = '*-*-01 05:00:00',
  String[1] $check_read_subset      = '5%',
  Integer[1] $max_age_hours         = 36,
  String[1] $staging_dir            = '/var/lib/homelab-backup/staging',
  Boolean $create_extra_paths       = true,
  Optional[String[1]] $password     = undef,
  Optional[String[1]] $heartbeat_url = undef,
  Hash[String[1], Hash] $targets    = {},
) {
  $config_dir           = '/etc/homelab/backup'
  $state_dir            = '/var/lib/homelab-backup'
  $status_file          = "${state_dir}/status.json"
  $heartbeat_env        = "${config_dir}/heartbeat.env"
  $hubs_config          = "${config_dir}/hubitat-hubs.json"
  $extra_paths_config   = "${config_dir}/extra-paths.json"
  $hubitat_script       = '/usr/local/sbin/homelab-backup-hubitat'
  $resolve_paths_script = '/usr/local/sbin/homelab-backup-resolve-paths'
  $backup_script        = '/usr/local/sbin/homelab-backup'
  homelab::systemd_reload { 'backup': }

  $enabled_targets = $targets.filter |$_, $cfg| {
    $cfg['enabled'] == true
  }
  $admin_user_names = keys($homelab::admin_users)
  $default_admin_user = $admin_user_names.length > 0 ? {
    true    => $admin_user_names[0],
    default => undef,
  }
  $target_extra_paths_map = $enabled_targets.reduce({}) |$memo, $pair| {
    $tname = $pair[0]
    $tcfg  = $pair[1]
    $default_paths = $default_admin_user ? {
      String[1] => ["/home/${default_admin_user}/homelab-backups/${tname}"],
      default   => [],
    }
    $raw_paths = $tcfg['extra_paths'] ? {
      undef   => $default_paths,
      default => $tcfg['extra_paths'],
    }
    $memo + { $tname => $raw_paths }
  }
  $enabled_hubitat_hubs = $homelab::hubitat_hubs.filter |$_, $cfg| {
    ($cfg['enabled'] != false) and ($cfg['backup_enabled'] != false) and ($cfg['url'] =~ String[1])
  }
  $has_enabled_targets = $enabled and ($enabled_targets.length > 0)

  package { 'restic':
    ensure => installed,
  }

  file { [$config_dir, $state_dir, $staging_dir]:
    ensure  => directory,
    owner   => 'root',
    group   => 'root',
    mode    => '0750',
    require => File['/etc/homelab'],
  }

  # Cleanly remove stale target env files if a target is disabled or removed.
  $targets.each |$name, $cfg| {
    $target_enabled = ($cfg['enabled'] == true)
    $env_file       = "${config_dir}/${name}.env"
    $sftp_key_file  = "${config_dir}/${name}_sftp_key"
    $sftp_kh_file   = "${config_dir}/${name}_known_hosts"

    if $target_enabled {
      $has_sftp_key = ($cfg['sftp_key_content'] != undef)
      $has_sftp_kh  = ($cfg['sftp_known_hosts'] != undef)

      if $has_sftp_key {
        file { $sftp_key_file:
          ensure    => file,
          owner     => 'root',
          group     => 'root',
          mode      => '0600',
          show_diff => false,
          content   => "${cfg['sftp_key_content']}\n",
          require   => File[$config_dir],
        }
      } else {
        file { $sftp_key_file:
          ensure => absent,
        }
      }

      if $has_sftp_kh {
        file { $sftp_kh_file:
          ensure  => file,
          owner   => 'root',
          group   => 'root',
          mode    => '0644',
          content => "${cfg['sftp_known_hosts']}\n",
          require => File[$config_dir],
        }
      } else {
        file { $sftp_kh_file:
          ensure => absent,
        }
      }

      file { $env_file:
        ensure    => file,
        owner     => 'root',
        group     => 'root',
        mode      => '0600',
        show_diff => false,
        content   => epp('homelab/backup-target.env.epp', {
          'repository'   => $cfg['repository'],
          'password'     => $cfg['password'] ? { undef => $password, default => $cfg['password'] },
          'keep_daily'   => $cfg['keep_daily'] ? { undef => 7, default => $cfg['keep_daily'] },
          'keep_weekly'  => $cfg['keep_weekly'] ? { undef => 4, default => $cfg['keep_weekly'] },
          'keep_monthly' => $cfg['keep_monthly'] ? { undef => 12, default => $cfg['keep_monthly'] },
          'keep_yearly'  => $cfg['keep_yearly'] ? { undef => 3, default => $cfg['keep_yearly'] },
          'sftp_key'     => $has_sftp_key ? { true => $sftp_key_file, default => undef },
          'sftp_kh'      => $has_sftp_kh ? { true => $sftp_kh_file, default => undef },
          'extra_env'    => $cfg['env'] ? { undef => {}, default => $cfg['env'] },
        }),
        require   => File[$config_dir],
      }
    } else {
      file { [$env_file, $sftp_key_file, $sftp_kh_file]:
        ensure => absent,
      }
    }
  }

  # Optionally auto-create configured per-target extra backup folders.
  if $enabled {
    $enabled_targets.each |$name, $cfg| {
      $should_create = $cfg['create_extra_paths'] ? {
        undef   => $create_extra_paths,
        default => $cfg['create_extra_paths'],
      }
      if $should_create {
        $tpaths = $target_extra_paths_map[$name]
        $tpaths.each |$p| {
          $matched_users = $admin_user_names.filter |$u| {
            $p == "/home/${u}" or $p =~ "^/home/${u}/"
          }
          $escaped_p = regsubst($p, "'", "'\"'\"'", 'G')
          if $matched_users.length > 0 {
            $owner_user = $matched_users[0]
            $home_base  = "/home/${owner_user}/homelab-backups"
            $chown_cmd  = ($p =~ "^/home/${owner_user}/homelab-backups/") ? {
              true    => " && chown '${owner_user}:${owner_user}' '${home_base}' '${escaped_p}'",
              default => " && chown '${owner_user}:${owner_user}' '${escaped_p}'",
            }
            exec { "backup_create_extra_path_${name}_${p}":
              command  => "/bin/mkdir -p '${escaped_p}'${chown_cmd}",
              creates  => $p,
              provider => 'shell',
              require  => User[$owner_user],
            }
          } else {
            exec { "backup_create_extra_path_${name}_${p}":
              command  => "/bin/mkdir -p '${escaped_p}'",
              creates  => $p,
              provider => 'shell',
            }
          }
        }
      }
    }
  }

  if ($heartbeat_url != undef) and ($heartbeat_url !~ /REPLACE_/) {
    file { $heartbeat_env:
      ensure    => file,
      owner     => 'root',
      group     => 'root',
      mode      => '0600',
      show_diff => false,
      content   => "BACKUP_HEARTBEAT_URL='${heartbeat_url.regsubst("'", "'\"'\"'", 'G')}'\n",
      require   => File[$config_dir],
    }
  } else {
    file { $heartbeat_env:
      ensure => absent,
    }
  }

  file { $hubs_config:
    ensure    => file,
    owner     => 'root',
    group     => 'root',
    mode      => '0600',
    show_diff => false,
    content   => template('homelab/backup-hubitat-hubs.json.erb'),
    require   => File[$config_dir],
  }

  file { $hubitat_script:
    ensure  => file,
    owner   => 'root',
    group   => 'root',
    mode    => '0750',
    content => epp('homelab/backup-hubitat.py.epp', {
      'hubs_config' => $hubs_config,
      'status_file' => $status_file,
    }),
    require => File[$hubs_config],
  }

  file { $extra_paths_config:
    ensure  => file,
    owner   => 'root',
    group   => 'root',
    mode    => '0600',
    content => template('homelab/backup-extra-paths.json.erb'),
    require => File[$config_dir],
  }

  file { $resolve_paths_script:
    ensure  => file,
    owner   => 'root',
    group   => 'root',
    mode    => '0750',
    content => epp('homelab/backup-resolve-paths.py.epp'),
    require => File[$extra_paths_config],
  }

  file { $backup_script:
    ensure  => file,
    owner   => 'root',
    group   => 'root',
    mode    => '0750',
    content => epp('homelab/backup-run.sh.epp', {
      'config_dir'           => $config_dir,
      'staging_dir'          => $staging_dir,
      'status_file'          => $status_file,
      'heartbeat_env'        => $heartbeat_env,
      'hubitat_script'       => $hubitat_script,
      'extra_paths_config'   => $extra_paths_config,
      'resolve_paths_script' => $resolve_paths_script,
      'router_enabled'       => $homelab::router::enabled and $homelab::router::enable_backup,
      'router_backup_script' => $homelab::router::backup_bin,
      'vm_port'              => $homelab::victoriametrics::port,
      'vm_data_dir'        => $homelab::victoriametrics::data_dir,
      'ha_instances'       => $homelab::homeassistant::instances,
      'scrypted_enabled'   => $homelab::scrypted::enabled,
      'scrypted_container' => $homelab::scrypted::container_name,
      'scrypted_data_dir'  => $homelab::scrypted::data_dir,
      'homebox_enabled'    => $homelab::homebox::enabled,
      'homebox_data_dir'   => $homelab::homebox::data_dir,
      'wallos_enabled'         => $homelab::wallos::enabled,
      'wallos_data_dir'        => $homelab::wallos::data_dir,
      'nextcloud_enabled'      => $homelab::nextcloud::enabled,
      'nextcloud_container'    => $homelab::nextcloud::container_name,
      'nextcloud_db_container' => $homelab::nextcloud::db_container_name,
      'nextcloud_db_name'      => $homelab::nextcloud::db_name,
      'nextcloud_db_user'      => $homelab::nextcloud::db_user,
      'nextcloud_data_dir'     => $homelab::nextcloud::data_dir,
      'nextcloud_backup_data'  => $homelab::nextcloud::backup_data,
      'target_names'           => keys($enabled_targets),
      'check_read_subset'  => $check_read_subset,
    }),
    require => [
      Package['restic'],
      File[$config_dir],
      File[$staging_dir],
      File[$hubitat_script],
      File[$resolve_paths_script],
    ],
  }

  file { '/etc/systemd/system/homelab-backup.service':
    ensure  => file,
    owner   => 'root',
    group   => 'root',
    mode    => '0644',
    content => epp('homelab/backup.service.epp', {
      'backup_script' => $backup_script,
    }),
    require => File[$backup_script],
    notify  => Homelab::Systemd_reload['backup'],
  }

  file { '/etc/systemd/system/homelab-backup.timer':
    ensure  => file,
    owner   => 'root',
    group   => 'root',
    mode    => '0644',
    content => epp('homelab/generic.timer.epp', {
      'description'          => 'Daily encrypted Restic homelab backup timer',
      'managed_by'           => 'homelab::backup',
      'schedule'             => $run_schedule,
      'randomized_delay_sec' => '10min',
      'persistent'           => true,
    }),
    require => File['/etc/systemd/system/homelab-backup.service'],
    notify  => [
      Homelab::Systemd_reload['backup'],
      Service['homelab-backup.timer'],
    ],
  }

  service { 'homelab-backup.timer':
    ensure  => $has_enabled_targets ? { true => running, default => stopped },
    enable  => $has_enabled_targets,
    require => [
      File['/etc/systemd/system/homelab-backup.service'],
      File['/etc/systemd/system/homelab-backup.timer'],
      Homelab::Systemd_reload['backup'],
    ],
  }

  file { '/etc/systemd/system/homelab-backup-check.service':
    ensure  => file,
    owner   => 'root',
    group   => 'root',
    mode    => '0644',
    content => epp('homelab/backup-check.service.epp', {
      'backup_script' => $backup_script,
    }),
    require => File[$backup_script],
    notify  => Homelab::Systemd_reload['backup'],
  }

  file { '/etc/systemd/system/homelab-backup-check.timer':
    ensure  => file,
    owner   => 'root',
    group   => 'root',
    mode    => '0644',
    content => epp('homelab/generic.timer.epp', {
      'description'          => 'Weekly Restic repository integrity check timer',
      'managed_by'           => 'homelab::backup',
      'schedule'             => $check_schedule,
      'randomized_delay_sec' => '15min',
      'persistent'           => true,
    }),
    require => File['/etc/systemd/system/homelab-backup-check.service'],
    notify  => [
      Homelab::Systemd_reload['backup'],
      Service['homelab-backup-check.timer'],
    ],
  }

  service { 'homelab-backup-check.timer':
    ensure  => $has_enabled_targets ? { true => running, default => stopped },
    enable  => $has_enabled_targets,
    require => [
      File['/etc/systemd/system/homelab-backup-check.service'],
      File['/etc/systemd/system/homelab-backup-check.timer'],
      Homelab::Systemd_reload['backup'],
    ],
  }

  file { '/etc/systemd/system/homelab-backup-verify.service':
    ensure  => file,
    owner   => 'root',
    group   => 'root',
    mode    => '0644',
    content => epp('homelab/backup-verify.service.epp', {
      'backup_script' => $backup_script,
    }),
    require => File[$backup_script],
    notify  => Homelab::Systemd_reload['backup'],
  }

  file { '/etc/systemd/system/homelab-backup-verify.timer':
    ensure  => file,
    owner   => 'root',
    group   => 'root',
    mode    => '0644',
    content => epp('homelab/generic.timer.epp', {
      'description'          => 'Monthly Restic restore-drill verification timer',
      'managed_by'           => 'homelab::backup',
      'schedule'             => $verify_schedule,
      'randomized_delay_sec' => '15min',
      'persistent'           => true,
    }),
    require => File['/etc/systemd/system/homelab-backup-verify.service'],
    notify  => [
      Homelab::Systemd_reload['backup'],
      Service['homelab-backup-verify.timer'],
    ],
  }

  service { 'homelab-backup-verify.timer':
    ensure  => $has_enabled_targets ? { true => running, default => stopped },
    enable  => $has_enabled_targets,
    require => [
      File['/etc/systemd/system/homelab-backup-verify.service'],
      File['/etc/systemd/system/homelab-backup-verify.timer'],
      Homelab::Systemd_reload['backup'],
    ],
  }
}
