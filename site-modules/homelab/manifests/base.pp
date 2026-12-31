# Base OS packages, system user, timezone, swap, SSH MOTD, and systemd reload helper.
class homelab::base (
  Boolean $enable_ssh_motd = true,
) {
  $base_packages = [
    'apt-transport-https',
    'ca-certificates',
    'curl',
    'debian-archive-keyring',
    'debian-keyring',
    'git',
    'gnupg',
    'iputils-ping',
    'jq',
    'netplan.io',
    'python3',
    'python3-pip',
    'python3-venv',
    'rsync',
    'smartmontools',
    'sqlite3',
    'sudo',
  ]

  package { $base_packages:
    ensure => installed,
  }

  group { 'homelab':
    ensure => present,
    system => true,
  }

  user { 'homelab':
    ensure     => present,
    system     => true,
    gid        => 'homelab',
    home       => $homelab::base_dir,
    shell      => '/usr/sbin/nologin',
    managehome => false,
    require    => Group['homelab'],
  }

  # Pre-create the docker system group so admin users can be added to it in
  # homelab::base (before docker-ce installs and before SSH hardening runs).
  group { 'docker':
    ensure => present,
    system => true,
  }

  $homelab::admin_users.each |$username, $cfg| {
    $shell  = $cfg['shell'] ? { undef => '/bin/bash', default => $cfg['shell'] }
    $groups = $cfg['groups'] ? { undef => ['sudo'], default => $cfg['groups'] }
    $keys   = $cfg['ssh_authorized_keys'] ? { undef => [], default => $cfg['ssh_authorized_keys'] }
    $nopw   = $cfg['sudo_nopasswd'] ? { undef => false, default => $cfg['sudo_nopasswd'] }
    $home   = "/home/${username}"

    user { $username:
      ensure     => present,
      shell      => $shell,
      home       => $home,
      managehome => true,
      groups     => $groups,
      require    => [
        Package['sudo'],
        Group['docker'],
      ],
    }

    if $keys.length > 0 {
      file { "${home}/.ssh":
        ensure  => directory,
        owner   => $username,
        group   => $username,
        mode    => '0700',
        require => User[$username],
      }

      file { "${home}/.ssh/authorized_keys":
        ensure  => file,
        owner   => $username,
        group   => $username,
        mode    => '0600',
        content => epp('homelab/authorized_keys.epp', {
          'keys' => $keys,
        }),
        require => File["${home}/.ssh"],
      }
    } else {
      file { "${home}/.ssh/authorized_keys":
        ensure => absent,
      }
    }

    $sudoers_name = regsubst($username, '[.~]', '_', 'G')
    if $nopw {
      file { "/etc/sudoers.d/${sudoers_name}":
        ensure       => file,
        owner        => 'root',
        group        => 'root',
        mode         => '0440',
        content      => "# Managed by Puppet (homelab::base)\n${username} ALL=(ALL) NOPASSWD:ALL\n",
        validate_cmd => '/usr/sbin/visudo -cf %',
        require      => [
          Package['sudo'],
          User[$username],
        ],
      }
    } else {
      file { "/etc/sudoers.d/${sudoers_name}":
        ensure => absent,
      }
    }
  }

  file { ['/etc/apt/keyrings', '/usr/share/keyrings', $homelab::base_dir]:
    ensure => directory,
    owner  => 'root',
    group  => 'root',
    mode   => '0755',
  }

  file { '/etc/homelab':
    ensure => directory,
    owner  => 'root',
    group  => 'root',
    mode   => '0750',
  }

  exec { 'homelab_set_timezone':
    command  => "/usr/bin/timedatectl set-timezone ${homelab::timezone}",
    unless   => "/usr/bin/timedatectl show -p Timezone --value | /usr/bin/grep -qx '${homelab::timezone}'",
    provider => 'shell',
  }

  # Ensure localhost and local hostname always resolve via /etc/hosts even when
  # systemd-resolved is disabled for AdGuard Home on port 53.
  $short_hostname = $facts['networking']['hostname']
  exec { 'homelab_etc_hosts_localhost':
    command  => "printf '127.0.0.1 localhost\\n127.0.1.1 ${short_hostname}\\n::1 localhost ip6-localhost ip6-loopback\\n' >> /etc/hosts",
    unless   => "/usr/bin/grep -qE '^127\\.0\\.0\\.1[[:space:]]+.*\\blocalhost\\b' /etc/hosts",
    provider => 'shell',
  }

  if $homelab::swap_size_mb > 0 {
    exec { 'homelab_create_swapfile':
      command  => "rm -f /swapfile.tmp && /usr/bin/dd if=/dev/zero of=/swapfile.tmp bs=1M count=${homelab::swap_size_mb} status=none && /usr/bin/chmod 600 /swapfile.tmp && /usr/sbin/mkswap /swapfile.tmp && /usr/bin/mv /swapfile.tmp /swapfile && /usr/sbin/swapon /swapfile",
      creates  => '/swapfile',
      unless   => '/usr/sbin/swapon --show --noheadings | /usr/bin/grep -q .',
      provider => 'shell',
    }

    exec { 'homelab_fstab_swapfile':
      command  => "echo '/swapfile none swap sw 0 0' >> /etc/fstab",
      onlyif   => '/usr/sbin/swapon --show=NAME --noheadings | /usr/bin/grep -qx /swapfile',
      unless   => '/usr/bin/grep -q "^/swapfile " /etc/fstab',
      provider => 'shell',
      require  => Exec['homelab_create_swapfile'],
    }
  }

  # Periodic SSD TRIM for NVMe longevity.
  service { 'fstrim.timer':
    ensure => running,
    enable => true,
  }

  # Prevent 2-minute boot hangs on dual-NIC mini PCs (when only one Ethernet
  # port is plugged in) or when the router is still booting after a power outage.
  homelab::systemd_reload { 'base': }

  file { '/etc/systemd/system/systemd-networkd-wait-online.service.d':
    ensure => directory,
    owner  => 'root',
    group  => 'root',
    mode   => '0755',
  }

  file { '/etc/systemd/system/systemd-networkd-wait-online.service.d/homelab.conf':
    ensure  => file,
    owner   => 'root',
    group   => 'root',
    mode    => '0644',
    content => "# Managed by Puppet (homelab::base)\n[Service]\nExecStart=\nExecStart=/usr/lib/systemd/systemd-networkd-wait-online --any --timeout=30\n",
    require => File['/etc/systemd/system/systemd-networkd-wait-online.service.d'],
    notify  => Homelab::Systemd_reload['base'],
  }

  # apt-daily and apt-daily-upgrade call `/usr/lib/apt/apt-helper wait-online`,
  # which invokes systemd-networkd-wait-online directly (ignoring the drop-in
  # above) and times out on dual-NIC hosts with an unplugged interface.
  ['apt-daily.service', 'apt-daily-upgrade.service'].each |$apt_unit| {
    file { "/etc/systemd/system/${apt_unit}.d":
      ensure => directory,
      owner  => 'root',
      group  => 'root',
      mode   => '0755',
    }

    file { "/etc/systemd/system/${apt_unit}.d/homelab.conf":
      ensure  => file,
      owner   => 'root',
      group   => 'root',
      mode    => '0644',
      content => "# Managed by Puppet (homelab::base)\n[Service]\nExecStartPre=\nExecStartPre=-/usr/lib/systemd/systemd-networkd-wait-online --any --timeout=30\n",
      require => File["/etc/systemd/system/${apt_unit}.d"],
      notify  => Homelab::Systemd_reload['base'],
    }
  }

  # Zero-idle-RAM dynamic SSH login status banner.
  $am_enabled = lookup('homelab::alertmanager::enabled', Boolean, 'first', true)
  $am_port    = lookup('homelab::alertmanager::port', Integer[1, 65535], 'first', 9093)

  file { '/etc/update-motd.d/99-homelab':
    ensure  => $enable_ssh_motd ? { true => file, default => absent },
    owner   => 'root',
    group   => 'root',
    mode    => '0755',
    content => $enable_ssh_motd ? {
      true    => epp('homelab/motd-homelab.sh.epp', {
        'remote_access' => $homelab::remote_access,
        'local_domain'  => $homelab::local_domain,
        'local_scheme'  => $homelab::local_scheme,
        'am_enabled'    => $am_enabled,
        'am_port'       => $am_port,
      }),
      default => undef,
    },
  }

  # Unified Day-2 CLI wrapper (/usr/local/bin/homelab) for status, smoke tests,
  # backups, logs, updates, and on-demand Alertmanager alert tests.
  $ha_instances = lookup('homelab::homeassistant::instances', Hash[String[1], Hash], 'deep', {})
  $ha_log_aliases = $ha_instances.reduce({}) |$memo, $pair| {
    $inst_name = $pair[0]
    $cname     = $pair[1]['container_name'] ? { undef => "homeassistant-${inst_name}", default => $pair[1]['container_name'] }
    $memo + { "ha-${inst_name}" => $cname }
  }

  file { '/usr/local/bin/homelab':
    ensure  => file,
    owner   => 'root',
    group   => 'root',
    mode    => '0755',
    content => epp('homelab/homelab-cli.sh.epp', {
      'am_enabled'     => $am_enabled,
      'am_port'        => $am_port,
      'local_domain'   => $homelab::local_domain,
      'local_scheme'   => $homelab::local_scheme,
      'ha_log_aliases' => $ha_log_aliases,
    }),
  }
}
