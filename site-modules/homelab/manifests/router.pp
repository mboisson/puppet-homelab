# Integrates an ASUS AsusWRT router over key-only LAN SSH:
#   - 1-minute lightweight telemetry exporter (WAN/LAN/VPN bytes & drops, CPU & Wi-Fi
#     radio temps, RAM, uptime, Wi-Fi clients, WireGuard/OpenVPN status, DHCP leases)
#   - Nightly encrypted router config backups (nvram.cfg, nvram-show.txt, /jffs)
#     folded into homelab-backup -> Restic
#   - Cached DHCP lease hostname enrichment for homelab-lan-watch
#   - Daily security & firmware update audit (UPnP, WAN HTTP/SSH, VSERVER port
#     forwards, and firmware update notifications)
#
# All hooks gracefully no-op until the dedicated Ed25519 SSH private key is
# configured via homelab::router::ssh_key_content in secrets.eyaml (or placed
# manually at $ssh_key_path).
class homelab::router (
  Boolean $enabled                             = false,
  String[1] $host                              = '192.168.1.1',
  String[1] $local_host                        = 'router',
  Integer[1, 65535] $ssh_port                  = 22,
  String[1] $ssh_user                          = 'admin',
  String[1] $ssh_key_path                      = '/etc/homelab/router_ssh_key',
  Optional[String[1]] $ssh_key_content         = undef,
  Optional[String[1]] $ssh_host_key            = undef,
  Boolean $use_forced_command                  = true,
  Boolean $enable_stats                        = true,
  String[1] $stats_interval                    = '1min',
  Boolean $enable_backup                       = true,
  Boolean $enable_audit                        = true,
  Boolean $enable_lan_watch_leases             = true,
  Array[String[1]] $allowed_vserver_ports      = [],
  Array[String[1]] $tracked_ifaces             = ['br0', 'tun21', 'wgs1'],
  Integer[50, 105] $alert_temp_celsius         = 85,
  Integer[0] $expected_aimesh_nodes            = 0,
  Boolean $enable_vpn_control                  = false,
  String[1] $vpn_control_ssh_key_path          = '/etc/homelab/router_vpn_ssh_key',
  Optional[String[1]] $vpn_control_ssh_key_content = undef,
  Array[Enum['wgs1', 'ipsec', 'ovpn1']] $allowed_vpn_toggles = [],
  Hash[Enum['wgs1', 'ipsec', 'ovpn1'], Enum['on', 'off']] $vpn_desired_state = {},
) {
  $config_dir      = '/etc/homelab'
  $config_file     = "${config_dir}/router.json"
  $known_hosts     = "${config_dir}/router_known_hosts"
  $state_dir       = '/var/lib/homelab-router'
  $leases_cache    = "${state_dir}/dhcp_leases.json"
  $textfile_dir    = '/var/lib/prometheus/node-exporter'
  $textfile_path   = "${textfile_dir}/router.prom"
  $stats_bin       = '/usr/local/sbin/homelab-router-stats'
  $backup_bin      = '/usr/local/sbin/homelab-backup-router'
  $vpn_bin         = '/usr/local/sbin/homelab-router-vpn'
  $backup_status   = '/var/lib/homelab-backup/status.json'
  $control_socket  = "${state_dir}/ssh-control.sock"
  $ssh_mux_active  = $enabled and $enable_stats and ($ssh_key_content != undef)
  homelab::systemd_reload { 'router': }

  if $enabled {
    file { $state_dir:
      ensure => directory,
      owner  => 'root',
      group  => 'root',
      mode   => '0750',
    }

    if $ssh_host_key != undef {
      file { $known_hosts:
        ensure  => file,
        owner   => 'root',
        group   => 'root',
        mode    => '0644',
        content => "${ssh_host_key}\n",
        require => File[$config_dir],
        notify  => Service['homelab-router-ssh'],
      }
    }

    if $ssh_key_content != undef {
      file { $ssh_key_path:
        ensure    => file,
        owner     => 'root',
        group     => 'root',
        mode      => '0600',
        show_diff => false,
        content   => "${ssh_key_content}\n",
        require   => File[$config_dir],
        notify    => Service['homelab-router-ssh'],
      }
    }

    file { $config_file:
      ensure  => file,
      owner   => 'root',
      group   => 'root',
      mode    => '0640',
      content => template('homelab/router.json.erb'),
      require => File[$config_dir],
    }

    file { $stats_bin:
      ensure  => file,
      owner   => 'root',
      group   => 'root',
      mode    => '0750',
      content => epp('homelab/router-stats.py.epp', {
        'config_file'    => $config_file,
        'textfile_path'  => $textfile_path,
        'leases_cache'   => $leases_cache,
        'control_socket' => $control_socket,
      }),
      require => File[$config_file],
    }

    file { $backup_bin:
      ensure  => file,
      owner   => 'root',
      group   => 'root',
      mode    => '0750',
      content => epp('homelab/backup-router.py.epp', {
        'config_file' => $config_file,
        'status_file' => $backup_status,
      }),
      require => File[$config_file],
    }

    file { '/etc/systemd/system/homelab-router-ssh.service':
      ensure  => file,
      owner   => 'root',
      group   => 'root',
      mode    => '0644',
      content => epp('homelab/router-ssh.service.epp', {
        'ssh_key_path'   => $ssh_key_path,
        'ssh_port'       => $ssh_port,
        'ssh_user'       => $ssh_user,
        'host'           => $host,
        'known_hosts'    => ($ssh_host_key != undef) ? { true => $known_hosts, default => undef },
        'state_dir'      => $state_dir,
        'control_socket' => $control_socket,
      }),
      require => File[$state_dir],
      notify  => [
        Homelab::Systemd_reload['router'],
        Service['homelab-router-ssh'],
      ],
    }

    $router_ssh_key_req = ($ssh_key_content != undef) ? { true => [File[$ssh_key_path]], default => [] }
    $router_ssh_kh_req  = ($ssh_host_key != undef) ? { true => [File[$known_hosts]], default => [] }

    service { 'homelab-router-ssh':
      ensure  => $ssh_mux_active ? { true => running, default => stopped },
      enable  => $ssh_mux_active,
      require => [
        File['/etc/systemd/system/homelab-router-ssh.service'],
        Homelab::Systemd_reload['router'],
      ] + $router_ssh_key_req + $router_ssh_kh_req,
    }

    file { '/etc/systemd/system/homelab-router-stats.service':
      ensure  => file,
      owner   => 'root',
      group   => 'root',
      mode    => '0644',
      content => epp('homelab/router-stats.service.epp', {
        'stats_bin'    => $stats_bin,
        'state_dir'    => $state_dir,
        'textfile_dir' => $textfile_dir,
      }),
      require => [
        File[$stats_bin],
        File[$state_dir],
      ],
      notify  => Homelab::Systemd_reload['router'],
    }

    file { '/etc/systemd/system/homelab-router-stats.timer':
      ensure  => file,
      owner   => 'root',
      group   => 'root',
      mode    => '0644',
      content => epp('homelab/generic.timer.epp', {
        'description'  => 'Periodic ASUS router telemetry & DHCP lease sync',
        'managed_by'   => 'homelab::router',
        'on_boot_sec'  => '1min',
        'interval'     => $stats_interval,
        'accuracy_sec' => '10s',
      }),
      require => File['/etc/systemd/system/homelab-router-stats.service'],
      notify  => [
        Homelab::Systemd_reload['router'],
        Service['homelab-router-stats.timer'],
      ],
    }

    service { 'homelab-router-stats.timer':
      ensure  => $enable_stats ? { true => running, default => stopped },
      enable  => $enable_stats,
      require => [
        File['/etc/systemd/system/homelab-router-stats.service'],
        File['/etc/systemd/system/homelab-router-stats.timer'],
        Homelab::Systemd_reload['router'],
      ],
    }

    if $enable_vpn_control and !empty($allowed_vpn_toggles) {
      if $vpn_control_ssh_key_content != undef {
        file { $vpn_control_ssh_key_path:
          ensure    => file,
          owner     => 'root',
          group     => 'root',
          mode      => '0600',
          show_diff => false,
          content   => "${vpn_control_ssh_key_content}\n",
          require   => File[$config_dir],
        }
      }

      file { $vpn_bin:
        ensure  => file,
        owner   => 'root',
        group   => 'root',
        mode    => '0750',
        content => epp('homelab/router-vpn.sh.epp', {
          'ssh_key_path'        => $vpn_control_ssh_key_path,
          'known_hosts_path'    => $known_hosts,
          'ssh_user'            => $ssh_user,
          'host'                => $host,
          'ssh_port'            => $ssh_port,
          'allowed_vpn_toggles' => $allowed_vpn_toggles,
        }),
        require => File[$config_dir],
      }

      $tunnel_map = {
        'wgs1'  => 'wireguard_wgs1',
        'ipsec' => 'ipsec_server',
        'ovpn1' => 'openvpn_server1',
      }

      $vpn_desired_state.each |$profile, $desired| {
        if !($profile in $allowed_vpn_toggles) {
          fail("homelab::router: vpn_desired_state includes '${profile}', which is not in allowed_vpn_toggles.")
        }
        $tunnel_name = $tunnel_map[$profile]
        $have_other  = $desired ? { 'on' => '0', default => '1' }

        exec { "router_vpn_enforce_${profile}_${desired}":
          command  => "${vpn_bin} ${desired} ${profile}",
          onlyif   => "/bin/grep -q '^homelab_router_scrape_success 1$' ${textfile_path} 2>/dev/null && /bin/grep -q '^homelab_router_vpn_enabled{tunnel=\"${tunnel_name}\"} ${have_other}$' ${textfile_path} 2>/dev/null",
          provider => 'shell',
          require  => File[$vpn_bin],
        }
      }
    } else {
      if !empty($vpn_desired_state) {
        fail('homelab::router: vpn_desired_state requires enable_vpn_control => true and matching allowed_vpn_toggles.')
      }
      file { $vpn_bin:
        ensure => absent,
      }
    }
  } else {
    service { ['homelab-router-stats.timer', 'homelab-router-ssh']:
      ensure => stopped,
      enable => false,
    }

    file { [$config_file, $known_hosts, $stats_bin, $backup_bin, $vpn_bin, $textfile_path, $leases_cache]:
      ensure => absent,
    }
  }
}
