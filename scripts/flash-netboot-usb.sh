#!/usr/bin/env bash
# Flash netboot.xyz (~2 MB) onto ANY small USB flash drive (even 128 MB - 2 GB)
# on Linux (e.g., an existing Linux host with USB-A ports) or macOS.
#
# Useful when you don't have a 4 GB+ USB key for the full Ubuntu Server ISO or
# your laptop only has USB-C ports. After booting the mini PC from this stick,
# choose Linux Network Installs -> Ubuntu -> 26.04/24.04 LTS Server and pass
# your autoinstall URL from your Mac.
set -euo pipefail

IMG_URL="https://boot.netboot.xyz/ipxe/netboot.xyz.img"
SUMS_URL="https://boot.netboot.xyz/ipxe/netboot.xyz-sha256-checksums.txt"

DEVICE=""
LIST_ONLY=false
ASSUME_YES=false
ALLOW_NON_USB=false
SKIP_VERIFY=false

usage() {
  cat <<'EOF'
Usage:
  ./scripts/flash-netboot-usb.sh --list
  sudo ./scripts/flash-netboot-usb.sh --device /dev/sdX [options]

Downloads netboot.xyz.img (~2 MB), verifies its SHA-256 against the upstream
netboot.xyz checksum list, and flashes it safely onto a removable USB drive
(supports both Linux and macOS).

Options:
  --list             List removable/external disks and exit
  --device PATH      Target whole disk device (e.g., /dev/sdb on Linux, /dev/disk4 on macOS)
  --allow-non-usb    Allow removable non-USB media (e.g., internal SD/MMC card reader)
  --skip-verify      Skip SHA-256 checksum verification
  --yes              Skip interactive "YES" confirmation prompt
  -h, --help         Show this help

Examples:
  # On a Linux box with USB-A ports:
  ./scripts/flash-netboot-usb.sh --list
  sudo ./scripts/flash-netboot-usb.sh --device /dev/sdb

  # On macOS (with USB-C flash drive or adapter):
  ./scripts/flash-netboot-usb.sh --list
  sudo ./scripts/flash-netboot-usb.sh --device /dev/disk4
EOF
}

while [[ $# -gt 0 ]]; do
  case "$1" in
    --list)          LIST_ONLY=true; shift ;;
    --device)        DEVICE="$2"; shift 2 ;;
    --allow-non-usb) ALLOW_NON_USB=true; shift ;;
    --skip-verify)   SKIP_VERIFY=true; shift ;;
    --yes)           ASSUME_YES=true; shift ;;
    -h|--help)       usage; exit 0 ;;
    *)
      echo "Unknown option: $1" >&2
      usage >&2
      exit 2
      ;;
  esac
done

OS_NAME="$(uname -s)"

list_disks() {
  if [[ "${OS_NAME}" == "Linux" ]]; then
    echo "Removable / USB disks on Linux:"
    lsblk -d -o NAME,SIZE,TRAN,RM,MODEL,VENDOR
    echo ""
    echo "Mounted partitions (double-check before flashing):"
    lsblk -o NAME,SIZE,FSTYPE,MOUNTPOINT
  elif [[ "${OS_NAME}" == "Darwin" ]]; then
    diskutil list external
  else
    echo "Unsupported OS: ${OS_NAME}" >&2
    exit 1
  fi
}

if [[ "${LIST_ONLY}" == "true" ]]; then
  list_disks
  exit 0
fi

if [[ -z "${DEVICE}" ]]; then
  echo "ERROR: Missing --device (run with --list first to find your USB disk)." >&2
  usage >&2
  exit 2
fi

if [[ $EUID -ne 0 ]]; then
  echo "ERROR: Flashing ${DEVICE} requires root (run with sudo)." >&2
  exit 1
fi

for bin in curl dd; do
  if ! command -v "${bin}" >/dev/null 2>&1; then
    echo "ERROR: Required tool '${bin}' not found." >&2
    exit 1
  fi
done

if [[ "${OS_NAME}" == "Linux" ]]; then
  if [[ ! -b "${DEVICE}" ]]; then
    echo "ERROR: ${DEVICE} is not a block device." >&2
    exit 1
  fi
  DEV_TYPE="$(lsblk -dn -o TYPE "${DEVICE}" | tr -d '[:space:]')"
  if [[ "${DEV_TYPE}" != "disk" ]]; then
    echo "ERROR: ${DEVICE} is type '${DEV_TYPE}', expected whole 'disk' (e.g. /dev/sdb, not /dev/sdb1)." >&2
    exit 1
  fi
  DEV_RM="$(lsblk -dn -o RM "${DEVICE}" | tr -d '[:space:]')"
  DEV_TRAN="$(lsblk -dn -o TRAN "${DEVICE}" | tr -d '[:space:]')"
  if [[ "${DEV_RM}" != "1" ]]; then
    echo "ERROR: Refusing to flash ${DEVICE}: disk is not marked removable (RM=${DEV_RM})." >&2
    exit 1
  fi
  if [[ "${DEV_TRAN}" != "usb" && "${ALLOW_NON_USB}" != "true" ]]; then
    echo "ERROR: Refusing to flash ${DEVICE}: transport is '${DEV_TRAN}', not 'usb' (pass --allow-non-usb to override)." >&2
    exit 1
  fi
  # Guard against ever touching the OS root/boot/home/var/opt disk.
  while IFS= read -r mp; do
    case "${mp}" in
      /|/boot|/boot/efi|/home|/var|/opt)
        echo "ERROR: Refusing to flash ${DEVICE}: critical filesystem '${mp}' is mounted on it!" >&2
        exit 1
        ;;
    esac
  done < <(lsblk -nr -o MOUNTPOINT "${DEVICE}")

  DEV_SUMMARY="$(lsblk -dn -o NAME,SIZE,TRAN,VENDOR,MODEL "${DEVICE}")"
elif [[ "${OS_NAME}" == "Darwin" ]]; then
  if [[ ! "${DEVICE}" =~ ^/dev/disk[0-9]+$ ]]; then
    echo "ERROR: Expected whole macOS disk path like /dev/disk4 (got '${DEVICE}')." >&2
    exit 1
  fi
  DISK_INFO="$(diskutil info "${DEVICE}")"
  if echo "${DISK_INFO}" | grep -q "Device Location:.*Internal"; then
    echo "ERROR: Refusing to flash internal macOS disk ${DEVICE}!" >&2
    exit 1
  fi
  if ! echo "${DISK_INFO}" | grep -q "Device Location:.*External"; then
    echo "ERROR: Refusing to flash ${DEVICE}: could not verify it is an external disk." >&2
    exit 1
  fi
  DEV_SUMMARY="$(echo "${DISK_INFO}" | grep -E 'Device / Media Name:|Disk Size:|Protocol:' | sed 's/^ *//' | tr '\n' ' ')"
else
  echo "ERROR: Unsupported OS: ${OS_NAME}" >&2
  exit 1
fi

TMP_DIR="$(mktemp -d /tmp/homelab-netboot-usb.XXXXXX)"
# shellcheck disable=SC2317
cleanup() {
  rm -rf "${TMP_DIR}"
}
trap cleanup EXIT

IMG_FILE="${TMP_DIR}/netboot.xyz.img"
SUMS_FILE="${TMP_DIR}/sha256sums.txt"

echo "==> 1. Downloading netboot.xyz.img (~2 MB)..."
curl -fsSL --retry 3 "${IMG_URL}" -o "${IMG_FILE}"

IMG_SIZE="$(wc -c < "${IMG_FILE}" | tr -d '[:space:]')"
if [[ "${IMG_SIZE}" -lt 100000 ]]; then
  echo "ERROR: Downloaded image is unexpectedly small (${IMG_SIZE} bytes)." >&2
  exit 1
fi

if [[ "${SKIP_VERIFY}" == "false" ]]; then
  echo "==> 2. Verifying SHA-256 checksum against boot.netboot.xyz..."
  curl -fsSL --retry 3 "${SUMS_URL}" -o "${SUMS_FILE}"
  EXPECTED_SHA="$(awk '$2 == "*netboot.xyz.img" || $2 == "netboot.xyz.img" {print $1; exit}' "${SUMS_FILE}")"
  if [[ -z "${EXPECTED_SHA}" ]]; then
    echo "ERROR: Could not find netboot.xyz.img entry in ${SUMS_URL}." >&2
    exit 1
  fi
  if command -v sha256sum >/dev/null 2>&1; then
    ACTUAL_SHA="$(sha256sum "${IMG_FILE}" | awk '{print $1}')"
  else
    ACTUAL_SHA="$(shasum -a 256 "${IMG_FILE}" | awk '{print $1}')"
  fi
  if [[ "${ACTUAL_SHA}" != "${EXPECTED_SHA}" ]]; then
    echo "ERROR: SHA-256 mismatch! Expected ${EXPECTED_SHA}, got ${ACTUAL_SHA}." >&2
    exit 1
  fi
  echo "    SHA-256 verified: ${ACTUAL_SHA}"
fi

echo ""
echo "WARNING: ALL DATA ON ${DEVICE} WILL BE PERMANENTLY ERASED!"
echo "  Target: ${DEV_SUMMARY}"
echo "  Image:  netboot.xyz.img (${IMG_SIZE} bytes)"
echo ""
if [[ "${ASSUME_YES}" != "true" ]]; then
  read -r -p "Type YES to flash ${DEVICE}: " confirm
  if [[ "${confirm}" != "YES" ]]; then
    echo "Aborted."
    exit 1
  fi
fi

echo "==> 3. Unmounting partitions and flashing ${DEVICE}..."
if [[ "${OS_NAME}" == "Linux" ]]; then
  while IFS= read -r part; do
    if [[ -n "${part}" ]]; then
      umount "${part}" 2>/dev/null || true
    fi
  done < <(lsblk -nr -o NAME,MOUNTPOINT "${DEVICE}" | awk '$2 != "" {print "/dev/"$1}')
  dd if="${IMG_FILE}" of="${DEVICE}" bs=4M status=progress conv=fdatasync
  sync
  echo "==> Done! You can safely unplug ${DEVICE}."
else
  diskutil unmountDisk "${DEVICE}"
  RAW_DEV="/dev/r${DEVICE#/dev/}"
  dd if="${IMG_FILE}" of="${RAW_DEV}" bs=4m status=progress
  sync
  diskutil eject "${DEVICE}"
  echo "==> Done! ${DEVICE} has been ejected."
fi

cat <<'EOF'

Next steps on the new mini PC:
  1. Plug in wired Ethernet + this USB stick, boot into UEFI/BIOS:
     - Temporarily disable Secure Boot (netboot.xyz iPXE is unsigned; re-enable after install if desired)
     - Set "Restore on AC Power Loss -> Power On"
     - Boot the UEFI entry for this USB stick
  2. In the netboot.xyz menu, choose:
       Linux Network Installs (64-bit) -> Ubuntu -> Ubuntu 26.04 LTS (or 24.04 LTS) Server
     - Recommended: press Enter for the standard ~5-minute interactive installer
       (docs/INSTALL.md Phase 3 -> Path B). Once Ubuntu reboots, run
       `./scripts/provision-host.sh <mini-pc-ip>` from your Mac to automate
       sudo, eyaml keys, GitHub deploy key, OpenVox bootstrap, Puppet apply, and smoke tests.
     - (For zero-prompt hands-free autoinstall without a 4 GB USB stick, use
       scripts/pxe-autoinstall-server.sh instead — Option 1C in docs/INSTALL.md.)
EOF
