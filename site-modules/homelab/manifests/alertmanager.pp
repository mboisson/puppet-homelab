# Installs Prometheus Alertmanager bare-metal from Ubuntu APT (auto-patched by
# unattended-upgrades, ~15 MB RAM), bound strictly to 127.0.0.1:9093 and
# exposed on LAN at http://alerts.<homelab::local_domain> via Caddy.
#
# Acts as the unified alert dashboard and Silence/Mute engine for Grafana
# alerts, homelab-update-check (health, backups, reboots, updates), and
# homelab-lan-watch (new LAN devices), reusing the encrypted Gmail SMTP
# settings from homelab::update_alerts.
class homelab::alertmanager (
  Boolean $enabled                               = true,
  Integer[1, 65535] $port                        = 9093,
  String[1] $local_host                          = 'alerts',
  String[1] $resolve_timeout                     = '5m',
  Array[String[1]] $group_by                     = ['alertname', 'category'],
  String[1] $group_wait                          = '30s',
  String[1] $group_interval                      = '5m',
  String[1] $critical_repeat                     = '24h',
  String[1] $warning_repeat                      = '168h',
  String[1] $info_repeat                         = '720h',
  Boolean $smtp_require_tls                      = true,
  Optional[Boolean] $pushover_enabled            = undef,
  Optional[String[1]] $pushover_user_key         = undef,
  Optional[String[1]] $pushover_api_token        = undef,
  Enum['critical', 'warning', 'all'] $pushover_min_severity = 'critical',
  Enum['0', '1', '2'] $pushover_priority         = '1',
  String[1] $pushover_retry                      = '5m',
  String[1] $pushover_expire                     = '1h',
  String[1] $pushover_sound                      = 'siren',
  Boolean $pushover_send_resolved                = true,
  Array[Hash] $extra_receivers                   = [],
  Array[Hash] $extra_routes                      = [],
  Array[Hash] $inhibit_rules                     = [],
  Array[Hash] $mute_time_intervals               = [],
) {
  $external_url = "${homelab::local_scheme}://${local_host}.${homelab::local_domain}"
  homelab::systemd_reload { 'alertmanager': }

  $smtp_host     = $homelab::notifications::effective_smtp_host
  $smtp_port     = $homelab::notifications::effective_smtp_port
  $smtp_use_ssl  = $homelab::notifications::effective_smtp_use_ssl
  $smtp_user     = $homelab::notifications::effective_smtp_user
  $smtp_password = $homelab::notifications::effective_smtp_password
  $mail_from     = $homelab::notifications::effective_mail_from
  $mail_to       = $homelab::notifications::effective_mail_to

  $effective_pushover_enabled   = $pushover_enabled ? {
    undef   => $homelab::notifications::effective_pushover_enabled,
    default => $pushover_enabled,
  }
  $effective_pushover_user_key  = $pushover_user_key ? { undef => $homelab::notifications::effective_pushover_user_key, default => $pushover_user_key }
  $effective_pushover_api_token = $pushover_api_token ? { undef => $homelab::notifications::effective_pushover_api_token, default => $pushover_api_token }

  if $enabled {
    package { 'prometheus-alertmanager':
      ensure => installed,
    }

    file { '/var/lib/prometheus/alertmanager':
      ensure  => directory,
      owner   => 'prometheus',
      group   => 'prometheus',
      mode    => '0750',
      require => Package['prometheus-alertmanager'],
    }

    # Debian's prometheus-alertmanager package strips the upstream Elm web UI
    # and serves /usr/share/prometheus/alertmanager/ui/ when present. Deploy a
    # self-contained static UI talking to /api/v2/* while keeping the auto-patched
    # Ubuntu APT binary.
    file { '/usr/share/prometheus/alertmanager/ui':
      ensure  => directory,
      owner   => 'root',
      group   => 'root',
      mode    => '0755',
      require => Package['prometheus-alertmanager'],
    }

    file { '/usr/share/prometheus/alertmanager/ui/index.html':
      ensure  => file,
      owner   => 'root',
      group   => 'root',
      mode    => '0644',
      source  => 'puppet:///modules/homelab/alertmanager/index.html',
      require => File['/usr/share/prometheus/alertmanager/ui'],
      notify  => Service['prometheus-alertmanager'],
    }

    file { '/etc/prometheus/alertmanager.yml':
      ensure       => file,
      owner        => 'root',
      group        => 'prometheus',
      mode         => '0640',
      show_diff    => false,
      content      => template('homelab/alertmanager.yml.erb'),
      validate_cmd => '/usr/bin/amtool check-config %',
      require      => Package['prometheus-alertmanager'],
      notify       => Service['prometheus-alertmanager'],
    }

    file { '/etc/default/prometheus-alertmanager':
      ensure  => file,
      owner   => 'root',
      group   => 'root',
      mode    => '0644',
      content => "# Managed by Puppet (homelab::alertmanager)\nARGS=\"--web.listen-address=127.0.0.1:${port} --config.file=/etc/prometheus/alertmanager.yml --storage.path=/var/lib/prometheus/alertmanager --web.external-url=${external_url} --cluster.listen-address=\"\n",
      require => Package['prometheus-alertmanager'],
      notify  => Service['prometheus-alertmanager'],
    }

    file { '/etc/systemd/system/prometheus-alertmanager.service.d':
      ensure => directory,
      owner  => 'root',
      group  => 'root',
      mode   => '0755',
    }

    file { '/etc/systemd/system/prometheus-alertmanager.service.d/homelab.conf':
      ensure  => file,
      owner   => 'root',
      group   => 'root',
      mode    => '0644',
      content => epp('homelab/alertmanager-override.conf.epp'),
      require => [
        Package['prometheus-alertmanager'],
        File['/etc/systemd/system/prometheus-alertmanager.service.d'],
      ],
      notify  => [
        Homelab::Systemd_reload['alertmanager'],
        Service['prometheus-alertmanager'],
      ],
    }

    service { 'prometheus-alertmanager':
      ensure  => running,
      enable  => true,
      require => [
        Package['prometheus-alertmanager'],
        File['/var/lib/prometheus/alertmanager'],
        File['/etc/prometheus/alertmanager.yml'],
        File['/etc/default/prometheus-alertmanager'],
        File['/etc/systemd/system/prometheus-alertmanager.service.d/homelab.conf'],
        Homelab::Systemd_reload['alertmanager'],
      ],
    }
  } else {
    service { 'prometheus-alertmanager':
      ensure => stopped,
      enable => false,
    }
  }
}
