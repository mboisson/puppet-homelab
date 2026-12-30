# Per-class systemd daemon-reload helper.
# Giving each Puppet class its own refreshonly daemon-reload resource avoids
# cross-class dependency cycles when classes are chained in init.pp.
define homelab::systemd_reload {
  exec { "homelab_systemd_daemon_reload_${title}":
    command     => '/usr/bin/systemctl daemon-reload',
    refreshonly => true,
  }
}
