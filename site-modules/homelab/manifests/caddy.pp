# Installs Caddy from the official Cloudsmith APT repo and configures HTTP
# virtual hosts for *.<domain> behind cloudflared (TLS is terminated by Cloudflare)
# and HTTPS/HTTP virtual hosts for *.<local_domain> on LAN/VPN.
#
# Controlled by $homelab::remote_access (or $local_access for LAN-only use):
# when both are false, Caddy is explicitly ensured stopped and disabled so no
# reverse proxy runs while remote access is turned off.
class homelab::caddy (
  Boolean $local_access                                        = false,
  Boolean $local_tls_enabled                                   = false,
  Boolean $auto_vhosts                                         = true,
  Integer[1, 65535] $http_port                                 = 80,
  Integer[1, 65535] $https_port                                = 443,
  Optional[String[1]] $cloudflare_api_token                    = undef,
  Optional[String[1]] $acme_email                              = undef,
  Integer[10, 120] $dns_propagation_seconds                    = 30,
  Array[String[1]] $allowed_cidrs                                    = [],
  Hash[String[1], Array[String[1]]] $local_vhost_extra_allowed_cidrs = {},
  Array[String[1]] $trusted_proxies                            = ['127.0.0.1/8', '::1'],
  Hash[String[1], Hash] $vhosts                                = {},
  Hash[String[1], Hash] $extra_local_vhosts                    = {},
) {
  $caddy_enabled = $homelab::remote_access or $local_access
  $tls_active    = $homelab::local_tls_active
  $cert_dir      = "/etc/caddy/certs/${homelab::local_domain}"
  $tls_cert_path = "${cert_dir}/fullchain.pem"
  $tls_key_path  = "${cert_dir}/privkey.pem"
  $cf_creds_file = '/etc/homelab/cloudflare-dns.ini'
  $deploy_hook   = '/etc/letsencrypt/renewal-hooks/deploy/50-homelab-caddy-reload.sh'

  $effective_acme_email = $acme_email ? {
    undef   => $homelab::notifications::effective_mail_to,
    default => $acme_email,
  }

  # Read DNS and Portal settings via lookup() so homelab::caddy can be evaluated
  # before homelab::portal and homelab::dns (both consume $effective_vhosts).
  $dns_enabled           = lookup('homelab::dns::enabled', Boolean, 'first', true)
  $dns_web_port          = lookup('homelab::dns::web_port', Integer[1, 65535], 'first', 3080)
  $dns_local_host        = lookup('homelab::dns::local_host', String[1], 'first', 'dns')
  $dns_remote_enabled    = lookup('homelab::dns::remote_enabled', Boolean, 'first', false)

  $portal_enabled        = lookup('homelab::portal::enabled', Boolean, 'first', true)
  $portal_local_host     = lookup('homelab::portal::local_host', String[1], 'first', 'home')
  $portal_remote_enabled = lookup('homelab::portal::remote_enabled', Boolean, 'first', true)
  $portal_pub_raw        = lookup('homelab::portal::public_host', Optional[String[1]], 'first', undef)
  $portal_public_host    = $portal_pub_raw ? {
    undef   => "${portal_local_host}.${homelab::domain}",
    default => $portal_pub_raw,
  }
  $portal_basic_auth     = lookup('homelab::portal::basic_auth', Hash[String[1], String[1]], 'first', {})
  $portal_inherit_from   = lookup('homelab::portal::inherit_basic_auth_from', Optional[String[1]], 'first', undef)
  $portal_web_root       = lookup('homelab::portal::web_root', String[1], 'first', '/var/www/homelab-portal')

  # ---------------------------------------------------------------------------
  # Auto-generate Caddy vhosts for every enabled Puppet-managed service.
  # Explicit entries in homelab::caddy::vhosts deep-merge on top (e.g. to add
  # basic_auth, custom headers, or `enabled: false` to opt out). If an explicit
  # vhost or extra_local_vhosts entry already maps the same upstream URL under
  # a custom hostname (e.g. gw.* or ha2.*), the auto-generated alias
  # for that upstream is skipped so no duplicate Caddy blocks are emitted.
  # ---------------------------------------------------------------------------
  $auto_vm_vhost = $auto_vhosts ? {
    true    => {
      "${homelab::victoriametrics::local_host}.${homelab::domain}" => {
        'upstream'   => "http://127.0.0.1:${homelab::victoriametrics::port}",
        'local_host' => $homelab::victoriametrics::local_host,
      },
    },
    default => {},
  }
  $auto_grafana_vhost = ($auto_vhosts and $homelab::grafana::enabled) ? {
    true    => {
      "${homelab::grafana::local_host}.${homelab::domain}" => {
        'upstream'   => "http://127.0.0.1:${homelab::grafana::port}",
        'local_host' => $homelab::grafana::local_host,
      },
    },
    default => {},
  }
  $auto_dns_vhost = ($auto_vhosts and $dns_enabled and $dns_remote_enabled) ? {
    true    => {
      "${dns_local_host}.${homelab::domain}" => {
        'upstream'   => "http://127.0.0.1:${dns_web_port}",
        'local_host' => $dns_local_host,
      },
    },
    default => {},
  }
  $auto_router_vhost = ($auto_vhosts and $homelab::router::enabled) ? {
    true    => {
      "${homelab::router::local_host}.${homelab::domain}" => {
        'upstream'           => "http://${homelab::router::host}",
        'local_host'         => $homelab::router::local_host,
        'legacy_embedded_ui' => true,
      },
    },
    default => {},
  }
  $ha_instances = $homelab::homeassistant::instances
  $auto_ha_vhosts = $auto_vhosts ? {
    true    => $ha_instances.reduce({}) |$memo, $pair| {
      $name = $pair[0]
      $cfg  = $pair[1]
      if $cfg['local_host'] == false {
        $memo
      } else {
        $lh = $cfg['local_host'] ? {
          String[1] => $cfg['local_host'],
          default   => (($cfg['container_name'] == 'homeassistant' or $ha_instances.length == 1) ? {
            true    => 'ha',
            default => "ha-${name}",
          }),
        }
        $memo + {
          "${lh}.${homelab::domain}" => {
            'upstream'   => "http://127.0.0.1:${cfg['port']}",
            'local_host' => $lh,
          },
        }
      }
    },
    default => {},
  }
  $hk_instances = $homelab::healthkit::instances
  $auto_hk_vhosts = ($auto_vhosts and $homelab::healthkit::active) ? {
    true    => $hk_instances.reduce({}) |$memo, $pair| {
      $name = $pair[0]
      $cfg  = $pair[1]
      if $cfg['local_host'] == false {
        $memo
      } else {
        $lh = $cfg['local_host'] ? {
          String[1] => $cfg['local_host'],
          default   => ($hk_instances.length == 1 ? { true => 'health', default => "health-${name}" }),
        }
        $memo + {
          "${lh}.${homelab::domain}" => {
            'upstream'   => "http://127.0.0.1:${cfg['port']}",
            'local_host' => $lh,
          },
        }
      }
    },
    default => {},
  }
  $enabled_hubs = $homelab::hubitat_hubs.filter |$_, $cfg| {
    ($cfg['enabled'] != false) and ($cfg['proxy_enabled'] != false) and ($cfg['url'] =~ String[1]) and ($cfg['local_host'] != false)
  }
  $auto_hub_vhosts = $auto_vhosts ? {
    true    => $enabled_hubs.reduce({}) |$memo, $pair| {
      $name = $pair[0]
      $cfg  = $pair[1]
      if $cfg['remote_enabled'] == false {
        $memo
      } else {
        $lh = $cfg['local_host'] ? {
          String[1] => $cfg['local_host'],
          default   => ($enabled_hubs.length == 1 ? { true => 'hubitat', default => "hubitat-${name}" }),
        }
        $memo + {
          "${lh}.${homelab::domain}" => {
            'upstream'                  => $cfg['url'],
            'local_host'                => $lh,
            'upgrade_insecure_requests' => true,
          },
        }
      }
    },
    default => {},
  }
  $auto_hub_local_vhosts_raw = $auto_vhosts ? {
    true    => $enabled_hubs.reduce({}) |$memo, $pair| {
      $name = $pair[0]
      $cfg  = $pair[1]
      if $cfg['remote_enabled'] == false {
        $lh = $cfg['local_host'] ? {
          String[1] => $cfg['local_host'],
          default   => ($enabled_hubs.length == 1 ? { true => 'hubitat', default => "hubitat-${name}" }),
        }
        $memo + {
          $lh => {
            'upstream'                  => $cfg['url'],
            'upgrade_insecure_requests' => true,
          },
        }
      } else {
        $memo
      }
    },
    default => {},
  }

  $auto_vhosts_map = $auto_router_vhost + $auto_hub_vhosts + $auto_grafana_vhost + $auto_ha_vhosts + $auto_vm_vhost + $auto_dns_vhost + $auto_hk_vhosts

  $explicit_vhost_upstreams = $vhosts.reduce([]) |$memo, $pair| {
    $host = $pair[0]
    $cfg  = $pair[1]
    if $cfg['enabled'] != false and $cfg['upstream'] =~ String[1] and !($host in $auto_vhosts_map) {
      $memo + [$cfg['upstream']]
    } else {
      $memo
    }
  }
  $explicit_local_upstreams = $extra_local_vhosts.reduce([]) |$memo, $pair| {
    $cfg = $pair[1]
    if $cfg['upstream'] =~ String[1] {
      $memo + [$cfg['upstream']]
    } else {
      $memo
    }
  }
  $explicit_upstreams = unique($explicit_vhost_upstreams + $explicit_local_upstreams)

  $merged_auto_vhosts = $auto_vhosts_map.reduce({}) |$memo, $pair| {
    $host = $pair[0]
    $acfg = $pair[1]
    if $host in $vhosts {
      $ucfg = $vhosts[$host]
      if $ucfg['enabled'] == false {
        $memo
      } else {
        $memo + { $host => ($acfg + $ucfg) }
      }
    } elsif $acfg['upstream'] in $explicit_upstreams {
      $memo
    } else {
      $memo + { $host => $acfg }
    }
  }
  $explicit_only_vhosts = $vhosts.reduce({}) |$memo, $pair| {
    $host = $pair[0]
    $ucfg = $pair[1]
    if ($host in $auto_vhosts_map) or ($ucfg['enabled'] == false) or !($ucfg['upstream'] =~ String[1]) {
      $memo
    } else {
      $memo + { $host => $ucfg }
    }
  }
  $effective_vhosts = $merged_auto_vhosts + $explicit_only_vhosts

  $scrypted_local_vhost = $homelab::scrypted::enabled ? {
    true    => {
      $homelab::scrypted::local_host => {
        'upstream' => "http://127.0.0.1:${homelab::scrypted::http_port}",
      },
    },
    default => {},
  }
  $homebox_local_vhost = $homelab::homebox::enabled ? {
    true    => {
      $homelab::homebox::local_host => {
        'upstream' => "http://127.0.0.1:${homelab::homebox::port}",
      },
    },
    default => {},
  }
  $wallos_local_vhost = $homelab::wallos::enabled ? {
    true    => {
      $homelab::wallos::local_host => {
        'upstream' => "http://127.0.0.1:${homelab::wallos::port}",
      },
    },
    default => {},
  }
  $speedtest_local_vhost = $homelab::lan_speedtest::enabled ? {
    true    => {
      $homelab::lan_speedtest::local_host => {
        'upstream'       => "http://127.0.0.1:${homelab::lan_speedtest::port}",
        'flush_interval' => -1,
      },
    },
    default => {},
  }
  $vl_local_vhost = $homelab::victorialogs::enabled ? {
    true    => {
      $homelab::victorialogs::local_host => {
        'upstream' => "http://127.0.0.1:${homelab::victorialogs::port}",
      },
    },
    default => {},
  }
  $nextcloud_local_vhost = $homelab::nextcloud::enabled ? {
    true    => {
      $homelab::nextcloud::local_host => {
        'upstream'      => "http://127.0.0.1:${homelab::nextcloud::port}",
        'extra_headers' => {
          'X-Robots-Tag' => 'noindex, nofollow',
        },
        'redirects'     => {
          '/.well-known/carddav'   => '/remote.php/dav',
          '/.well-known/caldav'    => '/remote.php/dav',
          '/.well-known/webfinger' => '/index.php/.well-known/webfinger',
          '/.well-known/nodeinfo'  => '/index.php/.well-known/nodeinfo',
        },
      },
    },
    default => {},
  }
  $auto_dns_local_vhost_raw = ($auto_vhosts and $dns_enabled and !$dns_remote_enabled) ? {
    true    => {
      $dns_local_host => {
        'upstream' => "http://127.0.0.1:${dns_web_port}",
      },
    },
    default => {},
  }
  $auto_dns_local_vhost = $auto_dns_local_vhost_raw.filter |$lh, $cfg| {
    !($lh in $extra_local_vhosts) and !($cfg['upstream'] in $explicit_upstreams)
  }
  $auto_hub_local_vhosts = $auto_hub_local_vhosts_raw.filter |$lh, $cfg| {
    !($lh in $extra_local_vhosts) and !($cfg['upstream'] in $explicit_upstreams)
  }
  $effective_local_vhosts = $auto_dns_local_vhost + $scrypted_local_vhost + $homebox_local_vhost + $wallos_local_vhost + $speedtest_local_vhost + $vl_local_vhost + $nextcloud_local_vhost + $auto_hub_local_vhosts + $extra_local_vhosts

  exec { 'caddy_apt_keyring':
    command  => 'curl -1sLf https://dl.cloudsmith.io/public/caddy/stable/gpg.key | gpg --dearmor -o /usr/share/keyrings/caddy-stable-archive-keyring.gpg && chmod o+r /usr/share/keyrings/caddy-stable-archive-keyring.gpg',
    creates  => '/usr/share/keyrings/caddy-stable-archive-keyring.gpg',
    provider => 'shell',
  }

  exec { 'caddy_apt_repo':
    command  => 'curl -1sLf https://dl.cloudsmith.io/public/caddy/stable/debian.deb.txt -o /etc/apt/sources.list.d/caddy-stable.list && chmod o+r /etc/apt/sources.list.d/caddy-stable.list',
    creates  => '/etc/apt/sources.list.d/caddy-stable.list',
    provider => 'shell',
    require  => Exec['caddy_apt_keyring'],
    notify   => Exec['caddy_apt_update'],
  }

  exec { 'caddy_apt_update':
    command  => '/usr/bin/apt-get update',
    unless   => '/usr/bin/apt-cache policy caddy | /usr/bin/grep -q dl.cloudsmith.io',
    provider => 'shell',
    require  => Exec['caddy_apt_repo'],
  }

  package { 'caddy':
    ensure  => installed,
    require => [
      Exec['caddy_apt_repo'],
      Exec['caddy_apt_update'],
    ],
  }

  if $caddy_enabled {
    # Reuse basic_auth from an existing Caddy vhost (e.g. vm.<domain>) unless
    # homelab::portal::basic_auth is explicitly set or inherit_basic_auth_from is undef.
    $inherited_portal_auth = ($portal_inherit_from != undef and $effective_vhosts[$portal_inherit_from] != undef and $effective_vhosts[$portal_inherit_from]['basic_auth'] != undef) ? {
      true    => $effective_vhosts[$portal_inherit_from]['basic_auth'],
      default => {},
    }
    $effective_portal_auth = $portal_basic_auth.length > 0 ? {
      true    => $portal_basic_auth,
      default => $inherited_portal_auth,
    }

    if $tls_active {
      package { ['certbot', 'python3-certbot-dns-cloudflare']:
        ensure => installed,
      }

      file { $cf_creds_file:
        ensure    => file,
        owner     => 'root',
        group     => 'root',
        mode      => '0600',
        show_diff => false,
        content   => "# Managed by Puppet (homelab::caddy)\ndns_cloudflare_api_token = ${cloudflare_api_token}\n",
        require   => File['/etc/homelab'],
      }

      file { ['/etc/caddy/certs', $cert_dir]:
        ensure  => directory,
        owner   => 'root',
        group   => 'caddy',
        mode    => '0750',
        require => Package['caddy'],
      }

      file { ['/etc/letsencrypt/renewal-hooks', '/etc/letsencrypt/renewal-hooks/deploy']:
        ensure  => directory,
        owner   => 'root',
        group   => 'root',
        mode    => '0755',
        require => Package['certbot'],
      }

      file { $deploy_hook:
        ensure  => file,
        owner   => 'root',
        group   => 'root',
        mode    => '0755',
        content => epp('homelab/caddy-certbot-deploy-hook.sh.epp', {
          'local_domain' => $homelab::local_domain,
          'cert_dir'     => $cert_dir,
        }),
        require => File['/etc/letsencrypt/renewal-hooks/deploy'],
      }

      $email_flag = ($effective_acme_email != undef) ? {
        true    => "--email '${effective_acme_email}'",
        default => '--register-unsafely-without-email',
      }

      exec { 'caddy_certbot_issue':
        command  => "/usr/bin/certbot certonly --dns-cloudflare --dns-cloudflare-credentials '${cf_creds_file}' --dns-cloudflare-propagation-seconds ${dns_propagation_seconds} --non-interactive --agree-tos ${email_flag} --cert-name '${homelab::local_domain}' -d '${homelab::local_domain}' -d '*.${homelab::local_domain}' && '${deploy_hook}'",
        creates  => $tls_cert_path,
        timeout  => 300,
        provider => 'shell',
        require  => [
          Package['certbot'],
          Package['python3-certbot-dns-cloudflare'],
          File[$cf_creds_file],
          File[$cert_dir],
          File[$deploy_hook],
        ],
      }

      service { 'certbot.timer':
        ensure  => running,
        enable  => true,
        require => Package['certbot'],
      }

      $tls_caddy_req = [Exec['caddy_certbot_issue']]
    } else {
      $tls_caddy_req = []
    }

    file { '/etc/caddy/Caddyfile':
      ensure       => file,
      owner        => 'root',
      group        => 'caddy',
      mode         => '0640',
      show_diff    => false,
      content      => epp('homelab/Caddyfile.epp', {
        'http_port'                 => $http_port,
        'https_port'                => $https_port,
        'local_tls_active'          => $tls_active,
        'tls_cert_path'             => $tls_cert_path,
        'tls_key_path'              => $tls_key_path,
        'local_scheme'              => $homelab::local_scheme,
        'lan_cidr'                  => $homelab::hardening::lan_cidr,
        'trusted_vpn_cidrs'         => $homelab::hardening::trusted_vpn_cidrs,
        'local_vhost_extra_allowed_cidrs' => $local_vhost_extra_allowed_cidrs,
        'trusted_proxies'           => $trusted_proxies,
        'vhosts'                    => $effective_vhosts,
        'optional_local_vhosts'     => $effective_local_vhosts,
        'remote_access'             => $homelab::remote_access,
        'local_access'              => $local_access,
        'local_domain'              => $homelab::local_domain,
        'portal_enabled'            => $portal_enabled,
        'portal_host'               => $portal_local_host,
        'portal_remote_enabled'     => $portal_remote_enabled,
        'portal_public_host'        => $portal_public_host,
        'portal_basic_auth'         => $effective_portal_auth,
        'portal_root'               => $portal_web_root,
        'vm_port'                   => $homelab::victoriametrics::port,
        'am_enabled'                => $homelab::alertmanager::enabled,
        'am_host'                   => $homelab::alertmanager::local_host,
        'am_port'                   => $homelab::alertmanager::port,
      }),
      validate_cmd => '/usr/bin/caddy validate --config % --adapter caddyfile',
      require      => [Package['caddy']] + $tls_caddy_req,
      notify       => Service['caddy'],
    }

    $vhost_extra_cidrs = $effective_vhosts.reduce([]) |$memo, $pair| {
      $c = $pair[1]['local_extra_allowed_cidrs']
      $c ? { Array => $memo + $c, default => $memo }
    }
    $local_extra_cidrs = $effective_local_vhosts.reduce([]) |$memo, $pair| {
      $c = $pair[1]['local_extra_allowed_cidrs']
      $c ? { Array => $memo + $c, default => $memo }
    }
    $map_extra_cidrs = $local_vhost_extra_allowed_cidrs.reduce([]) |$memo, $pair| {
      $memo + $pair[1]
    }
    $effective_firewall_cidrs = unique($allowed_cidrs + $vhost_extra_cidrs + $local_extra_cidrs + $map_extra_cidrs)

    if $local_access and $effective_firewall_cidrs.length > 0 {
      homelab::firewall_rule { 'caddy_http':
        port          => $http_port,
        allowed_cidrs => $effective_firewall_cidrs,
        comment       => 'Caddy HTTP (shared LAN/VPN)',
      }
      if $tls_active {
        homelab::firewall_rule { 'caddy_https':
          port          => $https_port,
          allowed_cidrs => $effective_firewall_cidrs,
          comment       => 'Caddy HTTPS (shared LAN/VPN)',
        }
      }
    }

    service { 'caddy':
      ensure  => running,
      enable  => true,
      restart => '/usr/bin/systemctl reload caddy',
      require => [
        Package['caddy'],
        File['/etc/caddy/Caddyfile'],
      ],
    }
  } else {
    service { 'caddy':
      ensure  => stopped,
      enable  => false,
      require => Package['caddy'],
    }
  }
}
