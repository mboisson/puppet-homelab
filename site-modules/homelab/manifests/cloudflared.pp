# Installs cloudflared from Cloudflare's official APT repo and runs a
# remotely-managed Cloudflare Tunnel via systemd + EnvironmentFile.
#
# Controlled by $homelab::remote_access: when false, cloudflared is explicitly
# ensured stopped and disabled so no external tunnel can connect.
class homelab::cloudflared (
  Optional[String[1]] $tunnel_token = undef,
) {
  homelab::systemd_reload { 'cloudflared': }
  exec { 'cloudflared_apt_keyring':
    command  => '/usr/bin/curl -fsSL https://pkg.cloudflare.com/cloudflare-public-v2.gpg -o /usr/share/keyrings/cloudflare-public-v2.gpg && /usr/bin/chmod o+r /usr/share/keyrings/cloudflare-public-v2.gpg',
    creates  => '/usr/share/keyrings/cloudflare-public-v2.gpg',
    provider => 'shell',
  }

  file { '/etc/apt/sources.list.d/cloudflared.list':
    ensure  => file,
    owner   => 'root',
    group   => 'root',
    mode    => '0644',
    content => "deb [signed-by=/usr/share/keyrings/cloudflare-public-v2.gpg] https://pkg.cloudflare.com/cloudflared any main\n",
    require => Exec['cloudflared_apt_keyring'],
    notify  => Exec['cloudflared_apt_update'],
  }

  exec { 'cloudflared_apt_update':
    command  => '/usr/bin/apt-get -o Acquire::Retries=3 update',
    unless   => '/usr/bin/apt-cache policy cloudflared | /usr/bin/grep -q pkg.cloudflare.com',
    provider => 'shell',
    require  => File['/etc/apt/sources.list.d/cloudflared.list'],
  }

  package { 'cloudflared':
    ensure  => installed,
    require => [
      File['/etc/apt/sources.list.d/cloudflared.list'],
      Exec['cloudflared_apt_update'],
    ],
  }

  group { 'cloudflared':
    ensure => present,
    system => true,
  }

  user { 'cloudflared':
    ensure     => present,
    system     => true,
    gid        => 'cloudflared',
    home       => '/etc/cloudflared',
    shell      => '/usr/sbin/nologin',
    managehome => false,
    require    => Group['cloudflared'],
  }

  file { '/etc/cloudflared':
    ensure  => directory,
    owner   => 'root',
    group   => 'cloudflared',
    mode    => '0750',
    require => Group['cloudflared'],
  }

  file { '/etc/systemd/system/cloudflared.service':
    ensure  => file,
    owner   => 'root',
    group   => 'root',
    mode    => '0644',
    content => epp('homelab/cloudflared.service.epp'),
    require => Package['cloudflared'],
    notify  => Homelab::Systemd_reload['cloudflared'],
  }

  $token_configured = ($tunnel_token != undef) and ($tunnel_token !~ /^eyJhIjoiREPLACE_/)

  if $homelab::remote_access and $token_configured {
    file { '/etc/cloudflared/tunnel.env':
      ensure    => file,
      owner     => 'root',
      group     => 'cloudflared',
      mode      => '0640',
      show_diff => false,
      content   => "TUNNEL_TOKEN=${tunnel_token}\n",
      require   => File['/etc/cloudflared'],
      notify    => Service['cloudflared'],
    }

    service { 'cloudflared':
      ensure    => running,
      enable    => true,
      require   => [
        User['cloudflared'],
        File['/etc/systemd/system/cloudflared.service'],
        File['/etc/cloudflared/tunnel.env'],
        Homelab::Systemd_reload['cloudflared'],
      ],
      subscribe => File['/etc/systemd/system/cloudflared.service'],
    }
  } else {
    if $homelab::remote_access and !$token_configured {
      notify { 'cloudflared_token_missing':
        message => 'homelab::remote_access is true, but homelab::cloudflared::tunnel_token is not set in data/secrets.eyaml; cloudflared left stopped.',
      }
    }

    file { '/etc/cloudflared/tunnel.env':
      ensure => absent,
    }

    service { 'cloudflared':
      ensure  => stopped,
      enable  => false,
      require => [
        File['/etc/systemd/system/cloudflared.service'],
        Homelab::Systemd_reload['cloudflared'],
      ],
    }
  }
}
