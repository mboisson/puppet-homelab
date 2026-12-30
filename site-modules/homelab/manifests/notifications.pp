# Shared notification channel configuration (SMTP + optional Pushover) consumed
# by Alertmanager, Grafana, Homebox, Wallos, Nextcloud, Caddy ACME, update alerts,
# LAN watch, DNS report, smartd, and SSH login alerts.
#
# Falls back to legacy homelab::update_alerts::* and homelab::alertmanager::pushover_*
# Hiera keys when unset so existing secrets.eyaml files continue working unchanged.
class homelab::notifications (
  Optional[String[1]] $smtp_host           = undef,
  Optional[Integer[1, 65535]] $smtp_port   = undef,
  Optional[Boolean] $smtp_use_ssl          = undef,
  Optional[String[1]] $smtp_user           = undef,
  Optional[String[1]] $smtp_password       = undef,
  Optional[String[1]] $mail_from           = undef,
  Optional[String[1]] $mail_to             = undef,
  Optional[Boolean] $pushover_enabled      = undef,
  Optional[String[1]] $pushover_user_key   = undef,
  Optional[String[1]] $pushover_api_token  = undef,
) {
  $config_file = '/etc/homelab/notifications.json'

  $legacy_smtp_host     = lookup('homelab::update_alerts::smtp_host', Optional[String[1]], 'first', undef)
  $legacy_smtp_port     = lookup('homelab::update_alerts::smtp_port', Optional[Integer[1, 65535]], 'first', 587)
  $legacy_smtp_use_ssl  = lookup('homelab::update_alerts::smtp_use_ssl', Optional[Boolean], 'first', false)
  $legacy_smtp_user     = lookup('homelab::update_alerts::smtp_user', Optional[String[1]], 'first', undef)
  $legacy_smtp_password = lookup('homelab::update_alerts::smtp_password', Optional[String[1]], 'first', undef)
  $legacy_mail_from     = lookup('homelab::update_alerts::mail_from', Optional[String[1]], 'first', undef)
  $legacy_mail_to       = lookup('homelab::update_alerts::mail_to', Optional[String[1]], 'first', undef)

  $legacy_po_enabled_raw = lookup('homelab::alertmanager::pushover_enabled', Optional[Boolean], 'first', undef)
  $legacy_po_enabled     = $legacy_po_enabled_raw ? { undef => false, default => $legacy_po_enabled_raw }
  $legacy_po_user    = lookup('homelab::alertmanager::pushover_user_key', Optional[String[1]], 'first', undef)
  $legacy_po_token   = lookup('homelab::alertmanager::pushover_api_token', Optional[String[1]], 'first', undef)

  $effective_smtp_host     = $smtp_host ? { undef => $legacy_smtp_host, default => $smtp_host }
  $effective_smtp_port     = $smtp_port ? { undef => $legacy_smtp_port, default => $smtp_port }
  $effective_smtp_use_ssl  = $smtp_use_ssl ? { undef => $legacy_smtp_use_ssl, default => $smtp_use_ssl }
  $effective_smtp_user     = $smtp_user ? { undef => $legacy_smtp_user, default => $smtp_user }
  $effective_smtp_password = $smtp_password ? { undef => $legacy_smtp_password, default => $smtp_password }
  $effective_mail_from     = $mail_from ? {
    undef   => ($legacy_mail_from ? { undef => $effective_smtp_user, default => $legacy_mail_from }),
    default => $mail_from,
  }
  $effective_mail_to       = $mail_to ? { undef => $legacy_mail_to, default => $mail_to }

  $smtp_ready = ($effective_smtp_host != undef) and
                ($effective_smtp_user != undef) and
                ($effective_smtp_password != undef) and
                ($effective_mail_from != undef)

  $effective_pushover_enabled   = $pushover_enabled ? { undef => $legacy_po_enabled, default => $pushover_enabled }
  $effective_pushover_user_key  = $pushover_user_key ? { undef => $legacy_po_user, default => $pushover_user_key }
  $effective_pushover_api_token = $pushover_api_token ? { undef => $legacy_po_token, default => $pushover_api_token }

  $pushover_ready = $effective_pushover_enabled and
                    ($effective_pushover_user_key != undef) and ($effective_pushover_user_key !~ /REPLACE_/) and
                    ($effective_pushover_api_token != undef) and ($effective_pushover_api_token !~ /REPLACE_/)

  $am_enabled       = lookup('homelab::alertmanager::enabled', Boolean, 'first', false)
  $am_port          = lookup('homelab::alertmanager::port', Integer[1, 65535], 'first', 9093)
  $alertmanager_url = $am_enabled ? {
    true    => "http://127.0.0.1:${am_port}",
    default => undef,
  }

  file { $config_file:
    ensure    => file,
    owner     => 'root',
    group     => 'root',
    mode      => '0600',
    show_diff => false,
    content   => template('homelab/notifications.json.erb'),
    require   => File['/etc/homelab'],
  }
}
