# Declarative periodic jobs (local scripts, git-backed repos, or existing
# repository checkouts) scheduled as systemd timers and exposed through the
# `homelab jobs` CLI and `homelab-smoke-test`.
class homelab::jobs (
  Boolean               $enabled = true,
  Hash[String[1], Hash] $jobs    = {},
) {
  $jobs_cfg_dir = '/etc/homelab/jobs'
  $jobs_base    = "${homelab::base_dir}/jobs"
  $jobs_list_f  = "${jobs_cfg_dir}/jobs.json"

  file { [$jobs_cfg_dir, $jobs_base]:
    ensure  => directory,
    owner   => 'root',
    group   => 'root',
    mode    => '0750',
    require => File['/etc/homelab'],
  }

  $active_jobs = $enabled ? {
    true    => $jobs.filter |$_, $cfg| { $cfg['enabled'] != false },
    default => {},
  }

  $jobs_manifest = $active_jobs.reduce({}) |$memo, $pair| {
    $name = $pair[0]
    $cfg  = $pair[1]
    $unit = $cfg['unit_name'] ? {
      String[1] => $cfg['unit_name'],
      default   => "homelab-job-${name}",
    }
    $memo + {
      $name => {
        'unit'        => $unit,
        'description' => $cfg['description'] ? { String[1] => $cfg['description'], default => "Homelab job (${name})" },
        'schedule'    => $cfg['on_calendar'] ? { String[1] => $cfg['on_calendar'], default => $cfg['schedule'] },
        'interval'    => $cfg['interval'],
      },
    }
  }

  file { $jobs_list_f:
    ensure  => file,
    owner   => 'root',
    group   => 'root',
    mode    => '0644',
    content => template('homelab/jobs-manifest.json.erb'),
    require => File[$jobs_cfg_dir],
  }

  $jobs.each |$name, $cfg| {
    $job_enabled = $enabled and ($cfg['enabled'] != false)
    homelab::job { $name:
      enabled               => $job_enabled,
      unit_name             => $cfg['unit_name'],
      description           => $cfg['description'] ? { String[1] => $cfg['description'], default => "Homelab job (${name})" },
      source                => $cfg['source'] ? { Hash => $cfg['source'], default => {} },
      on_calendar           => $cfg['on_calendar'] ? { String[1] => $cfg['on_calendar'], default => $cfg['schedule'] },
      interval              => $cfg['interval'],
      on_boot_sec           => $cfg['on_boot_sec'] ? { String[1] => $cfg['on_boot_sec'], default => '2min' },
      randomized_delay_sec  => $cfg['randomized_delay_sec'] ? { String[1] => $cfg['randomized_delay_sec'], default => '1min' },
      persistent            => $cfg['persistent'] ? { Boolean => $cfg['persistent'], default => true },
      args                  => $cfg['args'] ? { Array[String[1]] => $cfg['args'], default => [] },
      env                   => $cfg['env'] ? { Hash[String[1], String] => $cfg['env'], default => {} },
      user                  => $cfg['user'] ? { String[1] => $cfg['user'], default => 'root' },
      working_dir           => $cfg['working_dir'],
      timeout_sec           => $cfg['timeout_sec'] ? { Integer[1] => $cfg['timeout_sec'], default => 600 },
      nice                  => $cfg['nice'],
      io_scheduling_class   => $cfg['io_scheduling_class'],
      protect_home          => $cfg['protect_home'] ? { true => true, default => false },
      protect_system_strict => $cfg['protect_system_strict'] ? { true => true, default => false },
      read_write_paths      => $cfg['read_write_paths'] ? { Array[String[1]] => $cfg['read_write_paths'], default => [] },
      after_units           => $cfg['after_units'] ? { Array[String[1]] => $cfg['after_units'], default => ['network-online.target'] },
      wants_units           => $cfg['wants_units'] ? { Array[String[1]] => $cfg['wants_units'], default => ['network-online.target'] },
    }
  }
}
