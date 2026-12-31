# Daily health, update & reboot-required checker that alerts via SMTP email
# instead of auto-rebooting or auto-upgrading Home Assistant / VictoriaMetrics.
class homelab::update_alerts (
  Boolean $enabled                         = true,
  String[1] $run_schedule                  = '*-*-* 08:00:00',
  Integer[1] $remind_interval_days         = 7,
  Integer[1] $health_remind_interval_days  = 1,
  Integer[50, 99] $disk_warn_percent       = 85,
  Array[String[1]] $disk_paths             = ['/'],
  Boolean $check_smart                     = true,
  Boolean $check_fwupd                     = true,
  Integer[0] $remote_access_remind_days    = 7,
  Integer[0] $domain_expiry_warn_days      = 30,
  Integer[0] $key_expiry_warn_days         = 30,
  Optional[String[1]] $smtp_host           = undef,
  Integer[1, 65535] $smtp_port             = 587,
  Boolean $smtp_use_ssl                    = false,
  Optional[String[1]] $smtp_user           = undef,
  Optional[String[1]] $smtp_password       = undef,
  Optional[String[1]] $mail_from           = undef,
  Optional[String[1]] $mail_to             = undef,
) {
  $effective_smtp_host     = $smtp_host ? { undef => $homelab::notifications::effective_smtp_host, default => $smtp_host }
  $effective_smtp_port     = $homelab::notifications::effective_smtp_port
  $effective_smtp_use_ssl  = $homelab::notifications::effective_smtp_use_ssl
  $effective_smtp_user     = $smtp_user ? { undef => $homelab::notifications::effective_smtp_user, default => $smtp_user }
  $effective_smtp_password = $smtp_password ? { undef => $homelab::notifications::effective_smtp_password, default => $smtp_password }
  $effective_mail_from     = $mail_from ? { undef => $homelab::notifications::effective_mail_from, default => $mail_from }
  $effective_mail_to       = $mail_to ? { undef => $homelab::notifications::effective_mail_to, default => $mail_to }
  $config_dir          = '/etc/homelab'
  $state_dir           = '/var/lib/homelab-update-check'
  $check_script        = '/usr/local/sbin/homelab-update-check'
  $smartd_alert_script = '/usr/local/sbin/homelab-smartd-alert'
  homelab::systemd_reload { 'update_alerts': }
  $ha_containers       = $homelab::homeassistant::auto_update ? {
    true    => [],
    default => $homelab::homeassistant::instances.map |$_, $cfg| { $cfg['container_name'] },
  }
  $scrypted_update_chk = ($homelab::scrypted::enabled and !$homelab::scrypted::auto_update) ? {
    true    => [{
      'label'        => 'Scrypted',
      'container'    => $homelab::scrypted::container_name,
      'image'        => $homelab::scrypted::image,
      'compose_file' => "${homelab::base_dir}/scrypted/compose.yml",
    }],
    default => [],
  }
  $homebox_update_chk = ($homelab::homebox::enabled and !$homelab::homebox::auto_update) ? {
    true    => [{
      'label'        => 'Homebox',
      'container'    => $homelab::homebox::container_name,
      'image'        => $homelab::homebox::image,
      'compose_file' => "${homelab::base_dir}/homebox/compose.yml",
    }],
    default => [],
  }
  $wallos_update_chk = ($homelab::wallos::enabled and !$homelab::wallos::auto_update) ? {
    true    => [{
      'label'        => 'Wallos',
      'container'    => $homelab::wallos::container_name,
      'image'        => $homelab::wallos::image,
      'compose_file' => "${homelab::base_dir}/wallos/compose.yml",
    }],
    default => [],
  }
  $speedtest_update_chk = ($homelab::lan_speedtest::enabled and !$homelab::lan_speedtest::auto_update) ? {
    true    => [{
      'label'        => 'LAN Speedtest (OpenSpeedTest)',
      'container'    => $homelab::lan_speedtest::container_name,
      'image'        => $homelab::lan_speedtest::image,
      'compose_file' => "${homelab::base_dir}/lan-speedtest/compose.yml",
    }],
    default => [],
  }
  $nextcloud_update_chk = ($homelab::nextcloud::enabled and !$homelab::nextcloud::auto_update) ? {
    true    => [{
      'label'        => 'Nextcloud',
      'container'    => $homelab::nextcloud::container_name,
      'image'        => $homelab::nextcloud::image,
      'compose_file' => "${homelab::base_dir}/nextcloud/compose.yml",
    }],
    default => [],
  }
  $optional_docker_containers = $scrypted_update_chk + $homebox_update_chk + $wallos_update_chk + $speedtest_update_chk + $nextcloud_update_chk
  $backup_enabled      = $homelab::backup::enabled
  $backup_targets      = keys($homelab::backup::targets.filter |$_, $cfg| { $cfg['enabled'] == true })
  $backup_hubitat_hubs = keys($homelab::backup::enabled_hubitat_hubs)
  $backup_router       = ($homelab::router::enabled and $homelab::router::enable_backup)
  $router_audit_bin    = ($homelab::router::enabled and $homelab::router::enable_audit) ? {
    true    => $homelab::router::stats_bin,
    default => undef,
  }
  $backup_max_age_hrs         = $homelab::backup::max_age_hours
  $backup_status_file         = '/var/lib/homelab-backup/status.json'
  $hubitat_export_enabled     = $homelab::hubitat_export::active
  $hubitat_export_status_file = $homelab::hubitat_export::status_file
  $hubitat_export_max_age_hrs = $homelab::hubitat_export::max_age_hours
  $adguard_enabled            = $homelab::dns::enabled
  $adguard_binary             = '/usr/local/bin/AdGuardHome'
  $vm_enabled                 = !$homelab::victoriametrics::auto_update
  $vl_enabled                 = ($homelab::victorialogs::enabled and !$homelab::victorialogs::auto_update)
  $vl_binary                  = '/usr/local/bin/victoria-logs-prod'
  $bluetooth_enabled          = $homelab::enable_bluetooth
  $bluetooth_disable_autosusp = $homelab::bluetooth::disable_autosuspend
  $bluetooth_usb_devices       = $homelab::bluetooth::usb_no_autosuspend_devices
  $bluetooth_disabled_adapters = $homelab::bluetooth::disabled_adapters
  $bluetooth_firmware_files    = $homelab::bluetooth::firmware_files
  $remote_access_on           = $homelab::remote_access
  $domain_name              = $homelab::domain
  $gpg_allowed_signers_file = '/etc/puppetlabs/puppet/gnupg/allowed-signers.asc'
  $eyaml_public_key_file    = '/etc/puppetlabs/puppet/eyaml/public_key.pkcs7.pem'
  $alertmanager_url         = $homelab::alertmanager::enabled ? {
    true    => "http://127.0.0.1:${homelab::alertmanager::port}",
    default => undef,
  }

  file { $state_dir:
    ensure => directory,
    owner  => 'root',
    group  => 'root',
    mode   => '0750',
  }

  file { "${config_dir}/update-alerts.json":
    ensure    => file,
    owner     => 'root',
    group     => 'root',
    mode      => '0600',
    show_diff => false,
    content   => template('homelab/update-alerts.json.erb'),
    require   => File[$config_dir],
  }

  file { $check_script:
    ensure  => file,
    owner   => 'root',
    group   => 'root',
    mode    => '0750',
    content => epp('homelab/update-check.py.epp'),
  }

  file { '/etc/systemd/system/homelab-update-check.service':
    ensure  => file,
    owner   => 'root',
    group   => 'root',
    mode    => '0644',
    content => epp('homelab/update-check.service.epp', {
      'check_script' => $check_script,
    }),
    require => [
      File[$check_script],
      File["${config_dir}/update-alerts.json"],
      File[$state_dir],
    ],
    notify  => Homelab::Systemd_reload['update_alerts'],
  }

  file { '/etc/systemd/system/homelab-update-check.timer':
    ensure  => file,
    owner   => 'root',
    group   => 'root',
    mode    => '0644',
    content => epp('homelab/generic.timer.epp', {
      'description'          => 'Daily homelab update and reboot-required check timer',
      'managed_by'           => 'homelab::update_alerts',
      'schedule'             => $run_schedule,
      'randomized_delay_sec' => '10min',
      'persistent'           => true,
    }),
    require => File['/etc/systemd/system/homelab-update-check.service'],
    notify  => [
      Homelab::Systemd_reload['update_alerts'],
      Service['homelab-update-check.timer'],
    ],
  }

  service { 'homelab-update-check.timer':
    ensure  => $enabled ? { true => running, default => stopped },
    enable  => $enabled,
    require => [
      File['/etc/systemd/system/homelab-update-check.service'],
      File['/etc/systemd/system/homelab-update-check.timer'],
      Homelab::Systemd_reload['update_alerts'],
    ],
  }

  if $enabled and $check_fwupd {
    package { 'fwupd':
      ensure => installed,
    }
  }

  # Real-time SMART monitoring daemon (smartd) with scheduled weekly short and
  # monthly long self-tests, routing drive alerts straight into Alertmanager.
  file { $smartd_alert_script:
    ensure  => file,
    owner   => 'root',
    group   => 'root',
    mode    => '0750',
    content => epp('homelab/smartd-alert.py.epp'),
  }

  if $enabled and $check_smart {
    file { '/etc/smartd.conf':
      ensure  => file,
      owner   => 'root',
      group   => 'root',
      mode    => '0644',
      content => epp('homelab/smartd.conf.epp', {
        'alert_script' => $smartd_alert_script,
      }),
      require => [
        Package['smartmontools'],
        File[$smartd_alert_script],
      ],
      notify  => Service['smartmontools'],
    }

    service { 'smartmontools':
      ensure  => running,
      enable  => true,
      require => [
        Package['smartmontools'],
        File['/etc/smartd.conf'],
        File[$smartd_alert_script],
        File["${config_dir}/update-alerts.json"],
      ],
    }
  }
}
