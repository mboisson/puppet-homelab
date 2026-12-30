# Opens a UFW port for one or more extra source CIDRs (such as a remote
# OpenVPN-bridged LAN) when homelab::hardening firewall management is enabled.
# Declared by individual service classes so firewall rules stay colocated with
# each service's port definition.
define homelab::firewall_rule (
  Integer[1, 65535]  $port,
  Array[String[1]]   $allowed_cidrs = [],
  Enum['tcp', 'udp'] $proto         = 'tcp',
  String[1]          $comment       = $title,
) {
  if $homelab::hardening::enabled and $homelab::hardening::manage_firewall {
    $allowed_cidrs.each |$cidr| {
      # The primary LAN and trusted VPN CIDRs are already allowed globally by homelab::hardening.
      if !($cidr in $homelab::hardening::trusted_cidrs) {
        exec { "homelab_ufw_${title}_${cidr}_${port}_${proto}":
          command  => "/usr/sbin/ufw allow from ${cidr} to any port ${port} proto ${proto} comment '${comment}'",
          unless   => "/usr/sbin/ufw status | /usr/bin/grep -qE '^${port}/${proto}[[:space:]]+ALLOW[[:space:]]+${cidr}([[:space:]]|\$)'",
          provider => 'shell',
          require  => Exec['hardening_ufw_enable'],
        }
      }
    }
  }
}
