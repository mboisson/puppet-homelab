# Runs an external Hubitat Elevation static & live behavioral diagnostics suite
# (e.g., run_diagnostics.py auditing the local hubitat-export Git checkout
# against local VictoriaMetrics and VictoriaLogs) on a systemd timer.
#
# Publishes Prometheus textfile metrics for node_exporter, pushes detailed
# per-check failure notifications to Alertmanager (auto-resolving when clear),
# and integrates with homelab-smoke-test and the `homelab hubitat-diag` CLI.
#
# Toggling homelab::hubitat_diagnostics::enabled to false stops and disables
# the timer and removes runtime config, metrics, and deploy key while preserving
# /opt/hubitat-diagnostics and /var/lib/homelab-hubitat-diagnostics on disk.
class homelab::hubitat_diagnostics (
  Boolean $enabled                             = false,
  Optional[String[1]] $repo_url                = undef,
  String[1] $repo_branch                       = 'main',
  String[1] $install_dir                       = '/opt/hubitat-diagnostics',
  String[1] $entrypoint                        = 'run_diagnostics.py',
  String[1] $deploy_key_path                   = '/etc/homelab/hubitat-diagnostics/deploy_key',
  Optional[String[1]] $deploy_key_content      = undef,
  Optional[String[1]] $site_repo_url           = undef,
  String[1] $site_repo_branch                  = 'main',
  String[1] $site_install_dir                  = '/opt/hubitat-diagnostics-config',
  String[1] $site_deploy_key_path              = '/etc/homelab/hubitat-diagnostics/site_deploy_key',
  Optional[String[1]] $site_deploy_key_content = undef,
  String[1] $site_config_file                  = 'site.json',
  String[1] $checks_dir                        = 'checks',
  Boolean $auto_pull                           = true,
  String[1] $run_schedule                      = '*-*-* 03,09,15,21:30:00',
  String[1] $config_dir                        = '/var/lib/homelab-hubitat-export/repo',
  Optional[String[1]] $config_branch           = undef,
  Enum['all', 'static', 'behavioral'] $mode    = 'all',
  String[1] $window                            = '48h',
  String[1] $step                              = '2m',
  Integer[1] $max_age_hours                    = 12,
  Boolean $alert_on_fail                       = true,
  Enum['critical', 'warning', 'info'] $alert_severity = 'warning',
  Array[String[1]] $ignored_checks             = [],
  Array[String[1]] $ssh_known_hosts            = [
    'github.com ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAIOMqqnkVzrm0SdG6UOoqKLsabgH5C9okWi0dh2l9GKJl',
  ],
) {
  $config_root      = '/etc/homelab/hubitat-diagnostics'
  $config_file      = "${config_root}/config.json"
  $known_hosts_file = "${config_root}/git_known_hosts"
  $state_dir        = '/var/lib/homelab-hubitat-diagnostics'
  $status_file      = "${state_dir}/latest.json"
  $textfile_dir     = '/var/lib/prometheus/node-exporter'
  $textfile_path    = "${textfile_dir}/hubitat_diagnostics.prom"
  $runner_script    = '/usr/local/sbin/homelab-hubitat-diagnostics'

  $vm_port          = $homelab::victoriametrics::port
  $vl_enabled       = $homelab::victorialogs::enabled
  $vl_port          = $homelab::victorialogs::port
  $am_enabled       = $homelab::alertmanager::enabled
  $am_port          = $homelab::alertmanager::port
  $local_scheme     = $homelab::local_scheme
  $local_domain     = $homelab::local_domain

  $active           = $enabled and ($repo_url != undef)

  if $enabled {
    $managed_dirs = $site_repo_url ? {
      undef   => [$config_root, $state_dir, $install_dir],
      default => [$config_root, $state_dir, $install_dir, $site_install_dir],
    }

    file { $managed_dirs:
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
      require => File[$config_root],
    }

    if $deploy_key_content != undef {
      file { $deploy_key_path:
        ensure    => file,
        owner     => 'root',
        group     => 'root',
        mode      => '0600',
        show_diff => false,
        content   => "${deploy_key_content}\n",
        require   => File[$config_root],
      }
    }

    if $site_deploy_key_content != undef {
      file { $site_deploy_key_path:
        ensure    => file,
        owner     => 'root',
        group     => 'root',
        mode      => '0600',
        show_diff => false,
        content   => "${site_deploy_key_content}\n",
        require   => File[$config_root],
      }
    }

    file { $config_file:
      ensure  => file,
      owner   => 'root',
      group   => 'root',
      mode    => '0640',
      content => template('homelab/hubitat-diagnostics.json.erb'),
      require => File[$config_root],
    }

    file { $runner_script:
      ensure  => file,
      owner   => 'root',
      group   => 'root',
      mode    => '0750',
      content => epp('homelab/hubitat-diagnostics.py.epp', {
        'config_file' => $config_file,
      }),
      require => [
        File[$config_file],
        File[$known_hosts_file],
        File[$state_dir],
      ],
    }

    homelab::job { 'hubitat_diagnostics':
      enabled               => $active,
      unit_name             => 'homelab-hubitat-diagnostics',
      description           => 'Run Hubitat Elevation static and behavioral diagnostics suite',
      managed_by            => 'homelab::hubitat_diagnostics',
      exec_command          => $runner_script,
      on_calendar           => $run_schedule,
      randomized_delay_sec  => '2m',
      persistent            => true,
      nice                  => 10,
      io_scheduling_class   => 'idle',
      protect_home          => true,
      protect_system_strict => true,
      read_write_paths      => $site_repo_url ? {
        undef   => [$install_dir, $state_dir, $textfile_dir, '/run/lock'],
        default => [$install_dir, $site_install_dir, $state_dir, $textfile_dir, '/run/lock'],
      },
      after_units           => ['network-online.target', 'victoriametrics.service'],
      wants_units           => ['network-online.target'],
      extra_require         => [File[$runner_script]],
    }
  } else {
    homelab::job { 'hubitat_diagnostics':
      enabled   => false,
      unit_name => 'homelab-hubitat-diagnostics',
    }

    file { [$config_file, $textfile_path]:
      ensure => absent,
    }

    if $deploy_key_content != undef {
      file { $deploy_key_path:
        ensure => absent,
      }
    }
  }
}
