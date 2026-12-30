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

  homelab::systemd_reload { 'hubitat_diagnostics': }

  if $enabled {
    file { [$config_root, $state_dir, $install_dir]:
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

    file { '/etc/systemd/system/homelab-hubitat-diagnostics.service':
      ensure  => file,
      owner   => 'root',
      group   => 'root',
      mode    => '0644',
      content => epp('homelab/hubitat-diagnostics.service.epp', {
        'runner_script' => $runner_script,
        'install_dir'   => $install_dir,
        'state_dir'     => $state_dir,
        'textfile_dir'  => $textfile_dir,
      }),
      require => File[$runner_script],
      notify  => Homelab::Systemd_reload['hubitat_diagnostics'],
    }

    file { '/etc/systemd/system/homelab-hubitat-diagnostics.timer':
      ensure  => file,
      owner   => 'root',
      group   => 'root',
      mode    => '0644',
      content => epp('homelab/hubitat-diagnostics.timer.epp', {
        'schedule' => $run_schedule,
      }),
      require => File['/etc/systemd/system/homelab-hubitat-diagnostics.service'],
      notify  => [
        Homelab::Systemd_reload['hubitat_diagnostics'],
        Service['homelab-hubitat-diagnostics.timer'],
      ],
    }

    service { 'homelab-hubitat-diagnostics.timer':
      ensure  => $active ? { true => running, default => stopped },
      enable  => $active,
      require => [
        File['/etc/systemd/system/homelab-hubitat-diagnostics.service'],
        File['/etc/systemd/system/homelab-hubitat-diagnostics.timer'],
        Homelab::Systemd_reload['hubitat_diagnostics'],
      ],
    }
  } else {
    service { 'homelab-hubitat-diagnostics.timer':
      ensure => stopped,
      enable => false,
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
