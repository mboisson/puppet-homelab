# Zero-overhead Startpage Portal served directly by Caddy at
# <local_scheme>://<local_host>.<homelab::local_domain> (e.g. https://home.lan.example.com)
# on LAN/VPN, and optionally at https://<public_host> (e.g. home.example.com)
# via cloudflared when homelab::remote_access is true.
#
# Renders declarative service cards from data/services/portal.yaml and fetches live host,
# ISP speedtest, LAN device count, and blackbox probe status from VictoriaMetrics
# through a read-only GET /api/vm/query Caddy proxy. In travel mode on
# <public_host>, app.js automatically switches card links to their *.<domain>
# public URLs and hides LAN-only services.
class homelab::portal (
  Boolean $enabled                             = true,
  String[1] $local_host                        = 'home',
  Boolean $remote_enabled                      = true,
  Optional[String[1]] $public_host             = undef,
  Hash[String[1], String[1]] $basic_auth       = {},
  Optional[String[1]] $inherit_basic_auth_from = undef,
  String[1] $page_title                        = 'Homelab',
  String[1] $web_root                          = '/var/www/homelab-portal',
  Integer[10, 300] $refresh_sec                = 30,
  String[1] $wan_probe_target                  = '1.1.1.1',
  String[1] $wan_probe_label                   = '1.1.1.1 WAN',
  Optional[String[1]] $vpn_probe_target        = undef,
  String[1] $vpn_probe_label                   = 'VPN Bridge',
  Array[Hash] $sections                        = [],
) {
  $effective_public_host = $public_host ? {
    undef   => "${local_host}.${homelab::domain}",
    default => $public_host,
  }

  $enabled_features = {
    'scrypted'      => $homelab::scrypted::enabled,
    'homebox'       => $homelab::homebox::enabled,
    'wallos'        => $homelab::wallos::enabled,
    'lan_speedtest' => $homelab::lan_speedtest::enabled,
    'victorialogs'  => $homelab::victorialogs::enabled,
    'nextcloud'     => $homelab::nextcloud::enabled,
  }

  # Map each effective Caddy vhost's local_host -> public hostname (auto + user overrides).
  $local_to_public = $homelab::caddy::effective_vhosts.reduce({}) |$memo, $pair| {
    $pub_host = $pair[0]
    $cfg      = $pair[1]
    if $cfg['local_host'] {
      $memo + { $cfg['local_host'] => $pub_host }
    } else {
      $memo
    }
  }

  if $enabled {
    file { ['/var/www', $web_root]:
      ensure => directory,
      owner  => 'root',
      group  => 'root',
      mode   => '0755',
    }

    file { "${web_root}/config.json":
      ensure  => file,
      owner   => 'root',
      group   => 'root',
      mode    => '0644',
      content => template('homelab/portal-config.json.erb'),
      require => File[$web_root],
    }

    file { "${web_root}/index.html":
      ensure  => file,
      owner   => 'root',
      group   => 'root',
      mode    => '0644',
      source  => 'puppet:///modules/homelab/portal/index.html',
      require => File[$web_root],
    }

    file { "${web_root}/style.css":
      ensure  => file,
      owner   => 'root',
      group   => 'root',
      mode    => '0644',
      source  => 'puppet:///modules/homelab/portal/style.css',
      require => File[$web_root],
    }

    file { "${web_root}/app.js":
      ensure  => file,
      owner   => 'root',
      group   => 'root',
      mode    => '0644',
      source  => 'puppet:///modules/homelab/portal/app.js',
      require => File[$web_root],
    }
  }
}
