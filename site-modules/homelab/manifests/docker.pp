# Installs Docker Engine and Docker Compose plugin from Docker's official Ubuntu APT repo,
# with bounded JSON log rotation and live-restore so unattended Docker upgrades keep
# Home Assistant containers running.
class homelab::docker (
  Boolean   $live_restore = true,
  String[1] $log_max_size = '10m',
  String[1] $log_max_file = '3',
) {
  $arch     = $facts['os']['architecture']
  $codename = $facts['os']['distro']['codename']

  exec { 'docker_apt_keyring':
    command  => '/usr/bin/curl -fsSL https://download.docker.com/linux/ubuntu/gpg -o /etc/apt/keyrings/docker.asc && /usr/bin/chmod a+r /etc/apt/keyrings/docker.asc',
    creates  => '/etc/apt/keyrings/docker.asc',
    provider => 'shell',
  }

  file { '/etc/apt/sources.list.d/docker.list':
    ensure  => file,
    owner   => 'root',
    group   => 'root',
    mode    => '0644',
    content => "deb [arch=${arch} signed-by=/etc/apt/keyrings/docker.asc] https://download.docker.com/linux/ubuntu ${codename} stable\n",
    require => Exec['docker_apt_keyring'],
    notify  => Exec['docker_apt_update'],
  }

  exec { 'docker_apt_update':
    command  => '/usr/bin/apt-get -o Acquire::Retries=3 update',
    unless   => '/usr/bin/apt-cache policy docker-ce | /usr/bin/grep -q download.docker.com',
    provider => 'shell',
    require  => File['/etc/apt/sources.list.d/docker.list'],
  }

  $docker_packages = [
    'docker-ce',
    'docker-ce-cli',
    'containerd.io',
    'docker-buildx-plugin',
    'docker-compose-plugin',
  ]

  package { $docker_packages:
    ensure  => installed,
    require => [
      File['/etc/apt/sources.list.d/docker.list'],
      Exec['docker_apt_update'],
    ],
  }

  file { '/etc/docker':
    ensure  => directory,
    owner   => 'root',
    group   => 'root',
    mode    => '0755',
    require => Package[$docker_packages],
  }

  file { '/etc/docker/daemon.json':
    ensure  => file,
    owner   => 'root',
    group   => 'root',
    mode    => '0644',
    content => template('homelab/docker-daemon.json.erb'),
    require => File['/etc/docker'],
    notify  => Service['docker'],
  }

  service { 'docker':
    ensure  => running,
    enable  => true,
    require => [
      Package[$docker_packages],
      File['/etc/docker/daemon.json'],
    ],
  }
}
