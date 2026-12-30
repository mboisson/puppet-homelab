# Bluetooth Stack, USB Power Management & Firmware

Installs `bluez` and `linux-firmware`, disables `btusb` kernel and USB core autosuspend (prefixed `99-` so it runs after systemd's `60-autosuspend.rules`), installs SHA-256 verified firmware patches not shipped by `linux-firmware` (pre-configured for the widely recommended Broadcom BCM20702A1 `0a5c:21e8` BLE dongle), and optionally deauthorizes flaky onboard Bluetooth adapters so Home Assistant uses only your preferred USB dongle.

## Quick Reference

- **Puppet class(es):** [`homelab::bluetooth`](../../site-modules/homelab/manifests/bluetooth.pp)
- **Default Hiera file(s):** [`data/services/bluetooth.yaml`](../../data/services/bluetooth.yaml)
- **Enabled by default:** Controlled by `homelab::enable_bluetooth` (`false`)
- **External project page(s):** [BlueZ (Official Linux Bluetooth Stack)](https://www.bluez.org/) · [Home Assistant Bluetooth Integration](https://www.home-assistant.io/integrations/bluetooth/)

## Main Configuration Options

- **`homelab::enable_bluetooth`:** Top-level toggle in `data/homelab.yaml`.
- **`homelab::bluetooth::usb_no_autosuspend_devices` / `firmware_files`:** Pre-configured for Broadcom BCM20702A1 (`0a5c:21e8`); harmlessly skipped if not attached.
- **`homelab::bluetooth::disabled_adapters`:** USB `vendor`/`product` IDs to deauthorize via udev (e.g., onboard Intel AX201 `8087:0026`).

### Example Site Override

```yaml
# In data/homelab.yaml:
homelab::enable_bluetooth: true
# In data/services/bluetooth.yaml (optional — disable onboard BT):
homelab::bluetooth::disabled_adapters:
  - vendor: '8087'
    product: '0026'
    label: 'Intel AX201 Bluetooth 5.2'
```

## All Configuration Options

| Hiera Key | Puppet Type | Default | Description |
| :--- | :--- | :--- | :--- |
| `homelab::bluetooth::disable_autosuspend` | `Boolean` | `true` | Disable `btusb` kernel autosuspend and enforce `power/control=on` via udev. |
| `homelab::bluetooth::usb_no_autosuspend_devices` | `Array[Struct]` | `[]` | List of `{vendor, product, label}` USB Bluetooth dongles forced permanently on. |
| `homelab::bluetooth::disabled_adapters` | `Array[Struct]` | `[]` | List of `{vendor, product, label}` USB Bluetooth adapters deauthorized (`ATTR{authorized}="0"`). |
| `homelab::bluetooth::firmware_files` | `Hash[ Pattern[/\A[A-Za-z0-9._-]+\/[A-Za-z0-9._-]+\z/], Struct[{ 'url' => Pattern[/\Ahttps:\/\/[^\s'"]+\z/], 'sha256' => Pattern[/\A[0-9a-f]{64}\z/], Optional['github_repo'] => Pattern[/\A[A-Za-z0-9._-]+\/[A-Za-z0-9._-]+\z/], Optional['github_branch'] => String[1], Optional['github_path'] => String[1], Optional['commit'] => Pattern[/\A[0-9a-f]{40}\z/], }] ]` | `{},` | Map of `<rel_path> => {url, sha256, github_repo, github_branch, github_path, commit}` firmware blobs installed under `/lib/firmware/`. |

## Related Documentation

[`homeassistant.md`](homeassistant.md) · [`update_alerts.md`](update_alerts.md)
