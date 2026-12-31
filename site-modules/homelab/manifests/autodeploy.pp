# Configures pull-based auto-deployment from the code repository (and optional
# separate private site-config repository) via a systemd timer (default: every
# 5 minutes), using read-only SSH deploy keys (or HTTPS for public code) and
# isolated per-repository GnuPG commit signature verification before applying.
class homelab::autodeploy (
  Boolean $enabled                                            = false,
  String[1] $repo_dir                                         = '/opt/puppet-homelab',
  Optional[String[1]] $repo_url                               = undef,
  String[1] $branch                                           = 'main',
  Optional[String[1]] $config_repo_url                        = undef,
  String[1] $config_repo_dir                                  = '/opt/puppet-homelab-config',
  String[1] $config_repo_branch                               = 'main',
  String[1] $interval                                         = '5min',
  String[1] $deploy_key_path                                  = '/etc/puppetlabs/puppet/deploy_key',
  Optional[String[1]] $deploy_key_content                     = undef,
  String[1] $config_deploy_key_path                           = '/etc/puppetlabs/puppet/config_deploy_key',
  Optional[String[1]] $config_deploy_key_content              = undef,
  Boolean $verify_signature                                   = true,
  Boolean $trust_github_webflow                               = false,
  Boolean $pre_merge_validate                                 = true,
  String[1] $gpg_pubkey_file                                  = '/opt/puppet-homelab/keys/upstream-signers.asc',
  Array[String[1]] $allowed_gpg_fingerprints                  = [],
  Optional[Boolean] $config_verify_signature                  = undef,
  Optional[Boolean] $config_trust_github_webflow              = undef,
  Optional[String[1]] $config_gpg_pubkey_file                 = undef,
  Optional[Array[String[1]]] $config_allowed_gpg_fingerprints = undef,
  Array[String[1]] $ssh_known_hosts                           = [
    'github.com ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAIOMqqnkVzrm0SdG6UOoqKLsabgH5C9okWi0dh2l9GKJl',
  ],
) {
  $gnupg_dir        = '/etc/puppetlabs/puppet/gnupg'
  $config_gnupg_dir = '/etc/puppetlabs/puppet/gnupg-config'
  $eyaml_dir        = '/etc/puppetlabs/puppet/eyaml'
  $known_hosts_file = '/etc/puppetlabs/puppet/git_known_hosts'
  $sync_script      = '/usr/local/sbin/puppet-homelab-sync'
  $eyaml_pubkey_src = ($config_repo_url != undef) ? {
    true    => "${config_repo_dir}/keys/public_key.pkcs7.pem",
    default => "${repo_dir}/keys/public_key.pkcs7.pem",
  }

  $eff_config_verify_sig = $config_verify_signature ? {
    undef   => $verify_signature,
    default => $config_verify_signature,
  }
  $eff_config_webflow = $config_trust_github_webflow ? {
    undef   => $trust_github_webflow,
    default => $config_trust_github_webflow,
  }
  $eff_config_pubkey = $config_gpg_pubkey_file ? {
    undef   => "${config_repo_dir}/keys/allowed-signers.asc",
    default => $config_gpg_pubkey_file,
  }
  $eff_config_fprs = ($config_allowed_gpg_fingerprints != undef and $config_allowed_gpg_fingerprints.length > 0) ? {
    true    => $config_allowed_gpg_fingerprints,
    default => $allowed_gpg_fingerprints,
  }

  homelab::systemd_reload { 'autodeploy': }

  # Keep the hiera-eyaml directory and public key declaratively synced from the repo.
  file { $eyaml_dir:
    ensure => directory,
    owner  => 'root',
    group  => 'root',
    mode   => '0700',
  }

  if $enabled {
    file { "${eyaml_dir}/public_key.pkcs7.pem":
      ensure  => file,
      owner   => 'root',
      group   => 'root',
      mode    => '0644',
      source  => $eyaml_pubkey_src,
      require => File[$eyaml_dir],
    }
  }

  # Pin SSH host keys so StrictHostKeyChecking=yes works for GitHub or self-hosted Git servers.
  file { $known_hosts_file:
    ensure  => file,
    owner   => 'root',
    group   => 'root',
    mode    => '0644',
    content => "${ssh_known_hosts.join("\n")}\n",
  }

  # Optional: manage the private SSH deploy key(s) via hiera-eyaml; otherwise use
  # the key(s) placed during initial bootstrap.
  if $deploy_key_content != undef {
    file { $deploy_key_path:
      ensure    => file,
      owner     => 'root',
      group     => 'root',
      mode      => '0600',
      show_diff => false,
      content   => "${deploy_key_content}\n",
    }
  }

  if $config_deploy_key_content != undef {
    file { $config_deploy_key_path:
      ensure    => file,
      owner     => 'root',
      group     => 'root',
      mode      => '0600',
      show_diff => false,
      content   => "${config_deploy_key_content}\n",
    }
  }

  # Code repository GnuPG keyring (/etc/puppetlabs/puppet/gnupg)
  if $enabled and $verify_signature {
    file { $gnupg_dir:
      ensure => directory,
      owner  => 'root',
      group  => 'root',
      mode   => '0700',
    }

    # Keep a synced copy of the code signer key inside $gnupg_dir so key
    # renewals, new subkeys, and revocations automatically trigger re-import.
    $synced_pubkey = "${gnupg_dir}/allowed-signers.asc"
    file { $synced_pubkey:
      ensure  => file,
      owner   => 'root',
      group   => 'root',
      mode    => '0600',
      source  => $gpg_pubkey_file,
      require => File[$gnupg_dir],
      notify  => Exec['autodeploy_refresh_gpg_keys'],
    }

    exec { 'autodeploy_refresh_gpg_keys':
      command     => "/usr/bin/gpg --homedir ${gnupg_dir} --batch --import ${synced_pubkey}",
      refreshonly => true,
      require     => File[$synced_pubkey],
    }

    $personal_fps = $allowed_gpg_fingerprints.filter |$fpr| {
      $fpr.upcase != '968479A1AFF927E37D1A566BB5690EEEBB952194'
    }

    if $personal_fps.length > 0 {
      $import_check = $personal_fps.map |$fpr| {
        "/usr/bin/gpg --homedir ${gnupg_dir} --with-colons --fingerprint 2>/dev/null | /usr/bin/grep -qi '^fpr:::::::::${fpr}:'"
      }.reduce |$memo, $cmd| { "${memo} && ${cmd}" }

      exec { 'autodeploy_import_gpg_keys':
        command  => "/usr/bin/gpg --homedir ${gnupg_dir} --batch --import ${synced_pubkey}",
        onlyif   => "/usr/bin/test -f ${synced_pubkey}",
        unless   => $import_check,
        provider => 'shell',
        require  => File[$synced_pubkey],
      }
    }

    if $trust_github_webflow {
      exec { 'autodeploy_import_github_webflow_gpg':
        command  => "/usr/bin/curl -fsSL https://github.com/web-flow.gpg | /usr/bin/gpg --homedir ${gnupg_dir} --batch --import",
        unless   => "/usr/bin/gpg --homedir ${gnupg_dir} --with-colons --fingerprint 2>/dev/null | /usr/bin/grep -q '^fpr:::::::::968479A1AFF927E37D1A566BB5690EEEBB952194:'",
        provider => 'shell',
        require  => File[$gnupg_dir],
      }
    }
  }

  # Separate config repository GnuPG keyring (/etc/puppetlabs/puppet/gnupg-config)
  # so the upstream code maintainer's key and the operator's private config key
  # are strictly isolated and cannot cross-sign the other repository.
  if $enabled and ($config_repo_url != undef) and $eff_config_verify_sig {
    file { $config_gnupg_dir:
      ensure => directory,
      owner  => 'root',
      group  => 'root',
      mode   => '0700',
    }

    $synced_config_pubkey = "${config_gnupg_dir}/allowed-signers.asc"
    file { $synced_config_pubkey:
      ensure  => file,
      owner   => 'root',
      group   => 'root',
      mode    => '0600',
      source  => $eff_config_pubkey,
      require => File[$config_gnupg_dir],
      notify  => Exec['autodeploy_refresh_config_gpg_keys'],
    }

    exec { 'autodeploy_refresh_config_gpg_keys':
      command     => "/usr/bin/gpg --homedir ${config_gnupg_dir} --batch --import ${synced_config_pubkey}",
      refreshonly => true,
      require     => File[$synced_config_pubkey],
    }

    $config_personal_fps = $eff_config_fprs.filter |$fpr| {
      $fpr.upcase != '968479A1AFF927E37D1A566BB5690EEEBB952194'
    }

    if $config_personal_fps.length > 0 {
      $config_import_check = $config_personal_fps.map |$fpr| {
        "/usr/bin/gpg --homedir ${config_gnupg_dir} --with-colons --fingerprint 2>/dev/null | /usr/bin/grep -qi '^fpr:::::::::${fpr}:'"
      }.reduce |$memo, $cmd| { "${memo} && ${cmd}" }

      exec { 'autodeploy_import_config_gpg_keys':
        command  => "/usr/bin/gpg --homedir ${config_gnupg_dir} --batch --import ${synced_config_pubkey}",
        onlyif   => "/usr/bin/test -f ${synced_config_pubkey}",
        unless   => $config_import_check,
        provider => 'shell',
        require  => File[$synced_config_pubkey],
      }
    }

    if $eff_config_webflow {
      exec { 'autodeploy_import_config_github_webflow_gpg':
        command  => "/usr/bin/curl -fsSL https://github.com/web-flow.gpg | /usr/bin/gpg --homedir ${config_gnupg_dir} --batch --import",
        unless   => "/usr/bin/gpg --homedir ${config_gnupg_dir} --with-colons --fingerprint 2>/dev/null | /usr/bin/grep -q '^fpr:::::::::968479A1AFF927E37D1A566BB5690EEEBB952194:'",
        provider => 'shell',
        require  => File[$config_gnupg_dir],
      }
    }
  }

  $am_enabled = lookup('homelab::alertmanager::enabled', Boolean, 'first', true)
  $am_port    = lookup('homelab::alertmanager::port', Integer[1, 65535], 'first', 9093)

  file { $sync_script:
    ensure  => file,
    owner   => 'root',
    group   => 'root',
    mode    => '0750',
    content => epp('homelab/autodeploy-sync.sh.epp', {
      'repo_dir'                        => $repo_dir,
      'repo_url'                        => $repo_url ? { undef => '', default => $repo_url },
      'branch'                          => $branch,
      'config_repo_url'                 => $config_repo_url ? { undef => '', default => $config_repo_url },
      'config_repo_dir'                 => $config_repo_dir,
      'config_repo_branch'              => $config_repo_branch,
      'deploy_key_path'                 => $deploy_key_path,
      'config_deploy_key_path'          => $config_deploy_key_path,
      'known_hosts_file'                => $known_hosts_file,
      'verify_signature'                => $verify_signature,
      'config_verify_signature'         => $eff_config_verify_sig,
      'pre_merge_validate'              => $pre_merge_validate,
      'gnupg_dir'                       => $gnupg_dir,
      'config_gnupg_dir'                => $config_gnupg_dir,
      'allowed_gpg_fingerprints'        => $allowed_gpg_fingerprints,
      'config_allowed_gpg_fingerprints' => $eff_config_fprs,
      'am_enabled'                      => $am_enabled,
      'am_port'                         => $am_port,
    }),
    require => File[$known_hosts_file],
  }

  file { '/etc/systemd/system/puppet-homelab-sync.service':
    ensure  => file,
    owner   => 'root',
    group   => 'root',
    mode    => '0644',
    content => epp('homelab/autodeploy.service.epp', {
      'sync_script' => $sync_script,
    }),
    require => File[$sync_script],
    notify  => Homelab::Systemd_reload['autodeploy'],
  }

  file { '/etc/systemd/system/puppet-homelab-sync.timer':
    ensure  => file,
    owner   => 'root',
    group   => 'root',
    mode    => '0644',
    content => epp('homelab/generic.timer.epp', {
      'description'          => 'Periodically check GitHub for puppet-homelab updates',
      'managed_by'           => 'homelab::autodeploy',
      'on_boot_sec'          => '2min',
      'interval'             => $interval,
      'randomized_delay_sec' => '15s',
      'persistent'           => true,
    }),
    require => File['/etc/systemd/system/puppet-homelab-sync.service'],
    notify  => [
      Homelab::Systemd_reload['autodeploy'],
      Service['puppet-homelab-sync.timer'],
    ],
  }

  service { 'puppet-homelab-sync.timer':
    ensure  => $enabled ? { true => running, default => stopped },
    enable  => $enabled,
    require => [
      File['/etc/systemd/system/puppet-homelab-sync.service'],
      File['/etc/systemd/system/puppet-homelab-sync.timer'],
      Homelab::Systemd_reload['autodeploy'],
    ],
  }
}
