# Declarative periodic job managed by systemd (.service + .timer).
#
# Supports three source types (when exec_command is not provided):
#   - local:         { type => 'local', path => '/abs/path/to/script' }
#   - git:           { type => 'git', repo_url => '...', entrypoint => '...',
#                      branch => 'main', auto_pull => true, install_dir => '...',
#                      deploy_key_content => '...', ssh_known_hosts => [...] }
#   - existing_repo: { type => 'existing_repo', repo_dir => '/abs/repo',
#                      entrypoint => '...', auto_pull => false }
define homelab::job (
  Boolean                          $enabled               = true,
  Optional[String[1]]              $unit_name             = undef,
  String[1]                        $description           = "Homelab job (${title})",
  String[1]                        $managed_by            = 'homelab::jobs',
  Hash                             $source                = {},
  Optional[String[1]]              $exec_command          = undef,
  Optional[String[1]]              $on_calendar           = undef,
  Optional[String[1]]              $interval              = undef,
  String[1]                        $on_boot_sec           = '2min',
  String[1]                        $randomized_delay_sec  = '1min',
  Boolean                          $persistent            = true,
  Array[String[1]]                 $args                  = [],
  Hash[String[1], String]          $env                   = {},
  String[1]                        $user                  = 'root',
  Optional[String[1]]              $working_dir           = undef,
  Integer[1]                       $timeout_sec           = 600,
  Optional[Integer[-20, 19]]       $nice                  = undef,
  Optional[String[1]]              $io_scheduling_class   = undef,
  Boolean                          $protect_home          = false,
  Boolean                          $protect_system_strict = false,
  Array[String[1]]                 $read_write_paths      = [],
  Array[String[1]]                 $after_units           = ['network-online.target'],
  Array[String[1]]                 $wants_units           = ['network-online.target'],
  Array[Any]                       $extra_require         = [],
) {
  $effective_unit = $unit_name ? {
    undef   => "homelab-job-${title}",
    default => $unit_name,
  }
  $service_unit = "/etc/systemd/system/${effective_unit}.service"
  $timer_unit   = "/etc/systemd/system/${effective_unit}.timer"
  $job_cfg_dir  = "/etc/homelab/jobs/${title}"
  $env_file     = "${job_cfg_dir}/job.env"
  $runner_bin   = "/usr/local/sbin/${effective_unit}-runner"

  if $enabled {
    if ($on_calendar == undef and $interval == undef) or ($on_calendar != undef and $interval != undef) {
      fail("homelab::job[${title}]: specify exactly one of 'on_calendar' (OnCalendar) or 'interval' (OnUnitActiveSec).")
    }

    if $exec_command == undef {
      $src_type = $source['type'] ? {
        undef   => '',
        default => $source['type'],
      }
      if !($src_type in ['local', 'git', 'existing_repo']) {
        fail("homelab::job[${title}]: source.type must be one of 'local', 'git', or 'existing_repo' (got '${src_type}').")
      }

      if $src_type == 'local' {
        if !($source['path'] =~ String[1]) {
          fail("homelab::job[${title}]: source.path is required when source.type is 'local'.")
        }
        $local_path      = $source['path']
        $repo_url        = undef
        $repo_branch     = undef
        $repo_dir        = undef
        $entrypoint      = undef
        $auto_pull       = false
        $deploy_key_path = undef
        $known_hosts_f   = undef
        $eff_working_dir = $working_dir
      } elsif $src_type == 'existing_repo' {
        if !($source['repo_dir'] =~ String[1]) or !($source['entrypoint'] =~ String[1]) {
          fail("homelab::job[${title}]: source.repo_dir and source.entrypoint are required when source.type is 'existing_repo'.")
        }
        $local_path      = undef
        $repo_url        = undef
        $repo_branch     = undef
        $repo_dir        = $source['repo_dir']
        $entrypoint      = $source['entrypoint']
        $auto_pull       = $source['auto_pull'] ? { true => true, default => false }
        $deploy_key_path = undef
        $known_hosts_f   = undef
        $eff_working_dir = $working_dir ? { undef => $repo_dir, default => $working_dir }
      } else {
        if !($source['repo_url'] =~ String[1]) or !($source['entrypoint'] =~ String[1]) {
          fail("homelab::job[${title}]: source.repo_url and source.entrypoint are required when source.type is 'git'.")
        }
        $local_path  = undef
        $repo_url    = $source['repo_url']
        $repo_branch = $source['branch'] ? { String[1] => $source['branch'], default => 'main' }
        $repo_dir    = $source['install_dir'] ? { String[1] => $source['install_dir'], default => "${homelab::base_dir}/jobs/${title}/repo" }
        $entrypoint  = $source['entrypoint']
        $auto_pull   = $source['auto_pull'] ? { false => false, default => true }
        $eff_working_dir = $working_dir ? { undef => $repo_dir, default => $working_dir }

        file { $job_cfg_dir:
          ensure  => directory,
          owner   => 'root',
          group   => 'root',
          mode    => '0750',
          require => File['/etc/homelab/jobs'],
        }

        if $source['ssh_known_hosts'] =~ Array[String[1]] and $source['ssh_known_hosts'].length > 0 {
          $known_hosts_f = "${job_cfg_dir}/git_known_hosts"
          file { $known_hosts_f:
            ensure  => file,
            owner   => 'root',
            group   => 'root',
            mode    => '0644',
            content => "${source['ssh_known_hosts'].join("\n")}\n",
            require => File[$job_cfg_dir],
          }
        } else {
          $known_hosts_f = "${job_cfg_dir}/git_known_hosts"
          file { $known_hosts_f:
            ensure  => file,
            owner   => 'root',
            group   => 'root',
            mode    => '0644',
            content => "github.com ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAIOMqqnkVzrm0SdG6UOoqKLsabgH5C9okWi0dh2l9GKJl\n",
            require => File[$job_cfg_dir],
          }
        }

        if $source['deploy_key_content'] =~ String[1] {
          $deploy_key_path = "${job_cfg_dir}/deploy_key"
          file { $deploy_key_path:
            ensure    => file,
            owner     => 'root',
            group     => 'root',
            mode      => '0600',
            show_diff => false,
            content   => "${source['deploy_key_content']}\n",
            require   => File[$job_cfg_dir],
          }
        } elsif $source['deploy_key_path'] =~ String[1] {
          $deploy_key_path = $source['deploy_key_path']
        } else {
          $deploy_key_path = undef
        }
      }

      file { $runner_bin:
        ensure  => file,
        owner   => 'root',
        group   => 'root',
        mode    => '0750',
        content => epp('homelab/job-runner.sh.epp', {
          'job_name'         => $title,
          'source_type'      => $src_type,
          'local_path'       => $local_path,
          'repo_url'         => $repo_url,
          'repo_branch'      => $repo_branch,
          'repo_dir'         => $repo_dir,
          'entrypoint'       => $entrypoint,
          'auto_pull'        => $auto_pull,
          'deploy_key_path'  => $deploy_key_path,
          'known_hosts_file' => $known_hosts_f,
          'args'             => $args,
        }),
      }

      $effective_exec = $runner_bin
      $runner_req     = [File[$runner_bin]]
    } else {
      $effective_exec  = $exec_command
      $eff_working_dir = $working_dir
      $runner_req      = []
    }

    if $env.length > 0 {
      if !defined(File[$job_cfg_dir]) {
        file { $job_cfg_dir:
          ensure  => directory,
          owner   => 'root',
          group   => 'root',
          mode    => '0750',
          require => File['/etc/homelab/jobs'],
        }
      }
      $env_lines = $env.map |$k, $v| {
        $esc = regsubst($v, "'", "'\"'\"'", 'G')
        "${k}='${esc}'"
      }
      file { $env_file:
        ensure    => file,
        owner     => 'root',
        group     => 'root',
        mode      => '0600',
        show_diff => false,
        content   => "# Managed by Puppet (${managed_by})\n${env_lines.join("\n")}\n",
        require   => File[$job_cfg_dir],
      }
      $effective_env_file = $env_file
      $env_req            = [File[$env_file]]
    } else {
      file { $env_file:
        ensure => absent,
      }
      $effective_env_file = undef
      $env_req            = []
    }

    file { $service_unit:
      ensure  => file,
      owner   => 'root',
      group   => 'root',
      mode    => '0644',
      content => epp('homelab/job.service.epp', {
        'description'           => $description,
        'exec_start'            => $effective_exec,
        'managed_by'            => $managed_by,
        'user'                  => $user,
        'working_dir'           => $eff_working_dir,
        'env_file'              => $effective_env_file,
        'timeout_sec'           => $timeout_sec,
        'nice'                  => $nice,
        'io_scheduling_class'   => $io_scheduling_class,
        'protect_home'          => $protect_home,
        'protect_system_strict' => $protect_system_strict,
        'read_write_paths'      => $read_write_paths,
        'after_units'           => $after_units,
        'wants_units'           => $wants_units,
      }),
      require => $runner_req + $env_req + $extra_require,
      notify  => Homelab::Systemd_reload["job_${title}"],
    }

    file { $timer_unit:
      ensure  => file,
      owner   => 'root',
      group   => 'root',
      mode    => '0644',
      content => epp('homelab/generic.timer.epp', {
        'description'          => "${description} timer",
        'managed_by'           => $managed_by,
        'schedule'             => $on_calendar,
        'interval'             => $interval,
        'on_boot_sec'          => $on_calendar ? { undef => $on_boot_sec, default => undef },
        'randomized_delay_sec' => $randomized_delay_sec,
        'persistent'           => $persistent,
      }),
      require => File[$service_unit],
      notify  => [
        Homelab::Systemd_reload["job_${title}"],
        Service["${effective_unit}.timer"],
      ],
    }

    homelab::systemd_reload { "job_${title}": }

    service { "${effective_unit}.timer":
      ensure  => running,
      enable  => true,
      require => [
        File[$service_unit],
        File[$timer_unit],
        Homelab::Systemd_reload["job_${title}"],
      ],
    }
  } else {
    service { "${effective_unit}.timer":
      ensure => stopped,
      enable => false,
    }

    file { [$runner_bin, $env_file]:
      ensure => absent,
    }
  }
}
