# Runs an external Hubitat Elevation static & live behavioral diagnostics suite
# (e.g., run_diagnostics.py auditing the local hubitat-export Git checkout
# against local VictoriaMetrics and VictoriaLogs) on systemd timers, one job
# per configured hub instance.
#
# All instances share a single checkout of the engine repo ($install_dir) and
# optional private site config repo ($site_install_dir).
#
# Publishes per-instance Prometheus textfile metrics for node_exporter, pushes
# detailed per-check failure notifications to Alertmanager (auto-resolving when
# clear), and integrates with homelab-smoke-test and the `homelab` CLI.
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
  Boolean $auto_pull                           = true,
  String[1] $run_schedule                      = '*-*-* 03,09,15,21:30:00',
  String[1] $config_dir                        = '/var/lib/homelab-hubitat-export/repo',
  Enum['all', 'static', 'behavioral'] $mode    = 'all',
  String[1] $window                            = '48h',
  String[1] $step                              = '2m',
  Integer[1] $max_age_hours                    = 12,
  Boolean $alert_on_fail                       = true,
  Enum['critical', 'warning', 'info'] $alert_severity = 'warning',
  Array[String[1]] $ignored_checks             = [],
  Hash[String[1], Hash] $instances             = {},
  Array[String[1]] $ssh_known_hosts            = [
    'github.com ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAIOMqqnkVzrm0SdG6UOoqKLsabgH5C9okWi0dh2l9GKJl',
  ],
) {
  $config_root      = '/etc/homelab/hubitat-diagnostics'
  $known_hosts_file = "${config_root}/git_known_hosts"
  $state_dir        = '/var/lib/homelab-hubitat-diagnostics'
  $textfile_dir     = '/var/lib/prometheus/node-exporter'
  $runner_script    = '/usr/local/sbin/homelab-hubitat-diagnostics'

  $vm_port          = $homelab::victoriametrics::port
  $vl_enabled       = $homelab::victorialogs::enabled
  $vl_port          = $homelab::victorialogs::port
  $am_enabled       = $homelab::alertmanager::enabled
  $am_port          = $homelab::alertmanager::port
  $local_scheme     = $homelab::local_scheme
  $local_domain     = $homelab::local_domain

  $active_instances = $instances.filter |$_, $cfg| { $cfg['enabled'] != false }
  $active           = $enabled and ($repo_url != undef) and ($active_instances.length > 0)
  $default_inst_name = keys($active_instances)[0]
  $status_file       = $default_inst_name ? {
    undef   => "${state_dir}/latest.json",
    default => "${state_dir}/${default_inst_name}.json",
  }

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

    $default_config_file = $default_inst_name ? {
      undef   => "${config_root}/config.json",
      default => "${config_root}/${default_inst_name}.json",
    }

    file { $runner_script:
      ensure  => file,
      owner   => 'root',
      group   => 'root',
      mode    => '0750',
      content => epp('homelab/hubitat-diagnostics.py.epp', {
        'config_file' => $default_config_file,
      }),
      require => [
        File[$known_hosts_file],
        File[$state_dir],
      ],
    }

    $instances.each |$inst_name, $icfg| {
      $inst_enabled          = $icfg['enabled'] ? { undef => true, default => $icfg['enabled'] }
      $inst_config_file      = "${config_root}/${inst_name}.json"
      $inst_status_file      = "${state_dir}/${inst_name}.json"
      $inst_textfile_path    = "${textfile_dir}/hubitat_diagnostics_${inst_name}.prom"
      $inst_config_branch    = $icfg['config_branch'] ? { undef => $inst_name, default => $icfg['config_branch'] }
      $inst_site_config_file = $icfg['site_config_file'] ? { undef => "sites/${inst_name}/site.json", default => $icfg['site_config_file'] }
      $inst_checks_dir       = $icfg['checks_dir'] ? { undef => '', default => $icfg['checks_dir'] }
      $inst_run_schedule     = $icfg['run_schedule'] ? { undef => $run_schedule, default => $icfg['run_schedule'] }
      $inst_mode             = $icfg['mode'] ? { undef => $mode, default => $icfg['mode'] }
      $inst_window           = $icfg['window'] ? { undef => $window, default => $icfg['window'] }
      $inst_step             = $icfg['step'] ? { undef => $step, default => $icfg['step'] }
      $inst_alert_on_fail    = $icfg['alert_on_fail'] ? { undef => $alert_on_fail, default => $icfg['alert_on_fail'] }
      $inst_alert_severity   = $icfg['alert_severity'] ? { undef => $alert_severity, default => $icfg['alert_severity'] }
      $inst_ignored_checks   = $icfg['ignored_checks'] ? { undef => $ignored_checks, default => $icfg['ignored_checks'] }

      $inst_cfg = {
        'hub'                  => $inst_name,
        'repo_url'             => $repo_url,
        'repo_branch'          => $repo_branch,
        'install_dir'          => $install_dir,
        'entrypoint'           => $entrypoint,
        'deploy_key_path'      => $deploy_key_path,
        'site_repo_url'        => $site_repo_url,
        'site_repo_branch'     => $site_repo_branch,
        'site_install_dir'     => $site_install_dir,
        'site_deploy_key_path' => $site_deploy_key_content ? { undef => $deploy_key_path, default => $site_deploy_key_path },
        'site_config_file'     => $inst_site_config_file,
        'checks_dir'           => $inst_checks_dir,
        'known_hosts_file'     => $known_hosts_file,
        'auto_pull'            => $auto_pull,
        'config_dir'           => $config_dir,
        'config_branch'        => $inst_config_branch,
        'mode'                 => $inst_mode,
        'window'               => $inst_window,
        'step'                 => $inst_step,
        'max_age_hours'        => $max_age_hours,
        'vm_url'               => "http://127.0.0.1:${vm_port}",
        'vl_url'               => $vl_enabled ? { true => "http://127.0.0.1:${vl_port}", default => undef },
        'alertmanager_url'     => $am_enabled ? { true => "http://127.0.0.1:${am_port}", default => undef },
        'alert_on_fail'        => $inst_alert_on_fail,
        'alert_severity'       => $inst_alert_severity,
        'ignored_checks'       => $inst_ignored_checks,
        'status_file'          => $inst_status_file,
        'textfile_path'        => $inst_textfile_path,
        'local_scheme'         => $local_scheme,
        'local_domain'         => $local_domain,
      }

      file { $inst_config_file:
        ensure  => $inst_enabled ? { true => file, default => absent },
        owner   => 'root',
        group   => 'root',
        mode    => '0640',
        content => inline_template("<%= require 'json'; JSON.pretty_generate(scope['inst_cfg']) %>\n"),
        require => File[$config_root],
      }

      if ! $inst_enabled {
        file { $inst_textfile_path:
          ensure => absent,
        }
      }

      homelab::job { "hubitat_diagnostics_${inst_name}":
        enabled               => $active and $inst_enabled,
        unit_name             => "homelab-hubitat-diagnostics-${inst_name}",
        description           => "Run Hubitat Elevation diagnostics suite (${inst_name})",
        managed_by            => 'homelab::hubitat_diagnostics',
        exec_command          => "${runner_script} --config ${inst_config_file}",
        on_calendar           => $inst_run_schedule,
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
        extra_require         => [File[$runner_script], File[$inst_config_file]],
      }
    }
  } else {
    $instances.each |$inst_name, $_| {
      homelab::job { "hubitat_diagnostics_${inst_name}":
        enabled   => false,
        unit_name => "homelab-hubitat-diagnostics-${inst_name}",
      }

      file { ["${config_root}/${inst_name}.json", "${textfile_dir}/hubitat_diagnostics_${inst_name}.prom"]:
        ensure => absent,
      }
    }

    if $deploy_key_content != undef {
      file { $deploy_key_path:
        ensure => absent,
      }
    }

    if $site_deploy_key_content != undef {
      file { $site_deploy_key_path:
        ensure => absent,
      }
    }
  }
}
