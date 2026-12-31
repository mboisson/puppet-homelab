# Exports Hubitat Elevation user Groovy apps, user Groovy drivers, installed app
# & Rule Machine configurations (secret-redacted and diff-normalized), device
# inventories, Zigbee/Z-Wave node tables, and hub metadata/variables into a
# private Git repository on a daily systemd timer.
#
# Reads hub definitions & optional Hub Login Security credentials from
# homelab::hubitat_hubs (with optional per-hub overrides under
# homelab::hubitat_export::hubs).
#
# Toggling homelab::hubitat_export::enabled to false stops and disables the
# timer and removes the runtime config file while preserving the local Git
# checkout under /var/lib/homelab-hubitat-export/repo.
class homelab::hubitat_export (
  Boolean $enabled                             = false,
  String[1] $run_schedule                      = '*-*-* 03:00:00',
  Optional[String[1]] $repo_url                = undef,
  String[1] $repo_branch                       = 'main',
  String[1] $deploy_key_path                   = '/etc/homelab/hubitat-export/deploy_key',
  Optional[String[1]] $deploy_key_content      = undef,
  String[1] $git_author_name                   = 'Homelab Hubitat Exporter',
  String[1] $git_author_email                  = "homelab@${homelab::local_domain}",
  Boolean $export_apps_code                    = true,
  Boolean $export_drivers_code                 = true,
  Boolean $export_installed_apps               = true,
  Boolean $export_devices                      = true,
  Boolean $export_hub_details                  = true,
  Boolean $redact_secrets                      = true,
  Optional[String[1]] $script_path             = undef,
  Integer[1] $max_age_hours                    = 36,
  Hash[String[1], Hash] $hubs                  = {},
  Array[String[1]] $ssh_known_hosts            = [
    'github.com ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAIOMqqnkVzrm0SdG6UOoqKLsabgH5C9okWi0dh2l9GKJl',
  ],
) {
  $config_dir       = '/etc/homelab/hubitat-export'
  $config_file      = "${config_dir}/config.json"
  $known_hosts_file = "${config_dir}/git_known_hosts"
  $state_dir        = '/var/lib/homelab-hubitat-export'
  $repo_dir         = "${state_dir}/repo"
  $status_file      = "${state_dir}/status.json"
  $export_script    = '/usr/local/sbin/homelab-hubitat-export'
  $resolved_script  = $script_path ? {
    undef   => '/opt/hubitat-diagnostics/hubitat-export.py',
    default => $script_path,
  }

  $shared_export_hubs = $homelab::hubitat_hubs.filter |$_, $cfg| {
    ($cfg['enabled'] != false) and ($cfg['export_enabled'] != false) and ($cfg['url'] =~ String[1])
  }
  $all_export_names = unique(keys($shared_export_hubs) + keys($hubs))
  $enabled_hubs = $all_export_names.reduce({}) |$memo, $name| {
    $base_cfg = $shared_export_hubs[$name] ? { undef => {}, default => $shared_export_hubs[$name] }
    $ovr_cfg  = $hubs[$name] ? { undef => {}, default => $hubs[$name] }
    $merged   = $base_cfg + $ovr_cfg
    $is_on    = ($ovr_cfg != {}) ? {
      true    => ($merged['enabled'] != false) and ($merged['export_enabled'] != false),
      default => true,
    }
    if $is_on and ($merged['url'] =~ String[1]) {
      $memo + { $name => $merged }
    } else {
      $memo
    }
  }
  $shared_hubitat_hubs = $homelab::hubitat_hubs
  $active              = $enabled and ($repo_url != undef) and ($enabled_hubs.length > 0)

  homelab::systemd_reload { 'hubitat_export': }

  if $enabled {
    file { [$config_dir, $state_dir]:
      ensure  => directory,
      owner   => 'root',
      group   => 'root',
      mode    => '0750',
      require => File['/etc/homelab'],
    }

    file { $known_hosts_file:
      ensure  => file,
      owner   => 'root',
      group   => 'root',
      mode    => '0644',
      content => "${ssh_known_hosts.join("\n")}\n",
      require => File[$config_dir],
    }

    if $deploy_key_content != undef {
      file { $deploy_key_path:
        ensure    => file,
        owner     => 'root',
        group     => 'root',
        mode      => '0600',
        show_diff => false,
        content   => "${deploy_key_content}\n",
        require   => File[$config_dir],
      }
    }

    file { $config_file:
      ensure    => file,
      owner     => 'root',
      group     => 'root',
      mode      => '0600',
      show_diff => false,
      content   => template('homelab/hubitat-export.json.erb'),
      require   => File[$config_dir],
    }

    file { $export_script:
      ensure  => file,
      owner   => 'root',
      group   => 'root',
      mode    => '0750',
      content => "#!/bin/sh\n# Managed by Puppet (homelab::hubitat_export)\nexec ${resolved_script} --config ${config_file} \"\$@\"\n",
      require => [
        File[$config_file],
        File[$known_hosts_file],
        File[$state_dir],
      ],
    }

    file { '/etc/systemd/system/homelab-hubitat-export.service':
      ensure  => file,
      owner   => 'root',
      group   => 'root',
      mode    => '0644',
      content => epp('homelab/hubitat-export.service.epp', {
        'export_script' => $export_script,
        'config_file'   => $config_file,
        'state_dir'     => $state_dir,
      }),
      require => File[$export_script],
      notify  => Homelab::Systemd_reload['hubitat_export'],
    }

    file { '/etc/systemd/system/homelab-hubitat-export.timer':
      ensure  => file,
      owner   => 'root',
      group   => 'root',
      mode    => '0644',
      content => epp('homelab/generic.timer.epp', {
        'description'          => 'Daily Hubitat Elevation Git export timer',
        'managed_by'           => 'homelab::hubitat_export',
        'schedule'             => $run_schedule,
        'randomized_delay_sec' => '5min',
        'persistent'           => true,
      }),
      require => File['/etc/systemd/system/homelab-hubitat-export.service'],
      notify  => [
        Homelab::Systemd_reload['hubitat_export'],
        Service['homelab-hubitat-export.timer'],
      ],
    }

    service { 'homelab-hubitat-export.timer':
      ensure  => $active ? { true => running, default => stopped },
      enable  => $active,
      require => [
        File['/etc/systemd/system/homelab-hubitat-export.service'],
        File['/etc/systemd/system/homelab-hubitat-export.timer'],
        Homelab::Systemd_reload['hubitat_export'],
      ],
    }
  } else {
    service { 'homelab-hubitat-export.timer':
      ensure => stopped,
      enable => false,
    }

    file { $config_file:
      ensure => absent,
    }

    if $deploy_key_content != undef {
      file { $deploy_key_path:
        ensure => absent,
      }
    }
  }
}
