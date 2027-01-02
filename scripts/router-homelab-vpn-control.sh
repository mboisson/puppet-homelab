#!/bin/sh
# Optional forced-command VPN toggle wrapper for ASUS AsusWRT routers
# (tested on RT-BE92U / AsusWRT 3.0.0.6.x / Dropbear).
#
# Keep scripts/router-homelab-probe.sh strictly read-only for telemetry and
# backups. Install this script under persistent /jffs ONLY if you want the
# homelab host to toggle specific VPN servers using a SEPARATE Ed25519 key:
#
#   ssh admin@192.168.1.1 'cat > /jffs/homelab-vpn-control.sh && chmod 0700 /jffs/homelab-vpn-control.sh' \
#     < scripts/router-homelab-vpn-control.sh
#
# Pair with a dedicated Ed25519 key in the router's authorized_keys:
#   restrict,command="/bin/sh /jffs/homelab-vpn-control.sh" ssh-ed25519 AAAA... homelab-router-vpn@homelab
#
# Edit ALLOWED_IPS and ALLOWED_VPN_TOGGLES below before installing.
# Toggling only enable flags preserves all VPN keys, certificates, PSKs,
# peer definitions, and OpenVPN custom configuration.

set -eu

# Space-separated allowed source IPv4 addresses (set to your homelab LAN IP).
ALLOWED_IPS="192.168.1.10"

# Space-separated VPN profiles permitted for vpn-on:* / vpn-off:* commands
# (empty = deny all; supported: wgs1, ipsec, ovpn1).
ALLOWED_VPN_TOGGLES=""

client_ip="${SSH_CONNECTION:-}"
client_ip="${client_ip%% *}"
allowed="false"
for ip in ${ALLOWED_IPS}; do
  if [ "${client_ip}" = "${ip}" ]; then
    allowed="true"
    break
  fi
done

if [ "${allowed}" != "true" ]; then
  logger -t homelab-vpn-control "REJECTED unauthorized source IP: ${client_ip:-unknown}"
  echo "ERROR: Unauthorized source IP: ${client_ip:-unknown}" >&2
  exit 1
fi

require_vpn_toggle() {
  target="$1"
  for allowed_vpn in ${ALLOWED_VPN_TOGGLES}; do
    if [ "${allowed_vpn}" = "${target}" ]; then
      return 0
    fi
  done
  logger -t homelab-vpn-control "REJECTED vpn toggle for ${target} (client=${client_ip})"
  echo "ERROR: VPN toggle not permitted for ${target}" >&2
  exit 1
}

case "${SSH_ORIGINAL_COMMAND:-}" in
  vpn-on:wgs1)
    require_vpn_toggle wgs1
    logger -t homelab-vpn-control "enabling WireGuard server 1 (client=${client_ip})"
    nvram set wgs_enable=1 && nvram set wgs1_enable=1 && nvram commit
    service restart_wgs
    ;;

  vpn-off:wgs1)
    require_vpn_toggle wgs1
    logger -t homelab-vpn-control "disabling WireGuard server 1 (client=${client_ip})"
    nvram set wgs1_enable=0 && nvram set wgs_enable=0 && nvram commit
    service restart_wgs
    ;;

  vpn-on:ipsec)
    require_vpn_toggle ipsec
    logger -t homelab-vpn-control "enabling IPSec VPN server (client=${client_ip})"
    nvram set ipsec_server_enable=1 && nvram commit
    service ipsec_start
    ;;

  vpn-off:ipsec)
    require_vpn_toggle ipsec
    logger -t homelab-vpn-control "disabling IPSec VPN server (client=${client_ip})"
    nvram set ipsec_server_enable=0 && nvram commit
    service ipsec_stop
    ;;

  vpn-on:ovpn1)
    require_vpn_toggle ovpn1
    logger -t homelab-vpn-control "enabling OpenVPN server 1 (client=${client_ip})"
    nvram set vpn_serverx_eas="1," && nvram commit
    service start_vpnserver1
    ;;

  vpn-off:ovpn1)
    require_vpn_toggle ovpn1
    logger -t homelab-vpn-control "disabling OpenVPN server 1 (client=${client_ip})"
    nvram set vpn_serverx_eas="" && nvram commit
    service stop_vpnserver1
    ;;

  *)
    logger -t homelab-vpn-control "REJECTED command: ${SSH_ORIGINAL_COMMAND:-<empty>} (client=${client_ip})"
    echo "ERROR: Command not permitted" >&2
    exit 1
    ;;
esac
