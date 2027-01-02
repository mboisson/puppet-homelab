#!/bin/sh
# Forced-command read-only telemetry & backup wrapper for ASUS AsusWRT routers
# (tested on AsusWRT 3.0.0.6.x / Dropbear).
#
# Install on router (e.g., 192.168.1.1) under persistent /jffs, replacing
# ALLOWED_IPS below with your homelab host's LAN IP:
#   ssh admin@192.168.1.1 'cat > /jffs/homelab-probe.sh && chmod 0700 /jffs/homelab-probe.sh' \
#     < scripts/router-homelab-probe.sh
#
# Pair with a dedicated Ed25519 key in the router's authorized_keys:
#   restrict,command="/bin/sh /jffs/homelab-probe.sh" ssh-ed25519 AAAA... homelab-router@homelab
#
# Dropbear does not support OpenSSH's `from=` option, so this script enforces
# the allowed client IP directly via $SSH_CONNECTION and permits ONLY 5 fixed
# read-only/backup tokens via $SSH_ORIGINAL_COMMAND (zero interactive shell,
# zero write operations). For optional VPN toggle control, pair a separate SSH
# key with scripts/router-homelab-vpn-control.sh.

set -eu

# Space-separated allowed source IPv4 addresses (set to your homelab LAN IP).
ALLOWED_IPS="192.168.1.10"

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
  echo "ERROR: Unauthorized source IP: ${client_ip:-unknown}" >&2
  exit 1
fi

case "${SSH_ORIGINAL_COMMAND:-}" in
  stats)
    echo "===NVRAM==="
    for k in productid firmver buildno extendno webs_state_flag webs_state_info \
      wan0_ifname wan0_gw_ifname upnp_enable misc_http_x sshd_enable \
      vpn_server1_state vpn_serverx_eas vpn_client1_state \
      wgs_enable wgs1_enable ipsec_server_enable pptpd_enable cfg_device_list \
      wgs1_c1_name wgs1_c1_addr wgs1_c2_name wgs1_c2_addr wgs1_c3_name wgs1_c3_addr \
      wgs1_c4_name wgs1_c4_addr wgs1_c5_name wgs1_c5_addr; do
      printf '%s=%s\n' "${k}" "$(nvram get "${k}" 2>/dev/null || true)"
    done
    echo "===UPTIME==="
    cat /proc/uptime 2>/dev/null || true
    echo "===LOAD==="
    cat /proc/loadavg 2>/dev/null || true
    echo "===MEM==="
    head -n 5 /proc/meminfo 2>/dev/null || true
    echo "===THERMAL==="
    cat /sys/class/thermal/thermal_zone0/temp 2>/dev/null || true
    echo "===NET==="
    cat /proc/net/dev 2>/dev/null || true
    echo "===WLTEMP==="
    for i in wl0 wl1 wl2; do
      t="$(wl -i "${i}" phy_tempsense 2>/dev/null | head -n 1 || true)"
      printf '%s %s\n' "${i}" "${t}"
    done
    echo "===WLCLIENTS==="
    awk -F: '/wl[0-9]+\.[0-9]+:/{gsub(/ /,"",$1); print $1}' /proc/net/dev 2>/dev/null | while IFS= read -r i; do
      c="$(wl -i "${i}" assoclist 2>/dev/null | wc -l || echo 0)"
      printf '%s %s\n' "${i}" "${c}"
    done
    echo "===WG==="
    wg show all dump 2>/dev/null || true
    echo "===IPSEC==="
    if pidof charon >/dev/null 2>&1; then
      echo "running"
      ipsec statusall 2>/dev/null | grep -E "Security Associations|Remote (XAuth|EAP) identity:" || true
    else
      echo "stopped"
    fi
    echo "===OVPNSTATUS==="
    cat /etc/openvpn/server1/status 2>/dev/null || true
    echo "===LEASES==="
    cat /var/lib/misc/dnsmasq.leases 2>/dev/null || true
    echo "===VSERVER==="
    iptables -t nat -S VSERVER 2>/dev/null || true
    echo "===UPNP==="
    iptables -t nat -S UPNP 2>/dev/null || true
    ;;

  backup-nvram-cfg)
    tmp_cfg="/tmp/.homelab-nvram.$$.cfg"
    trap 'rm -f "${tmp_cfg}"' EXIT
    nvram save "${tmp_cfg}" >/dev/null 2>&1
    cat "${tmp_cfg}"
    rm -f "${tmp_cfg}"
    ;;

  backup-nvram-show)
    nvram show 2>/dev/null | sort
    ;;

  backup-jffs)
    tar -czf - -C / jffs 2>/dev/null
    ;;

  backup-leases)
    cat /var/lib/misc/dnsmasq.leases 2>/dev/null || true
    ;;

  *)
    echo "ERROR: Command not permitted" >&2
    exit 1
    ;;
esac
