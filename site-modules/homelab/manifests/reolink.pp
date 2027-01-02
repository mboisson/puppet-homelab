# Polls one or more Reolink Home Hubs, NVRs, or standalone cameras via their
# local HTTP/HTTPS JSON API (/cgi-bin/api.cgi) on a periodic systemd timer (via
# homelab::job) and exports Prometheus textfile metrics for node_exporter /
# VictoriaMetrics / Grafana:
#   - Per-target reachability, model, firmware & hardware metadata
#   - Storage (HDD / SD / microSD) status, capacity, free space & used ratio
#   - Per-channel camera online status, model, firmware & optional recording state
#
# Supports either a single Home Hub/NVR or multiple independent cameras via
# `homelab::reolink::instances` (deep-merged from secrets.eyaml).
#
# Toggling homelab::reolink::enabled to false stops and disables the timer and
# removes runtime config and textfile metrics cleanly.
class homelab::reolink (
  Boolean $enabled                       = false,
  String[1] $default_username            = 'admin',
  Optional[String[1]] $default_password  = undef,
  String[1] $interval                    = '2min',
  Integer[5, 60] $timeout_sec            = 15,
  Integer[1, 99] $storage_warn_pct       = 90,
  Hash[String[1], Hash] $instances       = {},
) {
  $config_dir    = '/etc/homelab'
  $config_file   = "${config_dir}/reolink.json"
  $poller_bin    = '/usr/local/sbin/homelab-reolink-stats'
  $textfile_dir  = '/var/lib/prometheus/node-exporter'
  $textfile_path = "${textfile_dir}/reolink.prom"

  $configured_instances = $instances.filter |$_, $cfg| {
    $eff_pass = $cfg['password'] ? { undef => $default_password, default => $cfg['password'] }
    ($cfg['enabled'] != false) and ($cfg['host'] =~ String[1]) and ($eff_pass =~ String[1]) and ($eff_pass !~ /^REPLACE_/)
  }
  $active = $enabled and ($configured_instances.length > 0)

  if $enabled {
    file { $config_file:
      ensure    => file,
      owner     => 'root',
      group     => 'root',
      mode      => '0600',
      show_diff => false,
      content   => template('homelab/reolink.json.erb'),
      require   => File[$config_dir],
    }

    file { $poller_bin:
      ensure  => file,
      owner   => 'root',
      group   => 'root',
      mode    => '0750',
      content => epp('homelab/reolink-stats.py.epp', {
        'config_file'   => $config_file,
        'textfile_path' => $textfile_path,
      }),
      require => File[$config_file],
    }

    if !$active {
      notify { 'homelab_reolink_incomplete_config':
        message => 'homelab::reolink is enabled, but no instance has both host and password configured; homelab-reolink-stats.timer left stopped.',
      }
    }

    homelab::job { 'reolink_stats':
      enabled               => $active,
      unit_name             => 'homelab-reolink-stats',
      description           => 'Periodic Reolink Home Hub/NVR/camera API health poller',
      managed_by            => 'homelab::reolink',
      exec_command          => $poller_bin,
      interval              => $interval,
      on_boot_sec           => '1min',
      randomized_delay_sec  => '15s',
      persistent            => false,
      timeout_sec           => 60,
      nice                  => 10,
      io_scheduling_class   => 'idle',
      protect_home          => true,
      protect_system_strict => true,
      read_write_paths      => [$textfile_dir],
      after_units           => ['network-online.target'],
      wants_units           => ['network-online.target'],
      extra_require         => [File[$poller_bin]],
    }
  } else {
    homelab::job { 'reolink_stats':
      enabled   => false,
      unit_name => 'homelab-reolink-stats',
    }

    file { [$config_file, $textfile_path]:
      ensure => absent,
    }
  }
}
