# Bluetooth stack, USB dongle power-management hardening, and optional SHA-256
# verified firmware patch installation for Home Assistant BLE.
class homelab::bluetooth (
  Boolean $disable_autosuspend = true,
  Array[Struct[{
    'vendor'          => Pattern[/\A[0-9a-fA-F]{4}\z/],
    'product'         => Pattern[/\A[0-9a-fA-F]{4}\z/],
    Optional['label'] => String[1],
  }]] $usb_no_autosuspend_devices = [],
  Array[Struct[{
    'vendor'          => Pattern[/\A[0-9a-fA-F]{4}\z/],
    'product'         => Pattern[/\A[0-9a-fA-F]{4}\z/],
    Optional['label'] => String[1],
  }]] $disabled_adapters = [],
  Hash[
    Pattern[/\A[A-Za-z0-9._-]+\/[A-Za-z0-9._-]+\z/],
    Struct[{
      'url'                     => Pattern[/\Ahttps:\/\/[^\s'"]+\z/],
      'sha256'                  => Pattern[/\A[0-9a-f]{64}\z/],
      Optional['github_repo']   => Pattern[/\A[A-Za-z0-9._-]+\/[A-Za-z0-9._-]+\z/],
      Optional['github_branch'] => String[1],
      Optional['github_path']   => String[1],
      Optional['commit']        => Pattern[/\A[0-9a-f]{40}\z/],
    }]
  ] $firmware_files = {},
) {
  if $homelab::enable_bluetooth {
    package { ['bluez', 'linux-firmware']:
      ensure => installed,
    }

    service { 'bluetooth':
      ensure  => running,
      enable  => true,
      require => Package['bluez'],
    }

    exec { 'homelab_bluetooth_udev_reload':
      command     => '/usr/bin/udevadm control --reload-rules && /usr/bin/udevadm trigger --subsystem-match=usb --action=change',
      refreshonly => true,
    }

    exec { 'homelab_bluetooth_update_initramfs':
      command     => '/usr/sbin/update-initramfs -u',
      refreshonly => true,
    }

    # Disable btusb kernel autosuspend to prevent L2CAP frame corruption and
    # HCI command timeouts on continuous BLE connections.
    file { '/etc/modprobe.d/btusb.conf':
      ensure  => $disable_autosuspend ? { true => file, default => absent },
      owner   => 'root',
      group   => 'root',
      mode    => '0644',
      content => $disable_autosuspend ? {
        true    => "# Managed by Puppet (homelab::bluetooth)\noptions btusb enable_autosuspend=n\n",
        default => undef,
      },
      notify  => Exec['homelab_bluetooth_update_initramfs'],
    }

    # Remove legacy 50- rule name (sorted before systemd's 60-autosuspend.rules,
    # which overwrote power/control back to "auto" on Intel AX201 at boot).
    file { '/etc/udev/rules.d/50-bluetooth-usb-power.rules':
      ensure => absent,
      notify => [
        Exec['homelab_bluetooth_udev_reload'],
        Exec['homelab_bluetooth_update_initramfs'],
      ],
    }

    # Keep generic USB Bluetooth HCI adapters and explicit vendor-specific dongles
    # permanently powered on (power/control="on") at the USB core layer.
    # Prefixed 99- so it runs after /usr/lib/udev/rules.d/60-autosuspend.rules.
    file { '/etc/udev/rules.d/99-bluetooth-usb-power.rules':
      ensure  => $disable_autosuspend ? { true => file, default => absent },
      owner   => 'root',
      group   => 'root',
      mode    => '0644',
      content => $disable_autosuspend ? {
        true    => epp('homelab/bluetooth-usb-power.rules.epp', {
          'devices' => $usb_no_autosuspend_devices,
        }),
        default => undef,
      },
      notify  => [
        Exec['homelab_bluetooth_udev_reload'],
        Exec['homelab_bluetooth_update_initramfs'],
      ],
    }

    # Deauthorize unwanted Bluetooth adapters (e.g., onboard Intel AX201) at
    # their internal USB HCI interface so BlueZ/Home Assistant only use the
    # preferred adapter.
    file { '/etc/udev/rules.d/99-bluetooth-disable.rules':
      ensure  => empty($disabled_adapters) ? { true => absent, default => file },
      owner   => 'root',
      group   => 'root',
      mode    => '0644',
      content => empty($disabled_adapters) ? {
        true    => undef,
        default => epp('homelab/bluetooth-disable.rules.epp', {
          'adapters' => $disabled_adapters,
        }),
      },
      notify  => [
        Exec['homelab_bluetooth_udev_reload'],
        Exec['homelab_bluetooth_update_initramfs'],
      ],
    }

    # Install pinned, SHA-256 verified firmware patches not shipped by linux-firmware.
    $firmware_files.each |$rel_path, $spec| {
      $dest   = "/lib/firmware/${rel_path}"
      $url    = $spec['url']
      $sha256 = $spec['sha256']

      exec { "homelab_bt_firmware_${rel_path}":
        command  => "set -eu; tmp=\$(mktemp /tmp/homelab-bt-fw.XXXXXX); trap 'rm -f \"\$tmp\"' EXIT; /usr/bin/curl -fsSL --retry 3 --max-time 30 -o \"\$tmp\" '${url}'; printf '%s  %s\\n' '${sha256}' \"\$tmp\" | /usr/bin/sha256sum -c --status; /usr/bin/install -D -m 0644 -o root -g root \"\$tmp\" '${dest}'",
        unless   => "/usr/bin/test -f '${dest}' && printf '%s  %s\\n' '${sha256}' '${dest}' | /usr/bin/sha256sum -c --status",
        provider => 'shell',
        require  => [
          Package['curl'],
          Package['linux-firmware'],
        ],
        notify   => Exec['homelab_bluetooth_update_initramfs'],
      }
    }
  } else {
    file { [
      '/etc/modprobe.d/btusb.conf',
      '/etc/udev/rules.d/50-bluetooth-usb-power.rules',
      '/etc/udev/rules.d/99-bluetooth-usb-power.rules',
      '/etc/udev/rules.d/99-bluetooth-disable.rules',
    ]:
      ensure => absent,
    }
  }
}
