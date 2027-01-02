# Installs an end-to-end post-deploy smoke test (/usr/local/sbin/homelab-smoke-test)
# dynamically driven by Hiera configuration. Verifies systemd services & timers,
# zero failed units, Docker containers, local HTTP health endpoints, VictoriaMetrics
# scrape targets, DNSSEC/SSHFP/ad-blocking/split-DNS, Caddy local routes & Portal
# read-only proxy enforcement, UFW + DOCKER-USER firewall, and backup status.
class homelab::smoke_test (
  Array[Integer[1, 65535]] $extra_allowed_tcp_ports = [],
) {
  $config_file = '/etc/homelab/smoke-test.json'
  $smoke_bin   = '/usr/local/sbin/homelab-smoke-test'

  package { 'bind9-dnsutils':
    ensure => installed,
  }

  # Expected active services
  $base_services = ['docker', 'victoriametrics']
  $opt_docker_fw = ($homelab::hardening::enabled and $homelab::hardening::manage_firewall) ? { true => ['homelab-docker-firewall'], default => [] }
  $opt_bluetooth = $homelab::enable_bluetooth ? { true => ['bluetooth'], default => [] }
  $opt_fail2ban  = ($homelab::hardening::enabled and $homelab::hardening::enable_fail2ban) ? { true => ['fail2ban'], default => [] }
  $opt_grafana   = $homelab::grafana::enabled ? { true => ['grafana-server'], default => [] }
  $opt_am        = $homelab::alertmanager::enabled ? { true => ['prometheus-alertmanager'], default => [] }
  $opt_vl        = $homelab::victorialogs::enabled ? { true => ['victorialogs'], default => [] }
  $opt_vl_jrn    = ($homelab::victorialogs::enabled and $homelab::victorialogs::enable_journald_upload) ? { true => ['systemd-journal-upload'], default => [] }
  $opt_vl_docker = ($homelab::victorialogs::enabled and $homelab::victorialogs::enable_docker_logs) ? { true => ['homelab-docker-logs'], default => [] }
  $opt_vl_syslog = ($homelab::victorialogs::enabled and $homelab::victorialogs::syslog_relay_active) ? { true => ['homelab-syslog-relay'], default => [] }
  $opt_router_ssh = $homelab::router::ssh_mux_active ? { true => ['homelab-router-ssh'], default => [] }
  $opt_vl_hubs   = ($homelab::victorialogs::enabled and $homelab::victorialogs::enable_hubitat_logs) ? {
    true    => keys($homelab::victorialogs::enabled_hubitat_logs).map |$n| { "hubitat2logs@${n}" },
    default => [],
  }
  $opt_node_exp  = ($homelab::monitoring::enabled and $homelab::monitoring::enable_node_exporter) ? { true => ['prometheus-node-exporter'], default => [] }
  $opt_bb_exp    = ($homelab::monitoring::enabled and $homelab::monitoring::enable_blackbox_exporter) ? { true => ['prometheus-blackbox-exporter'], default => [] }
  $opt_dns       = $homelab::dns::enabled ? { true => ['unbound', 'adguardhome'], default => [] }
  $caddy_active  = $homelab::remote_access or $homelab::caddy::local_access
  $opt_caddy     = $caddy_active ? { true => ['caddy'], default => [] }
  $opt_cf        = $homelab::remote_access ? { true => ['cloudflared'], default => [] }
  $hub_services  = $homelab::hubitat2prom::active ? {
    true    => keys($homelab::hubitat2prom::instances).map |$n| { "hubitat2prom@${n}" },
    default => [],
  }
  $hk_services   = $homelab::healthkit::active ? {
    true    => keys($homelab::healthkit::instances).map |$n| { "healthkit-ingester@${n}" },
    default => [],
  }

  $expected_services = $base_services + $opt_docker_fw + $opt_bluetooth + $opt_fail2ban + $opt_grafana + $opt_am + $opt_vl + $opt_vl_jrn + $opt_vl_docker + $opt_vl_syslog + $opt_router_ssh + $opt_vl_hubs + $opt_node_exp + $opt_bb_exp + $opt_dns + $opt_caddy + $opt_cf + $hub_services + $hk_services

  # Services expected to be stopped (e.g. cloudflared when remote_access is false)
  $stopped_cf    = $homelab::remote_access ? { false => ['cloudflared'], default => [] }
  $stopped_caddy = $caddy_active ? { false => ['caddy'], default => [] }
  $stopped_vl    = $homelab::victorialogs::enabled ? { false => ['victorialogs', 'systemd-journal-upload', 'homelab-docker-logs', 'homelab-syslog-relay'], default => [] }
  $expected_stopped = $stopped_cf + $stopped_caddy + $stopped_vl

  # Expected active timers
  $t_autodeploy = $homelab::autodeploy::enabled ? { true => ['puppet-homelab-sync.timer'], default => [] }
  $t_hub_sync   = ($homelab::hubitat2prom::overlay_active and $homelab::hubitat2prom::config_autodeploy) ? { true => ['hubitat2prom-sync.timer'], default => [] }
  $t_hub_export = $homelab::hubitat_export::active ? { true => ['homelab-hubitat-export.timer'], default => [] }
  $t_hub_diag   = $homelab::hubitat_diagnostics::active ? {
    true    => keys($homelab::hubitat_diagnostics::active_instances).map |$name| { "homelab-hubitat-diagnostics-${name}.timer" },
    default => [],
  }
  $t_reolink    = $homelab::reolink::active ? { true => ['homelab-reolink-stats.timer'], default => [] }
  $t_alerts     = $homelab::update_alerts::enabled ? { true => ['homelab-update-check.timer'], default => [] }
  $t_dns_report = ($homelab::dns::enabled and $homelab::dns::report_enabled) ? { true => ['homelab-dns-report.timer'], default => [] }
  $t_heartbeat  = ($homelab::monitoring::enabled and $homelab::monitoring::heartbeat_url != undef and $homelab::monitoring::heartbeat_url !~ /REPLACE_/) ? { true => ['homelab-heartbeat.timer'], default => [] }
  $t_speedtest  = ($homelab::monitoring::enabled and $homelab::monitoring::enable_node_exporter and $homelab::monitoring::enable_speedtest) ? { true => ['homelab-speedtest.timer'], default => [] }
  $t_docker_st  = ($homelab::monitoring::enabled and $homelab::monitoring::enable_node_exporter and $homelab::monitoring::enable_docker_stats) ? { true => ['homelab-docker-stats.timer'], default => [] }
  $t_smart_st   = ($homelab::monitoring::enabled and $homelab::monitoring::enable_node_exporter and $homelab::monitoring::enable_smart_stats) ? { true => ['homelab-smart-stats.timer'], default => [] }
  $t_router_st  = ($homelab::router::enabled and $homelab::router::enable_stats) ? { true => ['homelab-router-stats.timer'], default => [] }
  $t_lan_watch  = $homelab::lan_watch::enabled ? { true => ['homelab-lan-watch.timer'], default => [] }
  $t_nextcloud  = $homelab::nextcloud::enabled ? { true => ['nextcloud-cron.timer'], default => [] }
  $t_certbot    = $homelab::local_tls_active ? { true => ['certbot.timer'], default => [] }
  $enabled_bkp_targets = keys($homelab::backup::targets.filter |$_, $cfg| { $cfg['enabled'] == true })
  $bkp_active   = $homelab::backup::enabled and ($enabled_bkp_targets.length > 0)
  $t_backup     = $bkp_active ? {
    true    => ['homelab-backup.timer', 'homelab-backup-check.timer', 'homelab-backup-verify.timer'],
    default => [],
  }
  $t_vm_upd     = $homelab::victoriametrics::auto_update ? { true => ['victoriametrics-update.timer'], default => [] }
  $t_vl_upd     = ($homelab::victorialogs::enabled and $homelab::victorialogs::auto_update) ? { true => ['victorialogs-update.timer'], default => [] }
  $t_ha_upd     = $homelab::homeassistant::auto_update ? { true => ['homeassistant-update.timer'], default => [] }
  $t_sc_upd     = ($homelab::scrypted::enabled and $homelab::scrypted::auto_update) ? { true => ['scrypted-update.timer'], default => [] }
  $t_hb_upd     = ($homelab::homebox::enabled and $homelab::homebox::auto_update) ? { true => ['homebox-update.timer'], default => [] }
  $t_wl_upd     = ($homelab::wallos::enabled and $homelab::wallos::auto_update) ? { true => ['wallos-update.timer'], default => [] }
  $t_sp_upd     = ($homelab::lan_speedtest::enabled and $homelab::lan_speedtest::auto_update) ? { true => ['lan-speedtest-update.timer'], default => [] }
  $t_nc_upd     = ($homelab::nextcloud::enabled and $homelab::nextcloud::auto_update) ? { true => ['nextcloud-update.timer'], default => [] }
  $t_auto_upd   = $t_vm_upd + $t_vl_upd + $t_ha_upd + $t_sc_upd + $t_hb_upd + $t_wl_upd + $t_sp_upd + $t_nc_upd
  $t_jobs       = $homelab::jobs::active_jobs.map |$jname, $jcfg| {
    $u = $jcfg['unit_name'] ? { String[1] => $jcfg['unit_name'], default => "homelab-job-${jname}" }
    "${u}.timer"
  }
  $expected_timers = ['fstrim.timer'] + $t_autodeploy + $t_hub_sync + $t_hub_export + $t_hub_diag + $t_reolink + $t_alerts + $t_dns_report + $t_heartbeat + $t_speedtest + $t_docker_st + $t_smart_st + $t_router_st + $t_lan_watch + $t_nextcloud + $t_certbot + $t_backup + $t_auto_upd + $t_jobs

  # Expected Docker containers (running vs. explicitly stopped when disabled)
  $ha_containers        = $homelab::homeassistant::instances.map |$_, $cfg| { $cfg['container_name'] }
  $scrypted_containers  = $homelab::scrypted::enabled ? { true => [$homelab::scrypted::container_name], default => [] }
  $homebox_containers   = $homelab::homebox::enabled ? { true => [$homelab::homebox::container_name], default => [] }
  $wallos_containers    = $homelab::wallos::enabled ? { true => [$homelab::wallos::container_name], default => [] }
  $speedtest_containers = $homelab::lan_speedtest::enabled ? { true => [$homelab::lan_speedtest::container_name], default => [] }
  $nextcloud_containers = $homelab::nextcloud::enabled ? {
    true    => [$homelab::nextcloud::container_name, $homelab::nextcloud::db_container_name, $homelab::nextcloud::redis_container_name],
    default => [],
  }
  $docker_containers    = $ha_containers + $scrypted_containers + $homebox_containers + $wallos_containers + $speedtest_containers + $nextcloud_containers

  $stopped_scrypted            = $homelab::scrypted::enabled ? { false => [$homelab::scrypted::container_name], default => [] }
  $stopped_homebox             = $homelab::homebox::enabled ? { false => [$homelab::homebox::container_name], default => [] }
  $stopped_wallos              = $homelab::wallos::enabled ? { false => [$homelab::wallos::container_name], default => [] }
  $stopped_speedtest           = $homelab::lan_speedtest::enabled ? { false => [$homelab::lan_speedtest::container_name], default => [] }
  $stopped_nextcloud           = $homelab::nextcloud::enabled ? {
    false   => [$homelab::nextcloud::container_name, $homelab::nextcloud::db_container_name, $homelab::nextcloud::redis_container_name],
    default => [],
  }
  $expected_stopped_containers = $stopped_scrypted + $stopped_homebox + $stopped_wallos + $stopped_speedtest + $stopped_nextcloud

  # Local HTTP health endpoints
  $ha_http = $homelab::homeassistant::instances.map |$n, $cfg| {
    {
      'name'    => "Home Assistant (${n})",
      'url'     => "http://127.0.0.1:${cfg['port']}/",
      'codes'   => [200, 302, 401],
    }
  }
  $hub_http = $homelab::hubitat2prom::active ? {
    true    => $homelab::hubitat2prom::instances.map |$n, $cfg| {
      {
        'name'    => "Hubitat2Prom (${n})",
        'url'     => "http://127.0.0.1:${cfg['port']}/info",
        'codes'   => [200],
      }
    },
    default => [],
  }
  $hk_http = $homelab::healthkit::active ? {
    true    => $homelab::healthkit::instances.map |$n, $cfg| {
      {
        'name'    => "HealthKit Ingester (${n})",
        'url'     => "http://127.0.0.1:${cfg['port']}/collect",
        'codes'   => [200, 400, 405],
      }
    },
    default => [],
  }
  $core_http = [
    {
      'name'  => 'VictoriaMetrics',
      'url'   => "http://127.0.0.1:${homelab::victoriametrics::port}/health",
      'codes' => [200],
    },
  ]
  $gr_http = $homelab::grafana::enabled ? {
    true    => [{ 'name' => 'Grafana', 'url' => "http://127.0.0.1:${homelab::grafana::port}/api/health", 'codes' => [200], 'json_key' => 'database', 'json_val' => 'ok' }],
    default => [],
  }
  $am_http = $homelab::alertmanager::enabled ? {
    true    => [{ 'name' => 'Alertmanager', 'url' => "http://127.0.0.1:${homelab::alertmanager::port}/-/healthy", 'codes' => [200] }],
    default => [],
  }
  $ad_http = $homelab::dns::enabled ? {
    true    => [{ 'name' => 'AdGuard Home UI', 'url' => "http://127.0.0.1:${homelab::dns::web_port}/", 'codes' => [200, 302] }],
    default => [],
  }
  $ne_http = ($homelab::monitoring::enabled and $homelab::monitoring::enable_node_exporter) ? {
    true    => [{ 'name' => 'Node Exporter', 'url' => "http://127.0.0.1:${homelab::monitoring::node_exporter_port}/", 'codes' => [200] }],
    default => [],
  }
  $bb_http = ($homelab::monitoring::enabled and $homelab::monitoring::enable_blackbox_exporter) ? {
    true    => [{ 'name' => 'Blackbox Exporter', 'url' => "http://127.0.0.1:${homelab::monitoring::blackbox_exporter_port}/metrics", 'codes' => [200] }],
    default => [],
  }
  $scrypted_http = $homelab::scrypted::enabled ? {
    true    => [{ 'name' => 'Scrypted', 'url' => "http://127.0.0.1:${homelab::scrypted::http_port}/", 'codes' => [200, 301, 302, 303, 307, 308] }],
    default => [],
  }
  $homebox_http = $homelab::homebox::enabled ? {
    true    => [{ 'name' => 'Homebox', 'url' => "http://127.0.0.1:${homelab::homebox::port}/api/v1/status", 'codes' => [200] }],
    default => [],
  }
  $wallos_http = $homelab::wallos::enabled ? {
    true    => [{ 'name' => 'Wallos', 'url' => "http://127.0.0.1:${homelab::wallos::port}/", 'codes' => [200, 301, 302, 303, 307, 308] }],
    default => [],
  }
  $speedtest_http = $homelab::lan_speedtest::enabled ? {
    true    => [{ 'name' => 'LAN Speedtest (OpenSpeedTest)', 'url' => "http://127.0.0.1:${homelab::lan_speedtest::port}/", 'codes' => [200] }],
    default => [],
  }
  $vl_http = $homelab::victorialogs::enabled ? {
    true    => [{ 'name' => 'VictoriaLogs', 'url' => "http://127.0.0.1:${homelab::victorialogs::port}/health", 'codes' => [200] }],
    default => [],
  }
  $nextcloud_http = $homelab::nextcloud::enabled ? {
    true    => [{ 'name' => 'Nextcloud', 'url' => "http://127.0.0.1:${homelab::nextcloud::port}/status.php", 'codes' => [200] }],
    default => [],
  }
  $http_checks = $core_http + $gr_http + $am_http + $ad_http + $ne_http + $bb_http + $ha_http + $hub_http + $hk_http + $scrypted_http + $homebox_http + $wallos_http + $speedtest_http + $vl_http + $nextcloud_http

  # Local split-DNS & Caddy HTTP routes
  $vhost_routes = $homelab::caddy::effective_vhosts.reduce([]) |$memo, $pair| {
    $cfg = $pair[1]
    if $cfg['local_host'] {
      $is_local_upstream = ($cfg['upstream'] =~ /^https?:\/\/(127\.0\.0\.1|localhost)/)
      $path = ($cfg['local_host'] =~ /^health/) ? { true => '/collect', default => '/' }
      $codes = ($cfg['local_host'] =~ /^health/) ? { true => [200, 400, 405], default => [200, 301, 302, 303, 307, 308, 401] }
      $memo + [{
        'host'     => "${cfg['local_host']}.${homelab::local_domain}",
        'path'     => $path,
        'codes'    => $codes,
        'external' => !$is_local_upstream,
      }]
    } else {
      $memo
    }
  }
  $portal_routes = $homelab::portal::enabled ? {
    true    => [{ 'host' => "${homelab::portal::local_host}.${homelab::local_domain}", 'path' => '/', 'codes' => [200], 'external' => false }],
    default => [],
  }
  $am_routes = $homelab::alertmanager::enabled ? {
    true    => [{ 'host' => "${homelab::alertmanager::local_host}.${homelab::local_domain}", 'path' => '/-/healthy', 'codes' => [200], 'external' => false }],
    default => [],
  }
  $scrypted_routes = $homelab::scrypted::enabled ? {
    true    => [{ 'host' => "${homelab::scrypted::local_host}.${homelab::local_domain}", 'path' => '/', 'codes' => [200, 301, 302, 303, 307, 308], 'external' => false }],
    default => [],
  }
  $homebox_routes = $homelab::homebox::enabled ? {
    true    => [{ 'host' => "${homelab::homebox::local_host}.${homelab::local_domain}", 'path' => '/api/v1/status', 'codes' => [200], 'external' => false }],
    default => [],
  }
  $wallos_routes = $homelab::wallos::enabled ? {
    true    => [{ 'host' => "${homelab::wallos::local_host}.${homelab::local_domain}", 'path' => '/', 'codes' => [200, 301, 302, 303, 307, 308], 'external' => false }],
    default => [],
  }
  $speedtest_routes = $homelab::lan_speedtest::enabled ? {
    true    => [{ 'host' => "${homelab::lan_speedtest::local_host}.${homelab::local_domain}", 'path' => '/', 'codes' => [200], 'external' => false }],
    default => [],
  }
  $vl_routes = $homelab::victorialogs::enabled ? {
    true    => [{ 'host' => "${homelab::victorialogs::local_host}.${homelab::local_domain}", 'path' => '/health', 'codes' => [200], 'external' => false }],
    default => [],
  }
  $nextcloud_routes = $homelab::nextcloud::enabled ? {
    true    => [{ 'host' => "${homelab::nextcloud::local_host}.${homelab::local_domain}", 'path' => '/status.php', 'codes' => [200], 'external' => false }],
    default => [],
  }
  $builtin_local_hosts = [
    $homelab::scrypted::local_host,
    $homelab::homebox::local_host,
    $homelab::wallos::local_host,
    $homelab::lan_speedtest::local_host,
    $homelab::victorialogs::local_host,
    $homelab::nextcloud::local_host,
  ]
  $extra_local_routes = $homelab::caddy::effective_local_vhosts.reduce([]) |$memo, $pair| {
    $lh  = $pair[0]
    $cfg = $pair[1]
    if $lh in $builtin_local_hosts {
      $memo
    } else {
      $is_local_upstream = ($cfg['upstream'] =~ /^https?:\/\/(127\.0\.0\.1|localhost)/)
      $memo + [{
        'host'     => "${lh}.${homelab::local_domain}",
        'path'     => '/',
        'codes'    => [200, 301, 302, 303, 307, 308, 401],
        'external' => !$is_local_upstream,
      }]
    }
  }
  $local_routes = $portal_routes + $am_routes + $scrypted_routes + $homebox_routes + $wallos_routes + $speedtest_routes + $vl_routes + $nextcloud_routes + $extra_local_routes + $vhost_routes

  $vm_port              = $homelab::victoriametrics::port
  $am_enabled           = $homelab::alertmanager::enabled
  $am_port              = $homelab::alertmanager::port
  $caddy_local_access   = $homelab::caddy::local_access
  $caddy_http_port      = $homelab::caddy::http_port
  $caddy_local_tls      = $homelab::local_tls_active
  $caddy_https_port     = $homelab::caddy::https_port
  $caddy_tls_cert       = $homelab::caddy::tls_cert_path
  $portal_enabled       = $homelab::portal::enabled
  $portal_fqdn          = "${homelab::portal::local_host}.${homelab::local_domain}"
  $dns_enabled          = $homelab::dns::enabled
  $dns_port             = $homelab::dns::dns_port
  $unbound_port         = $homelab::dns::unbound_port
  $split_dns_enabled    = $homelab::dns::split_dns_enabled
  $expected_local_ip    = $homelab::dns::effective_local_ip
  $manage_firewall      = ($homelab::hardening::enabled and $homelab::hardening::manage_firewall)
  $lan_cidr             = $homelab::hardening::lan_cidr
  $trusted_vpn_cidrs    = $homelab::hardening::trusted_vpn_cidrs
  $backup_status_file          = $homelab::backup::status_file
  $backup_max_age_hours        = $homelab::backup::max_age_hours
  $bluetooth_enabled           = $homelab::enable_bluetooth
  $bluetooth_disable_autosusp  = $homelab::bluetooth::disable_autosuspend
  $bluetooth_usb_devices       = $homelab::bluetooth::usb_no_autosuspend_devices
  $bluetooth_disabled_adapters = $homelab::bluetooth::disabled_adapters
  $bluetooth_firmware_files    = $homelab::bluetooth::firmware_files

  # Listening-port audit allowlists (TCP):
  # - expected_exposed_tcp_ports: services intentionally bound on 0.0.0.0 / :: / LAN IP
  # - loopback_only_tcp_ports: services that MUST stay bound strictly to 127.0.0.1 / ::1
  $ssh_port_list        = [$homelab::hardening::ssh_port]
  $caddy_port_list      = $caddy_active ? {
    true    => $homelab::local_tls_active ? {
      true    => [$homelab::caddy::http_port, $homelab::caddy::https_port],
      default => [$homelab::caddy::http_port],
    },
    default => [],
  }
  $vm_port_list         = ($homelab::victoriametrics::bind_addr != '127.0.0.1') ? { true => [$homelab::victoriametrics::port], default => [] }
  $grafana_port_list    = ($homelab::grafana::enabled and $homelab::grafana::listen_addr != '127.0.0.1') ? { true => [$homelab::grafana::port], default => [] }
  $dns_port_list        = $homelab::dns::enabled ? { true => [$homelab::dns::dns_port, $homelab::dns::web_port], default => [] }
  $ha_has_host_net      = $homelab::homeassistant::instances.any |$_, $cfg| { $cfg['network_mode'] == 'host' }
  $ha_go2rtc_ports      = $ha_has_host_net ? { true => [18555], default => [] }
  $ha_port_list         = $homelab::homeassistant::instances.map |$_, $cfg| { $cfg['port'] } + $ha_go2rtc_ports
  $hub_port_list        = ($homelab::hubitat2prom::bind_addr != '127.0.0.1') ? {
    true    => $homelab::hubitat2prom::instances.map |$_, $cfg| { $cfg['port'] },
    default => [],
  }
  $hk_port_list         = ($homelab::healthkit::bind_addr != '127.0.0.1') ? {
    true    => $homelab::healthkit::instances.map |$_, $cfg| { $cfg['port'] },
    default => [],
  }
  # Scrypted binds its web HTTP/HTTPS UI ports plus internal plugin/RPC port 10081 in host mode.
  $scrypted_port_list   = $homelab::scrypted::enabled ? { true => [$homelab::scrypted::http_port, $homelab::scrypted::https_port, 10081], default => [] }
  $expected_exposed_tcp_ports = unique(
    $ssh_port_list + $caddy_port_list + $vm_port_list + $grafana_port_list +
    $dns_port_list + $ha_port_list + $hub_port_list + $hk_port_list +
    $scrypted_port_list + $extra_allowed_tcp_ports
  )

  $lo_am        = $homelab::alertmanager::enabled ? { true => [$homelab::alertmanager::port], default => [] }
  $lo_ne        = ($homelab::monitoring::enabled and $homelab::monitoring::enable_node_exporter) ? { true => [$homelab::monitoring::node_exporter_port], default => [] }
  $lo_bb        = ($homelab::monitoring::enabled and $homelab::monitoring::enable_blackbox_exporter) ? { true => [$homelab::monitoring::blackbox_exporter_port], default => [] }
  $lo_unbound   = $homelab::dns::enabled ? { true => [$homelab::dns::unbound_port], default => [] }
  $lo_homebox   = $homelab::homebox::enabled ? { true => [$homelab::homebox::port], default => [] }
  $lo_wallos    = $homelab::wallos::enabled ? { true => [$homelab::wallos::port], default => [] }
  $lo_speedtest = $homelab::lan_speedtest::enabled ? { true => [$homelab::lan_speedtest::port], default => [] }
  $lo_vl        = ($homelab::victorialogs::enabled and $homelab::victorialogs::bind_addr == '127.0.0.1') ? { true => [$homelab::victorialogs::port], default => [] }
  $lo_nextcloud = $homelab::nextcloud::enabled ? { true => [$homelab::nextcloud::port], default => [] }
  $loopback_only_tcp_ports = unique($lo_am + $lo_ne + $lo_bb + $lo_unbound + $lo_homebox + $lo_wallos + $lo_speedtest + $lo_vl + $lo_nextcloud)

  $hubitat_diag_active        = $homelab::hubitat_diagnostics::active
  $hubitat_diag_status_file   = $homelab::hubitat_diagnostics::status_file
  $hubitat_diag_max_age_hours = $homelab::hubitat_diagnostics::max_age_hours

  file { $config_file:
    ensure  => file,
    owner   => 'root',
    group   => 'root',
    mode    => '0640',
    content => template('homelab/smoke-test.json.erb'),
    require => File['/etc/homelab'],
  }

  file { $smoke_bin:
    ensure  => file,
    owner   => 'root',
    group   => 'root',
    mode    => '0750',
    content => epp('homelab/smoke-test.py.epp', {
      'config_file' => $config_file,
    }),
    require => [
      Package['bind9-dnsutils'],
      File[$config_file],
    ],
  }
}
