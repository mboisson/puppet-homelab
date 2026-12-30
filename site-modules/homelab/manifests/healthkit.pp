# Deploys an Apple Health Auto Export WSGI ingester as templated systemd
# services (healthkit-ingester@<name>), each writing InfluxDB v2 line protocol
# directly to VictoriaMetrics (/api/v2/write) with a distinct `db="..."` label.
class homelab::healthkit (
  Boolean $enabled                 = false,
  Optional[String[1]] $repo_url    = undef,
  String[1] $repo_branch           = 'main',
  String[1] $install_dir           = '/opt/healthkit-ingester',
  String[1] $bind_addr             = '127.0.0.1',
  Integer[1, 16] $workers          = 2,
  String[1] $vm_host               = '127.0.0.1',
  Integer[1, 65535] $vm_port       = 8428,
  String[1] $default_org           = 'homelab',
  Hash[String[1], Hash] $instances = {},
) {
  $venv_dir = "${install_dir}/.venv"
  $env_dir  = '/etc/healthkit-ingester'
  $active   = $enabled and ($repo_url != undef)
  homelab::systemd_reload { 'healthkit': }

  if $active {
    group { 'healthkit':
      ensure => present,
      system => true,
    }

    user { 'healthkit':
      ensure     => present,
      system     => true,
      gid        => 'healthkit',
      home       => $install_dir,
      shell      => '/usr/sbin/nologin',
      managehome => false,
      require    => Group['healthkit'],
    }

    file { $env_dir:
      ensure  => directory,
      owner   => 'root',
      group   => 'healthkit',
      mode    => '0750',
      require => Group['healthkit'],
    }

    exec { 'healthkit_git_clone':
      command => "/usr/bin/git clone --branch ${repo_branch} ${repo_url} ${install_dir}",
      creates => "${install_dir}/.git",
    }

    exec { 'healthkit_chown':
      command  => "/usr/bin/chown -R healthkit:healthkit ${install_dir}",
      unless   => "/usr/bin/test \"\$(/usr/bin/stat -c '%U:%G' ${install_dir})\" = 'healthkit:healthkit'",
      provider => 'shell',
      require  => [
        User['healthkit'],
        Exec['healthkit_git_clone'],
        Exec['healthkit_venv'],
      ],
    }

    exec { 'healthkit_venv':
      command  => "/usr/bin/python3 -m venv ${venv_dir} && ${venv_dir}/bin/pip install --upgrade pip && ${venv_dir}/bin/pip install -r ${install_dir}/requirements.txt 'gunicorn>=22.0,<24.0'",
      creates  => "${venv_dir}/bin/gunicorn",
      provider => 'shell',
      require  => Exec['healthkit_git_clone'],
    }

    file { '/etc/systemd/system/healthkit-ingester@.service':
      ensure  => file,
      owner   => 'root',
      group   => 'root',
      mode    => '0644',
      content => epp('homelab/healthkit.service.epp', {
        'install_dir' => $install_dir,
        'venv_dir'    => $venv_dir,
        'env_dir'     => $env_dir,
      }),
      require => [
        Exec['healthkit_venv'],
      ],
      notify  => Homelab::Systemd_reload['healthkit'],
    }

    $instances.each |$name, $cfg| {
      $env_file = "${env_dir}/${name}.env"
      $inst_org = $cfg['org'] ? { undef => $default_org, default => $cfg['org'] }

      file { $env_file:
        ensure  => file,
        owner   => 'root',
        group   => 'healthkit',
        mode    => '0640',
        content => epp('homelab/healthkit.env.epp', {
          'bind_addr' => $bind_addr,
          'port'      => $cfg['port'],
          'workers'   => $workers,
          'vm_host'   => $vm_host,
          'vm_port'   => $vm_port,
          'vm_db'     => $cfg['vm_db'],
          'vm_org'    => $inst_org,
        }),
        require => File[$env_dir],
        notify  => Service["healthkit-ingester@${name}"],
      }

      service { "healthkit-ingester@${name}":
        ensure    => running,
        enable    => true,
        require   => [
          User['healthkit'],
          Exec['healthkit_chown'],
          File['/etc/systemd/system/healthkit-ingester@.service'],
          File[$env_file],
          Homelab::Systemd_reload['healthkit'],
          Exec['healthkit_venv'],
        ],
        subscribe => [
          File['/etc/systemd/system/healthkit-ingester@.service'],
        ],
      }

      $inst_cidrs = $cfg['allowed_cidrs'] ? { undef => [], default => $cfg['allowed_cidrs'] }
      homelab::firewall_rule { "healthkit_${name}":
        port          => $cfg['port'],
        allowed_cidrs => $inst_cidrs,
        comment       => "HealthKit (${name})",
      }
    }
  }
}
