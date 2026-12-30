#!/usr/bin/env bash
# Zero-USB UEFI PXE + Proxy-DHCP + HTTP Autoinstall Server for puppet-homelab.
#
# Run temporarily on any Ubuntu/Debian Linux box on the same wired LAN (such as
# an existing Linux host on your LAN). Uses dnsmasq in Proxy-DHCP mode so it does
# NOT conflict with your ASUS router's DHCP server, serves Canonical's
# Secure-Boot-signed shimx64.efi + grubnetx64.efi over TFTP, and serves the
# Ubuntu Server LTS ISO + autoinstall/{user-data,meta-data} over HTTP.
#
# Completely ephemeral: stops cleanly on Ctrl+C with zero persistent changes to
# /etc/dnsmasq.conf or host bootloaders.
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO_DIR="$(cd "${SCRIPT_DIR}/.." && pwd)"

ISO_PATH=""
ISO_URL=""
AUTOINSTALL_DIR="${REPO_DIR}/autoinstall"
IFACE=""
SERVER_IP=""
HTTP_PORT="8088"
WORK_DIR="/var/tmp/homelab-pxe"
INSTALL_DEPS=false
USE_NETBOOT_XYZ=false
CUSTOM_GRUB=false

usage() {
  cat <<'EOF'
Usage:
  sudo ./scripts/pxe-autoinstall-server.sh --iso /path/to/ubuntu-26.04.1-live-server-amd64.iso [options]
  sudo ./scripts/pxe-autoinstall-server.sh --iso-url https://releases.ubuntu.com/.../ubuntu-26.04.1-live-server-amd64.iso [options]
  sudo ./scripts/pxe-autoinstall-server.sh --use-netboot-xyz [options]

Starts an ephemeral UEFI PXE Proxy-DHCP + TFTP + HTTP server on your LAN so a
brand-new mini PC can boot and run Ubuntu Server autoinstall over wired Ethernet
with ZERO USB flash drives.

Options:
  --iso PATH             Path to local Ubuntu Server LTS ISO (recommended; works with Secure Boot)
  --iso-url URL          Download the Ubuntu Server LTS ISO automatically into --work-dir
  --autoinstall-dir DIR  Directory containing user-data (or user-data.example) and meta-data
                         (default: <repo>/autoinstall)
  --interface IFACE      Wired LAN network interface (default: auto-detected from default route)
  --server-ip IP         LAN IPv4 address of this host (default: auto-detected from --interface)
  --http-port PORT       HTTP port for ISO & autoinstall seed (default: 8088)
  --work-dir DIR         Cache/staging directory (default: /var/tmp/homelab-pxe)
  --custom-grub          Build unsigned GRUB EFI with embedded TFTP IP (bypasses GRUB 2.06
                         Proxy-DHCP bug completely; requires Secure Boot OFF)
  --use-netboot-xyz      Serve netboot.xyz.efi (~1 MB, no ISO needed; requires Secure Boot OFF)
  --install-deps         Install dnsmasq (and grub-efi-amd64-bin if --custom-grub) via apt-get
  -h, --help             Show this help

Notes:
  - Proxy-DHCP (dnsmasq `dhcp-range=<ip>,proxy`) coexists safely with your router's
    DHCP server and disables dnsmasq's DNS listener (`port=0`).
  - If UFW is enabled on this host, ensure UDP 67, 69, 4011 and TCP <http-port>
    are allowed from your LAN while this script runs.
  - Press Ctrl+C once the mini PC finishes installing and reboots.
EOF
}

while [[ $# -gt 0 ]]; do
  case "$1" in
    --iso)             ISO_PATH="$2"; shift 2 ;;
    --iso-url)         ISO_URL="$2"; shift 2 ;;
    --autoinstall-dir) AUTOINSTALL_DIR="$2"; shift 2 ;;
    --interface)       IFACE="$2"; shift 2 ;;
    --server-ip)       SERVER_IP="$2"; shift 2 ;;
    --http-port)       HTTP_PORT="$2"; shift 2 ;;
    --work-dir)        WORK_DIR="$2"; shift 2 ;;
    --custom-grub)     CUSTOM_GRUB=true; shift ;;
    --use-netboot-xyz) USE_NETBOOT_XYZ=true; shift ;;
    --install-deps)    INSTALL_DEPS=true; shift ;;
    -h|--help)         usage; exit 0 ;;
    *)
      echo "Unknown option: $1" >&2
      usage >&2
      exit 2
      ;;
  esac
done

if [[ "$(uname -s)" != "Linux" ]]; then
  echo "ERROR: This script must run on a Linux host on your LAN." >&2
  exit 1
fi

if [[ $EUID -ne 0 ]]; then
  echo "ERROR: Must run as root (needed for proxy-DHCP UDP 67/4011, TFTP UDP 69, and ISO loop mount)." >&2
  exit 1
fi

if [[ "${USE_NETBOOT_XYZ}" == "false" && -z "${ISO_PATH}" && -z "${ISO_URL}" ]]; then
  echo "ERROR: Provide --iso <file>, --iso-url <url>, or --use-netboot-xyz." >&2
  usage >&2
  exit 2
fi

if ! command -v dnsmasq >/dev/null 2>&1; then
  if [[ "${INSTALL_DEPS}" == "true" ]]; then
    echo "==> Installing dnsmasq (without enabling the system service)..."
    apt-get update
    DEBIAN_FRONTEND=noninteractive apt-get install -y dnsmasq-base || DEBIAN_FRONTEND=noninteractive apt-get install -y dnsmasq
    systemctl disable --now dnsmasq 2>/dev/null || true
  else
    echo "ERROR: 'dnsmasq' is not installed. Run 'sudo apt-get install -y dnsmasq-base' (or re-run with --install-deps)." >&2
    exit 1
  fi
fi

for bin in python3 curl ip; do
  if ! command -v "${bin}" >/dev/null 2>&1; then
    echo "ERROR: Required command '${bin}' not found." >&2
    exit 1
  fi
done

if [[ -z "${IFACE}" ]]; then
  IFACE="$(ip route show default | awk '/default/ {print $5; exit}')"
fi
if [[ -z "${IFACE}" ]]; then
  echo "ERROR: Could not auto-detect LAN interface; pass --interface <iface>." >&2
  exit 1
fi

if [[ -z "${SERVER_IP}" ]]; then
  SERVER_IP="$(ip -4 -o addr show dev "${IFACE}" scope global | awk '{split($4,a,"/"); print a[1]; exit}')"
fi
if [[ -z "${SERVER_IP}" ]]; then
  echo "ERROR: Could not detect IPv4 address on ${IFACE}; pass --server-ip <ip>." >&2
  exit 1
fi

TFTP_DIR="${WORK_DIR}/tftp"
HTTP_DIR="${WORK_DIR}/http"
MNT_DIR="${WORK_DIR}/iso-mnt"
DEB_DIR="${WORK_DIR}/debs"
DNSMASQ_CONF="${WORK_DIR}/dnsmasq-pxe.conf"

mkdir -p "${TFTP_DIR}/grub" "${TFTP_DIR}/boot/grub" "${HTTP_DIR}/autoinstall" "${MNT_DIR}" "${DEB_DIR}"
chmod 0755 "${WORK_DIR}" "${DEB_DIR}"

HTTP_PID=""
ISO_MOUNTED=false

# shellcheck disable=SC2317
cleanup() {
  echo ""
  echo "==> Shutting down ephemeral PXE / HTTP servers..."
  if [[ -n "${HTTP_PID}" ]]; then
    kill "${HTTP_PID}" >/dev/null 2>&1 || true
    wait "${HTTP_PID}" >/dev/null 2>&1 || true
  fi
  if [[ "${ISO_MOUNTED}" == "true" ]]; then
    umount "${MNT_DIR}" >/dev/null 2>&1 || true
  fi
}
trap cleanup EXIT INT TERM

# Stage autoinstall seed files if present.
USER_DATA_SRC=""
if [[ -f "${AUTOINSTALL_DIR}/user-data" ]]; then
  USER_DATA_SRC="${AUTOINSTALL_DIR}/user-data"
elif [[ -f "${AUTOINSTALL_DIR}/user-data.example" ]]; then
  USER_DATA_SRC="${AUTOINSTALL_DIR}/user-data.example"
fi

if [[ -n "${USER_DATA_SRC}" ]]; then
  cp "${USER_DATA_SRC}" "${HTTP_DIR}/autoinstall/user-data"
  if [[ -f "${AUTOINSTALL_DIR}/meta-data" ]]; then
    cp "${AUTOINSTALL_DIR}/meta-data" "${HTTP_DIR}/autoinstall/meta-data"
  else
    printf 'instance-id: homelab-autoinstall\nlocal-hostname: homelab\n' > "${HTTP_DIR}/autoinstall/meta-data"
  fi
  echo "==> Staged autoinstall seed from ${USER_DATA_SRC}"
elif [[ "${USE_NETBOOT_XYZ}" == "false" ]]; then
  echo "ERROR: Neither ${AUTOINSTALL_DIR}/user-data nor user-data.example found." >&2
  exit 1
fi

if [[ "${USE_NETBOOT_XYZ}" == "true" ]]; then
  echo "==> Downloading netboot.xyz.efi (~1 MB) for UEFI PXE..."
  curl -fsSL --retry 3 "https://boot.netboot.xyz/ipxe/netboot.xyz.efi" -o "${TFTP_DIR}/bootx64.efi"
  curl -fsSL --retry 3 "https://boot.netboot.xyz/ipxe/netboot.xyz-sha256-checksums.txt" -o "${WORK_DIR}/netboot-sums.txt"
  EXPECTED_SHA="$(awk '$2 == "*netboot.xyz.efi" || $2 == "netboot.xyz.efi" {print $1; exit}' "${WORK_DIR}/netboot-sums.txt")"
  ACTUAL_SHA="$(sha256sum "${TFTP_DIR}/bootx64.efi" | awk '{print $1}')"
  if [[ -n "${EXPECTED_SHA}" && "${ACTUAL_SHA}" != "${EXPECTED_SHA}" ]]; then
    echo "ERROR: netboot.xyz.efi SHA-256 mismatch!" >&2
    exit 1
  fi
  echo "    Verified netboot.xyz.efi (${ACTUAL_SHA})"
else
  if [[ -n "${ISO_URL}" ]]; then
    ISO_NAME="$(basename "${ISO_URL}")"
    ISO_PATH="${WORK_DIR}/${ISO_NAME}"
    if [[ ! -f "${ISO_PATH}" ]]; then
      echo "==> Downloading Ubuntu ISO: ${ISO_URL}..."
      curl -fL --retry 3 "${ISO_URL}" -o "${ISO_PATH}.part"
      mv "${ISO_PATH}.part" "${ISO_PATH}"
    else
      echo "==> Reusing cached ISO: ${ISO_PATH}"
    fi
  fi

  if [[ ! -f "${ISO_PATH}" ]]; then
    echo "ERROR: ISO file not found: ${ISO_PATH}" >&2
    exit 1
  fi
  ISO_PATH="$(readlink -f "${ISO_PATH}")"
  ISO_NAME="$(basename "${ISO_PATH}")"

  if [[ "${CUSTOM_GRUB}" == "true" ]]; then
    echo "==> Building custom unsigned GRUB EFI with embedded TFTP server (${SERVER_IP})..."
    if ! command -v grub-mkimage >/dev/null 2>&1 || [[ ! -d /usr/lib/grub/x86_64-efi ]]; then
      if [[ "${INSTALL_DEPS}" == "true" ]]; then
        apt-get update
        DEBIAN_FRONTEND=noninteractive apt-get install -y grub-common grub-efi-amd64-bin
      else
        echo "ERROR: grub-mkimage / grub-efi-amd64-bin required for --custom-grub (pass --install-deps)." >&2
        exit 1
      fi
    fi
    EMBED_CFG="${WORK_DIR}/embed-grub.cfg"
    cat > "${EMBED_CFG}" <<EOF
set root=(tftp,${SERVER_IP})
set prefix=(tftp,${SERVER_IP})/grub
configfile /grub/grub.cfg
EOF
    grub-mkimage -O x86_64-efi -p /grub -c "${EMBED_CFG}" -o "${TFTP_DIR}/bootx64.efi" \
      normal linux initrd net efinet tftp http configfile echo test sleep gzio all_video gfxterm
    chmod 0644 "${TFTP_DIR}/bootx64.efi"
  else
    echo "==> Preparing Canonical Secure-Boot-signed UEFI PXE binaries (shimx64 + grubnetx64)..."
    if [[ ! -f "${TFTP_DIR}/bootx64.efi" || ! -f "${TFTP_DIR}/grubx64.efi" ]]; then
      (
        cd "${DEB_DIR}"
        rm -rf ./*.deb shim grub
        apt-get -o APT::Sandbox::User=root download shim-signed grub-efi-amd64-signed
        shim_debs=(shim-signed_*.deb)
        grub_debs=(grub-efi-amd64-signed_*.deb)
        SHIM_DEB="${shim_debs[0]}"
        GRUB_DEB="${grub_debs[0]}"
        if [[ ! -f "${SHIM_DEB}" || ! -f "${GRUB_DEB}" ]]; then
          echo "ERROR: Failed to download shim-signed / grub-efi-amd64-signed .deb packages." >&2
          exit 1
        fi

        # Extract cleanly with dpkg-deb -x (avoids SIGPIPE under `set -o pipefail`).
        mkdir -p shim grub
        dpkg-deb -x "${SHIM_DEB}" shim
        dpkg-deb -x "${GRUB_DEB}" grub

        # Prefer shimx64.efi.dualsigned (Ubuntu 22.04+/24.04+), falling back to shimx64.efi.signed.
        mapfile -t shim_files < <(find shim -type f \( -name 'shimx64.efi.dualsigned' -o -name 'shimx64.efi.signed' \) | sort)
        mapfile -t grub_files < <(find grub -type f -name 'grubnetx64.efi.signed' | sort)
        if [[ ${#shim_files[@]} -eq 0 || ${#grub_files[@]} -eq 0 ]]; then
          echo "ERROR: Could not locate signed shim/grubnet EFI binaries inside downloaded .deb packages." >&2
          exit 1
        fi
        cp "${shim_files[0]}" "${TFTP_DIR}/bootx64.efi"
        cp "${grub_files[0]}" "${TFTP_DIR}/grubx64.efi"
      )
      chmod 0644 "${TFTP_DIR}/bootx64.efi" "${TFTP_DIR}/grubx64.efi"
    else
      echo "    Reusing cached bootx64.efi & grubx64.efi in ${TFTP_DIR}"
    fi
  fi

  echo "==> Extracting kernel & initrd from ${ISO_NAME}..."
  mount -o loop,ro "${ISO_PATH}" "${MNT_DIR}"
  ISO_MOUNTED=true
  if [[ ! -f "${MNT_DIR}/casper/vmlinuz" || ! -f "${MNT_DIR}/casper/initrd" ]]; then
    echo "ERROR: ${ISO_NAME} does not contain casper/vmlinuz and casper/initrd (is it an Ubuntu Live Server ISO?)." >&2
    exit 1
  fi
  cp "${MNT_DIR}/casper/vmlinuz" "${TFTP_DIR}/boot/vmlinuz"
  cp "${MNT_DIR}/casper/initrd" "${TFTP_DIR}/boot/initrd"
  umount "${MNT_DIR}"
  ISO_MOUNTED=false

  ln -sfn "${ISO_PATH}" "${HTTP_DIR}/${ISO_NAME}"

  cat > "${TFTP_DIR}/grub/grub.cfg" <<EOF
set default="0"
set timeout=10

menuentry "Ubuntu Server Autoinstall (puppet-homelab) - ${ISO_NAME}" {
    echo "Downloading Ubuntu kernel over TFTP from ${SERVER_IP}..."
    linux /boot/vmlinuz ip=dhcp cloud-config-url=/dev/null url=http://${SERVER_IP}:${HTTP_PORT}/${ISO_NAME} autoinstall 'ds=nocloud-net;s=http://${SERVER_IP}:${HTTP_PORT}/autoinstall/' ---
    echo "Downloading Ubuntu initrd over TFTP (~30s)..."
    initrd /boot/initrd
    echo "Booting Ubuntu Server Autoinstall..."
}

menuentry "Ubuntu Server Interactive Installer (Manual) - ${ISO_NAME}" {
    echo "Downloading Ubuntu kernel over TFTP from ${SERVER_IP}..."
    linux /boot/vmlinuz ip=dhcp cloud-config-url=/dev/null url=http://${SERVER_IP}:${HTTP_PORT}/${ISO_NAME} ---
    echo "Downloading Ubuntu initrd over TFTP (~30s)..."
    initrd /boot/initrd
    echo "Booting Ubuntu Server Interactive Installer..."
}
EOF
  cp "${TFTP_DIR}/grub/grub.cfg" "${TFTP_DIR}/boot/grub/grub.cfg"
fi

cat > "${DNSMASQ_CONF}" <<EOF
# Ephemeral proxy-DHCP + TFTP config generated by scripts/pxe-autoinstall-server.sh
port=0
interface=${IFACE}
bind-interfaces
log-dhcp
dhcp-range=${SERVER_IP},proxy
enable-tftp
tftp-root=${TFTP_DIR}
pxe-service=X86-64_EFI,"Ubuntu Server UEFI PXE",bootx64.efi,${SERVER_IP}
pxe-service=BC_EFI,"Ubuntu Server UEFI PXE (BC)",bootx64.efi,${SERVER_IP}
EOF

if command -v ufw >/dev/null 2>&1 && ufw status 2>/dev/null | grep -q "Status: active"; then
  echo ""
  echo "NOTE: UFW firewall is active on this host. If PXE or HTTP times out, temporarily allow:"
  echo "  sudo ufw allow in on ${IFACE} to any port 67 proto udp"
  echo "  sudo ufw allow in on ${IFACE} to any port 69 proto udp"
  echo "  sudo ufw allow in on ${IFACE} to any port 4011 proto udp"
  echo "  sudo ufw allow in on ${IFACE} to any port ${HTTP_PORT} proto tcp"
  echo ""
fi

echo "==> Starting HTTP server on http://${SERVER_IP}:${HTTP_PORT}/ (serving ${HTTP_DIR})..."
python3 -m http.server "${HTTP_PORT}" --bind "${SERVER_IP}" --directory "${HTTP_DIR}" &
HTTP_PID=$!

echo ""
echo "============================================================================"
echo "  UEFI PXE + Proxy-DHCP server is LIVE on ${IFACE} (${SERVER_IP})"
echo "  Autoinstall seed: http://${SERVER_IP}:${HTTP_PORT}/autoinstall/"
if [[ "${USE_NETBOOT_XYZ}" == "true" ]]; then
  echo "  Mode: netboot.xyz.efi (disable Secure Boot on the mini PC first)"
elif [[ "${CUSTOM_GRUB}" == "true" ]]; then
  echo "  Mode: Custom GRUB EFI with embedded TFTP IP (disable Secure Boot first)"
  echo "  ISO:  http://${SERVER_IP}:${HTTP_PORT}/${ISO_NAME}"
else
  echo "  Mode: Ubuntu Signed UEFI PXE + Autoinstall (works with Secure Boot ON)"
  echo "  ISO:  http://${SERVER_IP}:${HTTP_PORT}/${ISO_NAME}"
  echo ""
  echo "  NOTE: If signed GRUB drops to a 'grub>' prompt under Proxy-DHCP, type:"
  echo "    set root=(tftp,${SERVER_IP})"
  echo "    configfile /grub/grub.cfg"
  echo "  (Or re-run with --custom-grub and Secure Boot OFF for zero manual input.)"
fi
echo ""
echo "  On the new mini PC:"
echo "    1. Plug in wired Ethernet (no USB stick needed)"
echo "    2. Power on -> tap F7/F11/F12 (enable Network Stack / PXE in BIOS if hidden)"
echo "    3. Pick 'UEFI: PXE IPv4' -> walk away ~5 minutes while it autoinstalls"
echo "    4. Press Ctrl+C here once the mini PC reboots into Ubuntu"
echo "============================================================================"
echo ""

dnsmasq --no-daemon --log-facility=- --conf-file="${DNSMASQ_CONF}"
