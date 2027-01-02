# Installs Grafana OSS bare metal from the official apt.grafana.com repository
# (eligible for automatic security updates via unattended-upgrades),
# auto-provisions the local VictoriaMetrics datasource, provisions local users,
# and configures Grafana 12 native bidirectional Git Sync.
class homelab::grafana (
  Boolean $enabled                             = true,
  String[1] $listen_addr                       = '127.0.0.1',
  Integer[1, 65535] $port                      = 3000,
  String[1] $local_host                        = 'grafana',
  Enum['debug', 'info', 'warn', 'error'] $log_level = 'warn',
  String[1] $root_url                          = "https://grafana.${homelab::domain}",
  String[1] $admin_user                        = 'admin',
  Optional[String[1]] $admin_password          = undef,
  Hash[String[1], Hash] $users                 = {},
  Boolean $provision_builtin_dashboards        = true,
  String[1] $builtin_dashboards_folder         = 'Infrastructure',
  Array[String[1]] $builtin_dashboards_exclude = [],
  Boolean $git_sync_enabled                    = false,
  String[1] $git_sync_repo_name                = 'homelab-dashboards',
  String[1] $git_sync_title                    = 'Homelab Dashboards',
  Optional[String[1]] $git_sync_github_url     = undef,
  String[1] $git_sync_branch                   = 'main',
  String $git_sync_path                        = 'dashboards',
  Integer[30] $git_sync_interval_seconds       = 60,
  Array[String[1]] $git_sync_workflows         = ['write', 'branch'],
  Optional[String[1]] $git_sync_github_token   = undef,
  Boolean $enable_smtp                         = true,
  String[1] $smtp_from_name                    = 'Grafana',
  Boolean $provision_alert_rules               = true,
  Optional[String[1]] $alert_rules_folder      = undef,
  Integer[50, 110] $alert_cpu_temp_celsius     = 85,
  Integer[50, 99] $alert_memory_percent        = 90,
  Integer[50, 99] $alert_disk_percent          = 85,
  Integer[0] $alert_isp_min_download_mbps      = 0,
  Integer[0] $alert_hubitat_min_free_mem_kb    = 150000,
  Hash[String[1], Hash] $alert_groups          = {},
  Array[String[1]] $allowed_cidrs              = [],
) {
  if $enabled {
    homelab::systemd_reload { 'grafana': }
    exec { 'grafana_apt_keyring':
      command  => '/usr/bin/curl -fsSL https://apt.grafana.com/gpg-full.key -o /etc/apt/keyrings/grafana.asc && /usr/bin/chmod 0644 /etc/apt/keyrings/grafana.asc',
      creates  => '/etc/apt/keyrings/grafana.asc',
      provider => 'shell',
    }

    file { '/etc/apt/sources.list.d/grafana.list':
      ensure  => file,
      owner   => 'root',
      group   => 'root',
      mode    => '0644',
      content => "deb [signed-by=/etc/apt/keyrings/grafana.asc] https://apt.grafana.com stable main\n",
      require => Exec['grafana_apt_keyring'],
      notify  => Exec['grafana_apt_update'],
    }

    exec { 'grafana_apt_update':
      command  => '/usr/bin/apt-get -o Acquire::Retries=3 update',
      unless   => '/usr/bin/apt-cache policy grafana | /usr/bin/grep -q apt.grafana.com',
      provider => 'shell',
      require  => File['/etc/apt/sources.list.d/grafana.list'],
    }

    package { 'grafana':
      ensure  => installed,
      require => [
        File['/etc/apt/sources.list.d/grafana.list'],
        Exec['grafana_apt_update'],
      ],
    }

    # Only force the public root_url when remote_access is on and Git Sync is
    # disabled. Grafana 12's Git Sync tries to register a GitHub webhook whenever
    # root_url is a non-localhost URL (failing with permission denied if the PAT
    # lacks Webhooks R/W or if Grafana sits behind Cloudflare Access, which marks
    # the repo unhealthy and stops polling). Omitting root_url keeps Git Sync in
    # reliable outbound polling mode while Caddy still serves all hostnames.
    $effective_root_url = ($homelab::remote_access and !$git_sync_enabled) ? {
      true    => $root_url,
      default => undef,
    }

    $smtp_host  = $homelab::notifications::effective_smtp_host
    $smtp_port  = $homelab::notifications::effective_smtp_port
    $smtp_user  = $homelab::notifications::effective_smtp_user
    $smtp_pass  = $homelab::notifications::effective_smtp_password
    $mail_from  = $homelab::notifications::effective_mail_from
    # Grafana's GF_SMTP_FROM_ADDRESS requires a bare email address (no "Display Name <...>").
    $mail_from_bare = ($mail_from =~ /<([^<>\s]+@[^<>\s]+)>/) ? {
      true    => regsubst($mail_from, '^.*<([^<>\s]+@[^<>\s]+)>.*$', '\1'),
      default => ($mail_from ? { undef => $smtp_user, default => $mail_from }),
    }
    $smtp_ready = $enable_smtp and $homelab::notifications::smtp_ready

    file { '/etc/grafana/homelab.env':
      ensure    => file,
      owner     => 'root',
      group     => 'grafana',
      mode      => '0640',
      show_diff => false,
      content   => epp('homelab/grafana.env.epp', {
        'listen_addr'      => $listen_addr,
        'port'             => $port,
        'log_level'        => $log_level,
        'root_url'         => $effective_root_url,
        'admin_user'       => $admin_user,
        'admin_password'   => $admin_password,
        'git_sync_enabled' => $git_sync_enabled,
        'smtp_enabled'     => $smtp_ready,
        'smtp_host'        => $smtp_ready ? { true => "${smtp_host}:${smtp_port}", default => undef },
        'smtp_user'        => $smtp_ready ? { true => $smtp_user, default => undef },
        'smtp_password'    => $smtp_ready ? { true => $smtp_pass, default => undef },
        'smtp_from_addr'   => $smtp_ready ? { true => $mail_from_bare, default => undef },
        'smtp_from_name'   => $smtp_from_name,
      }),
      require   => Package['grafana'],
      notify    => Service['grafana-server'],
    }

    file { '/etc/systemd/system/grafana-server.service.d':
      ensure => directory,
      owner  => 'root',
      group  => 'root',
      mode   => '0755',
    }

    # Drop Grafana 12 Git Sync branch-protection/ruleset warnings emitted for
    # private repos on GitHub Free (GitHub returns 403 even with Administration:read).
    $gitsync_log_filter = $git_sync_enabled ? {
      true    => "LogFilterPatterns=~.*Skipping (branch protection|ruleset) check.*logger=provisioning-repository-controller.*\n",
      default => '',
    }

    file { '/etc/systemd/system/grafana-server.service.d/homelab.conf':
      ensure  => file,
      owner   => 'root',
      group   => 'root',
      mode    => '0644',
      content => "# Managed by Puppet (homelab::grafana)\n[Service]\nEnvironmentFile=/etc/grafana/homelab.env\n${gitsync_log_filter}",
      require => [
        File['/etc/systemd/system/grafana-server.service.d'],
        File['/etc/grafana/homelab.env'],
      ],
      notify  => [
        Homelab::Systemd_reload['grafana'],
        Service['grafana-server'],
      ],
    }

    file { '/etc/grafana/provisioning/datasources/victoriametrics.yml':
      ensure  => file,
      owner   => 'root',
      group   => 'grafana',
      mode    => '0640',
      content => epp('homelab/grafana-datasource-vm.yml.epp', {
        'vm_port' => $homelab::victoriametrics::port,
      }),
      require => Package['grafana'],
      notify  => Service['grafana-server'],
    }

    if $homelab::victorialogs::enabled {
      exec { 'grafana_install_victorialogs_plugin':
        command  => 'if command -v grafana >/dev/null 2>&1; then grafana cli plugins install victoriametrics-logs-datasource; else grafana-cli plugins install victoriametrics-logs-datasource; fi',
        creates  => '/var/lib/grafana/plugins/victoriametrics-logs-datasource',
        provider => 'shell',
        require  => Package['grafana'],
        notify   => Service['grafana-server'],
      }

      file { '/etc/grafana/provisioning/datasources/victorialogs.yml':
        ensure  => file,
        owner   => 'root',
        group   => 'grafana',
        mode    => '0640',
        content => epp('homelab/grafana-datasource-vl.yml.epp', {
          'vl_port' => $homelab::victorialogs::port,
        }),
        require => [
          Package['grafana'],
          Exec['grafana_install_victorialogs_plugin'],
        ],
        notify  => Service['grafana-server'],
      }
    } else {
      file { '/etc/grafana/provisioning/datasources/victorialogs.yml':
        ensure => absent,
        notify => Service['grafana-server'],
      }
    }

    if $homelab::alertmanager::enabled {
      file { '/etc/grafana/provisioning/datasources/alertmanager.yml':
        ensure  => file,
        owner   => 'root',
        group   => 'grafana',
        mode    => '0640',
        content => epp('homelab/grafana-datasource-alertmanager.yml.epp', {
          'am_port' => $homelab::alertmanager::port,
        }),
        require => Package['grafana'],
        notify  => Service['grafana-server'],
      }
    } else {
      file { '/etc/grafana/provisioning/datasources/alertmanager.yml':
        ensure => absent,
        notify => Service['grafana-server'],
      }
    }

    $alert_backup_max_age_hours       = lookup('homelab::backup::max_age_hours', Integer[1], 'first', 36)
    $alert_router_temp_celsius        = lookup('homelab::router::alert_temp_celsius', Integer[50, 105], 'first', 85)
    $alert_expected_aimesh_nodes      = lookup('homelab::router::expected_aimesh_nodes', Integer[0], 'first', 0)
    $alert_hubitat_diag_max_age_hours = lookup('homelab::hubitat_diagnostics::max_age_hours', Integer[1], 'first', 12)
    $local_scheme                     = $homelab::local_scheme
    $local_domain                     = $homelab::local_domain

    $mon_enabled = lookup('homelab::monitoring::enabled', Boolean, 'first', false)
    $bb_enabled  = $mon_enabled and lookup('homelab::monitoring::enable_blackbox_exporter', Boolean, 'first', false)
    $alert_features = {
      'docker_stats'          => $mon_enabled and lookup('homelab::monitoring::enable_docker_stats', Boolean, 'first', false),
      'smart_stats'           => $mon_enabled and lookup('homelab::monitoring::enable_smart_stats', Boolean, 'first', false),
      'backup'                => lookup('homelab::backup::enabled', Boolean, 'first', false),
      'autodeploy'            => lookup('homelab::autodeploy::enabled', Boolean, 'first', false),
      'blackbox_icmp'         => $bb_enabled and !empty(lookup('homelab::monitoring::icmp_targets', Array[String[1]], 'first', [])),
      'blackbox_icmp_warning' => $bb_enabled and !empty(lookup('homelab::monitoring::icmp_warning_targets', Array[String[1]], 'first', [])),
      'blackbox_http'         => $bb_enabled,
      'dns'                   => $bb_enabled and lookup('homelab::dns::enabled', Boolean, 'first', false),
      'hubitat'               => !empty(lookup('homelab::hubitat2prom::instances', Hash, 'deep', {})),
      'hubitat_diagnostics'   => lookup('homelab::hubitat_diagnostics::enabled', Boolean, 'first', false),
      'reolink'               => lookup('homelab::reolink::enabled', Boolean, 'first', false),
      'router'                => lookup('homelab::router::enabled', Boolean, 'first', false),
      'speedtest'             => $mon_enabled and lookup('homelab::monitoring::enable_speedtest', Boolean, 'first', false),
      'victorialogs_anomaly'  => lookup('homelab::victorialogs::enabled', Boolean, 'first', false) and lookup('homelab::victorialogs::enable_anomaly_stats', Boolean, 'first', true),
    }

    $effective_alert_rules_folder = $alert_rules_folder ? {
      undef   => $builtin_dashboards_folder,
      default => $alert_rules_folder,
    }

    if $provision_alert_rules {
      file { '/etc/grafana/provisioning/alerting/homelab-rules.yml':
        ensure  => file,
        owner   => 'root',
        group   => 'grafana',
        mode    => '0640',
        content => template('homelab/grafana-alert-rules.yml.erb'),
        require => [
          Package['grafana'],
          File['/etc/grafana/provisioning/datasources/victoriametrics.yml'],
        ],
        notify  => Service['grafana-server'],
      }
    } else {
      file { '/etc/grafana/provisioning/alerting/homelab-rules.yml':
        ensure => absent,
        notify => Service['grafana-server'],
      }
    }

    # Pre-shipped general-interest dashboards (coexists cleanly with Grafana 12
    # Git Sync for site-specific / custom dashboards in separate folders).
    $builtin_dir = '/var/lib/grafana/dashboards/homelab'
    $hubitat_active = (
      lookup('homelab::hubitat2prom::enabled', Boolean, 'first', false) and
      !empty(lookup('homelab::hubitat2prom::instances', Hash, 'deep', {}))
    ) or !empty($homelab::hubitat_hubs)
    $builtin_enabled_map = {
      'homelab-overview' => true,
      'network'          => ($alert_features['router'] or $alert_features['dns'] or $mon_enabled),
      'dns'              => lookup('homelab::dns::enabled', Boolean, 'first', false),
      'logs'             => $homelab::victorialogs::enabled,
      'hubitat-health'   => $hubitat_active,
      'reolink'          => lookup('homelab::reolink::enabled', Boolean, 'first', false),
      'apple-health'     => lookup('homelab::healthkit::enabled', Boolean, 'first', false),
    }

    if $provision_builtin_dashboards {
      $portal_host       = lookup('homelab::portal::local_host', String[1], 'first', 'home')
      $alertmanager_host = lookup('homelab::alertmanager::local_host', String[1], 'first', 'alerts')
      $vm_host           = lookup('homelab::victoriametrics::local_host', String[1], 'first', 'vm')
      $vl_host           = lookup('homelab::victorialogs::local_host', String[1], 'first', 'logs')
      $dns_host          = lookup('homelab::dns::local_host', String[1], 'first', 'dns')
      $router_host       = lookup('homelab::router::local_host', String[1], 'first', 'router')
      $speed_host        = lookup('homelab::lan_speedtest::local_host', String[1], 'first', 'speed')
      $hubitat_hosts     = $homelab::hubitat_hubs.filter |$_, $cfg| {
        ($cfg['enabled'] != false) and ($cfg['local_host'] =~ String[1])
      }
      $hubitat_host      = empty($hubitat_hosts) ? {
        true    => 'hubitat',
        default => $hubitat_hosts[keys($hubitat_hosts)[0]]['local_host'],
      }

      file { '/var/lib/grafana/dashboards':
        ensure  => directory,
        owner   => 'root',
        group   => 'grafana',
        mode    => '0750',
        require => Package['grafana'],
      }

      file { $builtin_dir:
        ensure  => directory,
        owner   => 'root',
        group   => 'grafana',
        mode    => '0750',
        recurse => true,
        purge   => true,
        require => File['/var/lib/grafana/dashboards'],
        notify  => Service['grafana-server'],
      }

      $builtin_enabled_map.each |$slug, $is_active| {
        if $is_active and !($slug in $builtin_dashboards_exclude) {
          $raw_json = file("homelab/grafana/dashboards/${slug}.json")
          $rendered_json = $raw_json
            .regsubst('http://home\.home\.arpa', "${local_scheme}://${portal_host}.${local_domain}", 'G')
            .regsubst('http://alerts\.home\.arpa', "${local_scheme}://${alertmanager_host}.${local_domain}", 'G')
            .regsubst('http://vm\.home\.arpa', "${local_scheme}://${vm_host}.${local_domain}", 'G')
            .regsubst('http://logs\.home\.arpa', "${local_scheme}://${vl_host}.${local_domain}", 'G')
            .regsubst('http://dns\.home\.arpa', "${local_scheme}://${dns_host}.${local_domain}", 'G')
            .regsubst('http://routeur\.home\.arpa', "${local_scheme}://${router_host}.${local_domain}", 'G')
            .regsubst('http://hubitat\.home\.arpa', "${local_scheme}://${hubitat_host}.${local_domain}", 'G')
            .regsubst('http://speed\.home\.arpa', "${local_scheme}://${speed_host}.${local_domain}", 'G')

          file { "${builtin_dir}/${slug}.json":
            ensure  => file,
            owner   => 'root',
            group   => 'grafana',
            mode    => '0640',
            content => $rendered_json,
            require => File[$builtin_dir],
            notify  => Service['grafana-server'],
          }
        }
      }

      file { '/etc/grafana/provisioning/dashboards/homelab.yml':
        ensure  => file,
        owner   => 'root',
        group   => 'grafana',
        mode    => '0640',
        content => epp('homelab/grafana-dashboards.yml.epp', {
          'folder'        => $builtin_dashboards_folder,
          'dashboard_dir' => $builtin_dir,
        }),
        require => [
          Package['grafana'],
          File[$builtin_dir],
        ],
        notify  => Service['grafana-server'],
      }
    } else {
      file { '/etc/grafana/provisioning/dashboards/homelab.yml':
        ensure => absent,
        notify => Service['grafana-server'],
      }
    }

    service { 'grafana-server':
      ensure  => running,
      enable  => true,
      require => [
        Package['grafana'],
        File['/etc/systemd/system/grafana-server.service.d/homelab.conf'],
        File['/etc/grafana/provisioning/datasources/victoriametrics.yml'],
        Homelab::Systemd_reload['grafana'],
      ],
    }

    # Route Grafana-managed alerts exclusively to the external Prometheus
    # Alertmanager when enabled (preventing duplicate internal emails and
    # unifying all timed silences).
    $alertmanagers_choice = $homelab::alertmanager::enabled ? {
      true    => 'external',
      default => 'internal',
    }

    file { '/usr/local/sbin/grafana-provision-alerting':
      ensure  => file,
      owner   => 'root',
      group   => 'root',
      mode    => '0750',
      content => epp('homelab/grafana-provision-alerting.py.epp'),
    }

    file { '/etc/grafana/homelab-alerting.json':
      ensure    => file,
      owner     => 'root',
      group     => 'root',
      mode      => '0600',
      show_diff => false,
      content   => template('homelab/grafana-alerting.json.erb'),
      require   => Package['grafana'],
    }

    exec { 'grafana_provision_alerting':
      command => '/usr/local/sbin/grafana-provision-alerting',
      unless  => '/usr/local/sbin/grafana-provision-alerting --check',
      require => [
        Service['grafana-server'],
        File['/usr/local/sbin/grafana-provision-alerting'],
        File['/etc/grafana/homelab-alerting.json'],
      ],
    }

    if $users.length > 0 {
      file { '/usr/local/sbin/grafana-provision-users':
        ensure  => file,
        owner   => 'root',
        group   => 'root',
        mode    => '0750',
        content => epp('homelab/grafana-provision-users.py.epp'),
      }

      file { '/etc/grafana/homelab-users.json':
        ensure    => file,
        owner     => 'root',
        group     => 'root',
        mode      => '0600',
        show_diff => false,
        content   => template('homelab/grafana-users.json.erb'),
        require   => Package['grafana'],
      }

      exec { 'grafana_provision_users':
        command => '/usr/local/sbin/grafana-provision-users',
        unless  => '/usr/local/sbin/grafana-provision-users --check',
        require => [
          Service['grafana-server'],
          File['/usr/local/sbin/grafana-provision-users'],
          File['/etc/grafana/homelab-users.json'],
        ],
      }
    }

    # Grafana 12 native bidirectional Git Sync repository provisioning.
    if $git_sync_enabled and $git_sync_github_url != undef {
      file { '/usr/local/sbin/grafana-provision-gitsync':
        ensure  => file,
        owner   => 'root',
        group   => 'root',
        mode    => '0750',
        content => epp('homelab/grafana-provision-gitsync.py.epp'),
      }

      file { '/etc/grafana/homelab-gitsync.json':
        ensure    => file,
        owner     => 'root',
        group     => 'root',
        mode      => '0600',
        show_diff => false,
        content   => template('homelab/grafana-gitsync.json.erb'),
        require   => Package['grafana'],
      }

      exec { 'grafana_provision_gitsync':
        command => '/usr/local/sbin/grafana-provision-gitsync',
        unless  => '/usr/local/sbin/grafana-provision-gitsync --check',
        require => [
          Service['grafana-server'],
          File['/usr/local/sbin/grafana-provision-gitsync'],
          File['/etc/grafana/homelab-gitsync.json'],
        ],
      }
    }

    homelab::firewall_rule { 'grafana':
      port          => $port,
      allowed_cidrs => $allowed_cidrs,
      comment       => 'Grafana',
    }
  }
}
