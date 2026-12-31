# Deploys a configurable Hubitat Elevation Prometheus exporter (hubitat2prom)
# in a Python 3 venv with one templated systemd service per hub, plus an
# optional overlay config repository synced via systemd timer.
class homelab::hubitat2prom (
  Boolean $enabled                               = false,
  Optional[String[1]] $repo_url                  = undef,
  String[1] $repo_branch                         = 'main',
  String[1] $install_dir                         = '/opt/hubitat2prom',
  Optional[String[1]] $config_repo_url           = undef,
  String[1] $config_repo_branch                  = 'main',
  String[1] $config_repo_dir                     = '/opt/hubitat2prometheus',
  String[1] $config_deploy_key_path              = '/etc/hubitat2prom/deploy_key',
  Optional[String[1]] $config_deploy_key_content = undef,
  Boolean $config_autodeploy                     = false,
  String[1] $config_sync_interval                = '5min',
  String[1] $runtime_dir                         = '/opt/hubitat2prom-runtime',
  String[1] $bind_addr                           = '127.0.0.1',
  Integer[1, 16] $workers                        = 2,
  Integer[60, 3600] $runtime_stats_ttl           = 300,
  Hash[String[1], Hash] $instances               = {},
  Array[String[1]] $ssh_known_hosts              = [
    'github.com ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAIOMqqnkVzrm0SdG6UOoqKLsabgH5C9okWi0dh2l9GKJl',
  ],
) {
  $venv_dir         = "${install_dir}/.venv"
  $env_dir          = '/etc/hubitat2prom'
  $known_hosts_file = "${env_dir}/git_known_hosts"
  $sync_script      = '/usr/local/sbin/hubitat2prom-sync'
  $instance_names   = keys($instances)
  $active           = $enabled and ($repo_url != undef)
  $overlay_active   = $active and ($config_repo_url != undef)
  homelab::systemd_reload { 'hubitat2prom': }

  if $active {
    file { [$env_dir, $runtime_dir]:
      ensure => directory,
      owner  => 'root',
      group  => 'homelab',
      mode   => '0750',
    }

    file { $known_hosts_file:
      ensure  => file,
      owner   => 'root',
      group   => 'homelab',
      mode    => '0644',
      content => "${ssh_known_hosts.join("\n")}\n",
      require => File[$env_dir],
    }

    if $overlay_active and $config_deploy_key_content != undef {
      file { $config_deploy_key_path:
        ensure    => file,
        owner     => 'root',
        group     => 'root',
        mode      => '0600',
        show_diff => false,
        content   => "${config_deploy_key_content}\n",
        require   => File[$env_dir],
        before    => Exec['hubitat2prom_initial_config_sync'],
      }
    }

    exec { 'hubitat2prom_git_clone':
      command => "/usr/bin/git clone --branch ${repo_branch} ${repo_url} ${install_dir}",
      creates => "${install_dir}/.git",
    }

    exec { 'hubitat2prom_chown':
      command     => "/usr/bin/chown -R homelab:homelab ${install_dir}",
      refreshonly => true,
      subscribe   => Exec['hubitat2prom_git_clone'],
    }

    exec { 'hubitat2prom_venv':
      command  => "/usr/bin/python3 -m venv ${venv_dir} && ${venv_dir}/bin/pip install --upgrade pip && ${venv_dir}/bin/pip install 'flask>=3.0,<4.0' 'requests>=2.31,<3.0' 'gunicorn>=22.0,<24.0'",
      creates  => "${venv_dir}/bin/gunicorn",
      provider => 'shell',
      require  => Exec['hubitat2prom_git_clone'],
    }

    file { "${runtime_dir}/templates":
      ensure  => link,
      target  => "${install_dir}/templates",
      require => [
        File[$runtime_dir],
        Exec['hubitat2prom_git_clone'],
      ],
    }

    exec { 'hubitat2prom_seed_runtime_app':
      command => "/usr/bin/install -m 0644 -o root -g homelab ${install_dir}/app.py ${runtime_dir}/app.py",
      creates => "${runtime_dir}/app.py",
      require => [
        File[$runtime_dir],
        Exec['hubitat2prom_git_clone'],
      ],
    }

    if $overlay_active {
      file { $sync_script:
        ensure  => file,
        owner   => 'root',
        group   => 'root',
        mode    => '0750',
        content => epp('homelab/hubitat2prom-sync.sh.epp', {
          'config_repo_url'        => $config_repo_url,
          'config_repo_branch'     => $config_repo_branch,
          'config_repo_dir'        => $config_repo_dir,
          'config_deploy_key_path' => $config_deploy_key_path,
          'known_hosts_file'       => $known_hosts_file,
          'runtime_dir'            => $runtime_dir,
          'venv_dir'               => $venv_dir,
          'instance_names'         => $instance_names,
        }),
        require => [
          File[$known_hosts_file],
          File["${runtime_dir}/templates"],
          Exec['hubitat2prom_venv'],
        ],
      }

      exec { 'hubitat2prom_initial_config_sync':
        command  => "test ! -r ${config_deploy_key_path} || ${sync_script} --no-restart",
        creates  => "${config_repo_dir}/.git",
        provider => 'shell',
        require  => [
          File[$sync_script],
          Exec['hubitat2prom_seed_runtime_app'],
        ],
      }

      file { '/etc/systemd/system/hubitat2prom-sync.service':
        ensure  => file,
        owner   => 'root',
        group   => 'root',
        mode    => '0644',
        content => epp('homelab/hubitat2prom-sync.service.epp', {
          'sync_script' => $sync_script,
        }),
        require => File[$sync_script],
        notify  => Homelab::Systemd_reload['hubitat2prom'],
      }

      file { '/etc/systemd/system/hubitat2prom-sync.timer':
        ensure  => file,
        owner   => 'root',
        group   => 'root',
        mode    => '0644',
        content => epp('homelab/generic.timer.epp', {
          'description'          => 'Periodically check GitHub for hubitat2prometheus updates',
          'managed_by'           => 'homelab::hubitat2prom',
          'on_boot_sec'          => '2min',
          'interval'             => $config_sync_interval,
          'randomized_delay_sec' => '15s',
          'persistent'           => true,
        }),
        require => File['/etc/systemd/system/hubitat2prom-sync.service'],
        notify  => [
          Homelab::Systemd_reload['hubitat2prom'],
          Service['hubitat2prom-sync.timer'],
        ],
      }

      service { 'hubitat2prom-sync.timer':
        ensure  => $config_autodeploy ? { true => running, default => stopped },
        enable  => $config_autodeploy,
        require => [
          File['/etc/systemd/system/hubitat2prom-sync.service'],
          File['/etc/systemd/system/hubitat2prom-sync.timer'],
          Homelab::Systemd_reload['hubitat2prom'],
        ],
      }
    }

    file { '/etc/systemd/system/hubitat2prom@.service':
      ensure  => file,
      owner   => 'root',
      group   => 'root',
      mode    => '0644',
      content => epp('homelab/hubitat2prom.service.epp', {
        'runtime_dir' => $runtime_dir,
        'venv_dir'    => $venv_dir,
        'env_dir'     => $env_dir,
      }),
      require => [
        Exec['hubitat2prom_venv'],
        File["${runtime_dir}/templates"],
      ],
      notify  => Homelab::Systemd_reload['hubitat2prom'],
    }

    $sync_req = $overlay_active ? {
      true    => [Exec['hubitat2prom_initial_config_sync']],
      default => [],
    }

    $instances.each |$name, $cfg| {
      $env_file   = "${env_dir}/${name}.env"
      $shared_hub = $homelab::hubitat_hubs[$name] ? {
        Hash    => $homelab::hubitat_hubs[$name],
        default => {},
      }
      $hub_url           = $cfg['hub_url'] ? { String[1] => $cfg['hub_url'], default => $shared_hub['url'] }
      $hub_username      = $cfg['username'] ? { String[1] => $cfg['username'], default => $shared_hub['username'] }
      $hub_password      = $cfg['password'] ? { String[1] => $cfg['password'], default => $shared_hub['password'] }
      $rt_stats_override = $cfg['runtime_stats_enabled']
      $rt_stats_shared   = $shared_hub['stats_enabled']
      $rt_stats_enabled  = ($rt_stats_override != undef) ? {
        true    => ($rt_stats_override == true),
        default => ($rt_stats_shared == true),
      }
      $rt_stats_ttl      = $cfg['runtime_stats_ttl'] ? { Integer => $cfg['runtime_stats_ttl'], default => $runtime_stats_ttl }

      file { $env_file:
        ensure    => file,
        owner     => 'root',
        group     => 'homelab',
        mode      => '0640',
        show_diff => false,
        content   => epp('homelab/hubitat2prom.env.epp', {
          'uri'                   => $cfg['uri'],
          'token'                 => $cfg['token'],
          'metrics'               => $cfg['metrics'],
          'bind_addr'             => $bind_addr,
          'port'                  => $cfg['port'],
          'workers'               => $workers,
          'runtime_stats_enabled' => $rt_stats_enabled,
          'runtime_stats_ttl'     => $rt_stats_ttl,
          'hub_url'               => $hub_url,
          'hub_username'          => $hub_username,
          'hub_password'          => $hub_password,
        }),
        require   => File[$env_dir],
        notify    => Service["hubitat2prom@${name}"],
      }

      service { "hubitat2prom@${name}":
        ensure    => running,
        enable    => true,
        require   => [
          File['/etc/systemd/system/hubitat2prom@.service'],
          File[$env_file],
          Homelab::Systemd_reload['hubitat2prom'],
          Exec['hubitat2prom_venv'],
          Exec['hubitat2prom_seed_runtime_app'],
        ] + $sync_req,
        subscribe => File['/etc/systemd/system/hubitat2prom@.service'],
      }

      $inst_cidrs = $cfg['allowed_cidrs'] ? { undef => [], default => $cfg['allowed_cidrs'] }
      homelab::firewall_rule { "hubitat2prom_${name}":
        port          => $cfg['port'],
        allowed_cidrs => $inst_cidrs,
        comment       => "hubitat2prom (${name})",
      }
    }
  }
}
