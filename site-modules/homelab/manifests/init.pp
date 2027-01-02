# Top-level homelab profile for Ubuntu LTS.
# Orchestrates base OS config, hardening, Docker, observability, DNS, reverse
# proxy, backups, and optional self-hosted & smart-home services.
class homelab (
  String[1] $domain                   = 'example.com',
  String[1] $local_domain             = 'home.arpa',
  String[1] $timezone                 = 'UTC',
  String[1] $base_dir                 = '/opt/homelab',
  Boolean $enable_bluetooth           = false,
  Integer[0] $swap_size_mb            = 4096,
  Boolean $remote_access              = false,
  Hash[String[1], Hash] $admin_users  = {},
  Hash[String[1], Hash] $hubitat_hubs = {},
) {
  # Evaluate local HTTPS state up front so all classes (Nextcloud, Alertmanager,
  # Portal, Base, Caddy, Smoke Test) share the same scheme without circular deps.
  $caddy_local_access      = lookup('homelab::caddy::local_access', Boolean, 'first', false)
  $caddy_local_tls_enabled = lookup('homelab::caddy::local_tls_enabled', Boolean, 'first', false)
  $caddy_cf_token          = lookup('homelab::caddy::cloudflare_api_token', Optional[String[1]], 'first', undef)

  $has_cf_token            = ($caddy_cf_token != undef) and ($caddy_cf_token !~ /REPLACE_/)
  $local_tls_active        = $caddy_local_access and $caddy_local_tls_enabled and $has_cf_token and ($local_domain != 'home.arpa')
  $local_scheme            = $local_tls_active ? { true => 'https', default => 'http' }

  include homelab::base
  include homelab::notifications
  include homelab::bluetooth
  include homelab::hardening
  include homelab::autodeploy
  include homelab::docker
  include homelab::homeassistant
  include homelab::scrypted
  include homelab::homebox
  include homelab::wallos
  include homelab::lan_speedtest
  include homelab::nextcloud
  include homelab::hubitat2prom
  include homelab::hubitat_export
  include homelab::monitoring
  include homelab::router
  include homelab::alertmanager
  include homelab::lan_watch
  include homelab::victoriametrics
  include homelab::victorialogs
  include homelab::hubitat_diagnostics
  include homelab::reolink
  include homelab::grafana
  include homelab::healthkit
  include homelab::caddy
  include homelab::portal
  include homelab::dns
  include homelab::cloudflared
  include homelab::backup
  include homelab::jobs
  include homelab::update_alerts
  include homelab::smoke_test

  Class['homelab::base']
  -> Class['homelab::notifications']
  -> Class['homelab::bluetooth']
  -> Class['homelab::smoke_test']

  Class['homelab::bluetooth']
  -> Class['homelab::homeassistant']

  Class['homelab::bluetooth']
  -> Class['homelab::update_alerts']

  Class['homelab::base']
  -> Class['homelab::autodeploy']

  Class['homelab::base']
  -> Class['homelab::hardening']
  -> Class['homelab::docker']
  -> Class['homelab::homeassistant']

  Class['homelab::docker']
  -> Class['homelab::scrypted']
  -> Class['homelab::portal']

  Class['homelab::scrypted']
  -> Class['homelab::caddy']

  Class['homelab::scrypted']
  -> Class['homelab::dns']

  Class['homelab::scrypted']
  -> Class['homelab::victoriametrics']

  Class['homelab::scrypted']
  -> Class['homelab::backup']

  Class['homelab::scrypted']
  -> Class['homelab::smoke_test']

  Class['homelab::docker']
  -> Class['homelab::homebox']
  -> Class['homelab::portal']

  Class['homelab::homebox']
  -> Class['homelab::caddy']

  Class['homelab::homebox']
  -> Class['homelab::dns']

  Class['homelab::homebox']
  -> Class['homelab::victoriametrics']

  Class['homelab::homebox']
  -> Class['homelab::backup']

  Class['homelab::homebox']
  -> Class['homelab::smoke_test']

  Class['homelab::docker']
  -> Class['homelab::wallos']
  -> Class['homelab::portal']

  Class['homelab::wallos']
  -> Class['homelab::caddy']

  Class['homelab::wallos']
  -> Class['homelab::dns']

  Class['homelab::wallos']
  -> Class['homelab::victoriametrics']

  Class['homelab::wallos']
  -> Class['homelab::backup']

  Class['homelab::wallos']
  -> Class['homelab::smoke_test']

  Class['homelab::docker']
  -> Class['homelab::lan_speedtest']
  -> Class['homelab::portal']

  Class['homelab::lan_speedtest']
  -> Class['homelab::caddy']

  Class['homelab::lan_speedtest']
  -> Class['homelab::dns']

  Class['homelab::lan_speedtest']
  -> Class['homelab::victoriametrics']

  Class['homelab::lan_speedtest']
  -> Class['homelab::smoke_test']

  Class['homelab::docker']
  -> Class['homelab::nextcloud']
  -> Class['homelab::portal']

  Class['homelab::nextcloud']
  -> Class['homelab::caddy']

  Class['homelab::nextcloud']
  -> Class['homelab::dns']

  Class['homelab::nextcloud']
  -> Class['homelab::victoriametrics']

  Class['homelab::nextcloud']
  -> Class['homelab::backup']

  Class['homelab::nextcloud']
  -> Class['homelab::update_alerts']

  Class['homelab::nextcloud']
  -> Class['homelab::smoke_test']

  Class['homelab::hardening']
  -> Class['homelab::hubitat2prom']
  -> Class['homelab::monitoring']
  -> Class['homelab::alertmanager']
  -> Class['homelab::victoriametrics']
  -> Class['homelab::victorialogs']
  -> Class['homelab::grafana']

  Class['homelab::victorialogs']
  -> Class['homelab::portal']

  Class['homelab::victorialogs']
  -> Class['homelab::caddy']

  Class['homelab::victorialogs']
  -> Class['homelab::dns']

  Class['homelab::victorialogs']
  -> Class['homelab::update_alerts']

  Class['homelab::victorialogs']
  -> Class['homelab::smoke_test']

  Class['homelab::alertmanager']
  -> Class['homelab::caddy']

  Class['homelab::alertmanager']
  -> Class['homelab::update_alerts']

  Class['homelab::hardening']
  -> Class['homelab::healthkit']

  Class['homelab::hardening']
  -> Class['homelab::dns']
  -> Class['homelab::update_alerts']

  Class['homelab::monitoring']
  -> Class['homelab::dns']

  Class['homelab::base']
  -> Class['homelab::portal']
  -> Class['homelab::caddy']
  -> Class['homelab::cloudflared']

  Class['homelab::portal']
  -> Class['homelab::dns']

  Class['homelab::base']
  -> Class['homelab::backup']
  -> Class['homelab::update_alerts']
  -> Class['homelab::lan_watch']

  Class['homelab::base']
  -> Class['homelab::hubitat_export']
  -> Class['homelab::update_alerts']

  Class['homelab::hubitat_export']
  -> Class['homelab::smoke_test']

  Class['homelab::hubitat_export']
  -> Class['homelab::hubitat_diagnostics']

  Class['homelab::victoriametrics']
  -> Class['homelab::hubitat_diagnostics']

  Class['homelab::victorialogs']
  -> Class['homelab::hubitat_diagnostics']

  Class['homelab::alertmanager']
  -> Class['homelab::hubitat_diagnostics']
  -> Class['homelab::smoke_test']

  Class['homelab::base']
  -> Class['homelab::reolink']
  -> Class['homelab::smoke_test']

  Class['homelab::monitoring']
  -> Class['homelab::router']
  -> Class['homelab::lan_watch']

  Class['homelab::router']
  -> Class['homelab::backup']

  Class['homelab::router']
  -> Class['homelab::update_alerts']

  Class['homelab::router']
  -> Class['homelab::smoke_test']
}
