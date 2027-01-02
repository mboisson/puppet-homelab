#!/usr/bin/env bash
set -euo pipefail

# Compiles the full Puppet/OpenVox 8 catalog in CI (or locally on Linux with
# openvox-agent installed) using synthetic dummy secrets derived from
# data/secrets.eyaml, without modifying the host (--noop + unmatched --tags).
#
# Catches runtime catalog-compilation bugs that syntax-only validation misses:
#   - Cross-class variable/ordering errors
#   - Duplicate resource declarations & broken require/notify relationships
#   - Hiera v5 deep-merge & Puppet parameter type mismatches (--strict=error)
#   - Runtime ERB & EPP template rendering errors

REPO_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
cd "${REPO_DIR}"

PUPPET_BIN=""
if [[ -x /opt/puppetlabs/bin/puppet ]]; then
  PUPPET_BIN="/opt/puppetlabs/bin/puppet"
elif command -v puppet >/dev/null 2>&1; then
  PUPPET_BIN="$(command -v puppet)"
else
  echo "ERROR: puppet/openvox binary not found." >&2
  exit 1
fi

RUBY_BIN="/opt/puppetlabs/puppet/bin/ruby"
if [[ ! -x "${RUBY_BIN}" ]]; then
  RUBY_BIN="$(command -v ruby)"
fi

TMP_CI="$(mktemp -d)"
trap 'rm -rf "${TMP_CI}"' EXIT

mkdir -p "${TMP_CI}/data"
cp -R "${REPO_DIR}/data/." "${TMP_CI}/data/"
rm -rf "${TMP_CI}/data/site"
mkdir -p "${TMP_CI}/data/site"
cp -R "${REPO_DIR}/examples/site-config/data/." "${TMP_CI}/data/site/"

# Generate synthetic plaintext secrets matching the exact key structure of
# examples/site-config/data/secrets.eyaml.example so all secret-gated Puppet
# code paths compile cleanly in CI without requiring private site secrets.
CI_SECRETS_SRC="${REPO_DIR}/examples/site-config/data/secrets.eyaml.example"
"${RUBY_BIN}" -ryaml - "${CI_SECRETS_SRC}" "${TMP_CI}/data/ci-secrets.yaml" <<'RUBY'
src = YAML.safe_load_file(ARGV[0])
dummy_bcrypt = '$2a$14$Zkx19XLiW6VYouLHR5NmfOFU0z2GTNmpkT/5qqR7hx4IjWJPDhjvG'
dummy_for = lambda do |key, parent_key|
  return dummy_bcrypt if parent_key.to_s == "basic_auth"
  case key.to_s
  when "repository"
    "s3:https://ci.example/homelab-backups/homelab"
  when /heartbeat_url/
    "https://hc-ping.com/00000000-0000-0000-0000-000000000000"
  when /mail_from|mail_to|smtp_user/
    "ci@example.com"
  when /password_hash/
    dummy_bcrypt
  else
    "ci-dummy-secret"
  end
end

transform = lambda do |obj, key = nil, parent_key = nil|
  case obj
  when Hash
    obj.each_with_object({}) { |(k, v), acc| acc[k] = transform.call(v, k, key) }
  when Array
    obj.map { |v| transform.call(v, key, parent_key) }
  when String
    obj.include?("ENC[") ? dummy_for.call(key, parent_key) : obj
  else
    obj
  end
end

File.write(ARGV[1], YAML.dump(transform.call(src)))
RUBY

cat > "${TMP_CI}/hiera.yaml" <<EOF
---
version: 5
defaults:
  datadir: ${TMP_CI}/data
  data_hash: yaml_data
hierarchy:
  - name: "CI scenario override"
    path: "ci-override.yaml"
  - name: "CI dummy secrets"
    path: "ci-secrets.yaml"
  - name: "Site per-service config"
    glob: "site/services/*.yaml"
  - name: "Site generic homelab config"
    path: "site/homelab.yaml"
  - name: "Default per-service config"
    glob: "services/*.yaml"
  - name: "Default generic homelab config & lookup_options"
    path: "homelab.yaml"
EOF

EXPECTED_CLASSES=(
  "homelab"
  "homelab::base"
  "homelab::notifications"
  "homelab::hardening"
  "homelab::autodeploy"
  "homelab::docker"
  "homelab::homeassistant"
  "homelab::scrypted"
  "homelab::homebox"
  "homelab::wallos"
  "homelab::lan_speedtest"
  "homelab::nextcloud"
  "homelab::hubitat2prom"
  "homelab::hubitat_export"
  "homelab::hubitat_diagnostics"
  "homelab::reolink"
  "homelab::monitoring"
  "homelab::router"
  "homelab::alertmanager"
  "homelab::lan_watch"
  "homelab::victoriametrics"
  "homelab::victorialogs"
  "homelab::portal"
  "homelab::caddy"
  "homelab::grafana"
  "homelab::healthkit"
  "homelab::dns"
  "homelab::cloudflared"
  "homelab::backup"
  "homelab::jobs"
  "homelab::update_alerts"
  "homelab::smoke_test"
)

compile_scenario() {
  local label="$1"
  local remote_access="$2"
  local optional_enabled="${3:-true}"
  local scenario_dir="${TMP_CI}/scenario-${label}"
  mkdir -p "${scenario_dir}/var" "${scenario_dir}/conf" "${scenario_dir}/code"

  cat > "${TMP_CI}/data/ci-override.yaml" <<EOF
---
homelab::remote_access: ${remote_access}
homelab::scrypted::enabled: ${optional_enabled}
homelab::homebox::enabled: ${optional_enabled}
homelab::wallos::enabled: ${optional_enabled}
homelab::lan_speedtest::enabled: ${optional_enabled}
homelab::nextcloud::enabled: ${optional_enabled}
homelab::victorialogs::enabled: ${optional_enabled}
homelab::hubitat_export::enabled: ${optional_enabled}
homelab::hubitat_diagnostics::enabled: ${optional_enabled}
homelab::hubitat_diagnostics::repo_url: 'https://github.com/example/hubitat-diagnostics.git'
homelab::hubitat_diagnostics::instances:
  ci:
    enabled: ${optional_enabled}
homelab::reolink::enabled: ${optional_enabled}
homelab::reolink::instances:
  home_hub:
    host: '192.0.2.140'
    port: 80
    password: 'ci-dummy-reolink-password'
homelab::router::enabled: ${optional_enabled}
homelab::notifications::pushover_enabled: ${optional_enabled}
homelab::alertmanager::pushover_enabled: ${optional_enabled}
homelab::alertmanager::pushover_user_key: 'ci-dummy-pushover-user-key'
homelab::alertmanager::pushover_api_token: 'ci-dummy-pushover-api-token'
EOF

  echo "==> Compiling full Puppet catalog (scenario: ${label}, remote_access=${remote_access}, optional_enabled=${optional_enabled})..."
  "${PUPPET_BIN}" apply \
    --noop \
    --strict=error \
    --tags __ci_compile_only__ \
    --write_catalog_summary \
    --catalog_cache_terminus=json \
    --vardir="${scenario_dir}/var" \
    --confdir="${scenario_dir}/conf" \
    --codedir="${scenario_dir}/code" \
    --logdest=console \
    --color=false \
    --modulepath="${REPO_DIR}/site-modules" \
    --hiera_config="${TMP_CI}/hiera.yaml" \
    "${REPO_DIR}/manifests/site.pp"

  local classes_file="${scenario_dir}/var/state/classes.txt"
  local resources_file="${scenario_dir}/var/state/resources.txt"
  if [[ ! -f "${classes_file}" ]]; then
    echo "ERROR: Expected compiled classes summary at ${classes_file}" >&2
    exit 1
  fi

  for cls in "${EXPECTED_CLASSES[@]}"; do
    if ! grep -qx "${cls}" "${classes_file}"; then
      echo "ERROR: Expected class '${cls}' missing from compiled catalog (${label})!" >&2
      exit 1
    fi
  done

  local cls_count res_count
  cls_count="$(wc -l < "${classes_file}" | tr -d ' ')"
  res_count="$(wc -l < "${resources_file}" | tr -d ' ')"
  echo "  Catalog OK (${label}): ${cls_count} classes, ${res_count} resources compiled cleanly."

  local catalog_json
  catalog_json="$(find "${scenario_dir}/var/client_data/catalog" -maxdepth 1 -name '*.json' -print -quit)"
  if [[ -z "${catalog_json}" || ! -f "${catalog_json}" ]]; then
    echo "ERROR: Expected compiled catalog JSON under ${scenario_dir}/var/client_data/catalog" >&2
    exit 1
  fi

  local rendered_dir="${scenario_dir}/rendered"
  mkdir -p "${rendered_dir}"

  # Extract key rendered File resources from the compiled catalog and verify
  # JSON/YAML syntax across all generated configs.
  "${RUBY_BIN}" -rjson -ryaml -rfileutils - "${catalog_json}" "${rendered_dir}" "${optional_enabled}" "${remote_access}" <<'RUBY'
catalog = JSON.parse(File.read(ARGV[0]))
out_dir = ARGV[1]
optional_enabled = (ARGV[2] == "true")
remote_access = (ARGV[3] == "true")
files = {}
(catalog["resources"] || []).each do |res|
  next unless res["type"] == "File"
  content = (res["parameters"] || {})["content"]
  files[res["title"]] = content if content.is_a?(String)
end

json_targets = %w[
  /etc/docker/daemon.json
  /etc/homelab/notifications.json
  /etc/homelab/adguardhome-desired.json
  /etc/homelab/lan-watch.json
  /etc/homelab/smoke-test.json
  /etc/homelab/update-alerts.json
  /var/www/homelab-portal/config.json
  /etc/homelab/backup/hubitat-hubs.json
  /etc/homelab/backup/extra-paths.json
  /etc/homelab/jobs/jobs.json
  /etc/grafana/homelab-users.json
  /etc/grafana/homelab-gitsync.json
  /etc/grafana/homelab-alerting.json
  /var/lib/grafana/dashboards/homelab/homelab-overview.json
  /var/lib/grafana/dashboards/homelab/network.json
  /var/lib/grafana/dashboards/homelab/dns.json
]
if optional_enabled
  json_targets << "/var/lib/grafana/dashboards/homelab/logs.json"
  json_targets << "/etc/homelab/homebox-provision.json"
  json_targets << "/etc/homelab/wallos-provision.json"
  json_targets << "/etc/homelab/nextcloud-provision.json"
  json_targets << "/etc/homelab/router.json"
  json_targets << "/etc/homelab/hubitat-logs.json"
  json_targets << "/etc/homelab/hubitat-export/config.json"
  json_targets << "/etc/homelab/hubitat-diagnostics/ci.json"
  json_targets << "/etc/homelab/reolink.json"
  json_targets << "/var/lib/grafana/dashboards/homelab/reolink.json"
end
json_targets.each do |path|
  abort "Missing rendered JSON file in catalog: #{path}" unless files.key?(path)
  JSON.parse(files[path])
end

yaml_targets = %w[
  /etc/prometheus/alertmanager.yml
  /etc/prometheus/blackbox.yml
  /etc/victoriametrics/scrape.yml
  /etc/grafana/provisioning/datasources/victoriametrics.yml
  /etc/grafana/provisioning/datasources/alertmanager.yml
  /etc/grafana/provisioning/alerting/homelab-rules.yml
  /etc/grafana/provisioning/dashboards/homelab.yml
  /opt/homelab/homeassistant/compose.yml
]
if optional_enabled
  yaml_targets << "/opt/homelab/scrypted/compose.yml"
  yaml_targets << "/opt/homelab/homebox/compose.yml"
  yaml_targets << "/opt/homelab/wallos/compose.yml"
  yaml_targets << "/opt/homelab/lan-speedtest/compose.yml"
  yaml_targets << "/opt/homelab/nextcloud/compose.yml"
  yaml_targets << "/etc/grafana/provisioning/datasources/victorialogs.yml"
end
yaml_targets.each do |path|
  abort "Missing rendered YAML file in catalog: #{path}" unless files.key?(path)
  YAML.safe_load(files[path])
end

if optional_enabled
  abort "pushover_configs should be rendered in alertmanager.yml when enabled" unless files["/etc/prometheus/alertmanager.yml"].include?("pushover_configs")
  %w[grafana vm dns ha health router hubitat].each do |auto_lh|
    abort "auto-generated Caddy route #{auto_lh}.lan.example.com missing" unless files["/etc/caddy/Caddyfile"].include?("#{auto_lh}.lan.example.com")
  end
else
  abort "router Caddy route should be omitted when router is disabled" if files["/etc/caddy/Caddyfile"].include?("router.lan.example.com")
  %w[grafana vm dns ha health hubitat].each do |auto_lh|
    abort "auto-generated Caddy route #{auto_lh}.lan.example.com missing when optional services disabled" unless files["/etc/caddy/Caddyfile"].include?("#{auto_lh}.lan.example.com")
  end
  abort "scrypted compose.yml should not have content when disabled" if files.key?("/opt/homelab/scrypted/compose.yml")
  abort "homebox compose.yml should not have content when disabled" if files.key?("/opt/homelab/homebox/compose.yml")
  abort "wallos compose.yml should not have content when disabled" if files.key?("/opt/homelab/wallos/compose.yml")
  abort "homebox-provision.json should not have content when disabled" if files.key?("/etc/homelab/homebox-provision.json")
  abort "wallos-provision.json should not have content when disabled" if files.key?("/etc/homelab/wallos-provision.json")
  abort "nextcloud compose.yml should not have content when disabled" if files.key?("/opt/homelab/nextcloud/compose.yml")
  abort "nextcloud-provision.json should not have content when disabled" if files.key?("/etc/homelab/nextcloud-provision.json")
  abort "lan-speedtest compose.yml should not have content when disabled" if files.key?("/opt/homelab/lan-speedtest/compose.yml")
  portal_cfg = JSON.parse(files["/var/www/homelab-portal/config.json"])
  portal_urls = (portal_cfg["sections"] || []).flat_map { |s| (s["items"] || []).map { |i| i["url"] } }
  abort "scrypted portal card should be omitted when disabled" if portal_urls.any? { |u| u.include?("scrypted") }
  abort "homebox portal card should be omitted when disabled" if portal_urls.any? { |u| u.include?("inventory") }
  abort "wallos portal card should be omitted when disabled" if portal_urls.any? { |u| u.include?("subs.") }
  abort "speedtest portal card should be omitted when disabled" if portal_urls.any? { |u| u.include?("speed.") }
  abort "nextcloud portal card should be omitted when disabled" if portal_urls.any? { |u| u.include?("cloud.") }
  abort "victorialogs portal card should be omitted when disabled" if portal_urls.any? { |u| u.include?("logs.") }
  abort "scrypted Caddy route should be omitted when disabled" if files["/etc/caddy/Caddyfile"].include?("scrypted.")
  abort "homebox Caddy route should be omitted when disabled" if files["/etc/caddy/Caddyfile"].include?("inventory.")
  abort "wallos Caddy route should be omitted when disabled" if files["/etc/caddy/Caddyfile"].include?("subs.")
  abort "speedtest Caddy route should be omitted when disabled" if files["/etc/caddy/Caddyfile"].include?("speed.")
  abort "nextcloud Caddy route should be omitted when disabled" if files["/etc/caddy/Caddyfile"].include?("cloud.")
  abort "victorialogs Caddy route should be omitted when disabled" if files["/etc/caddy/Caddyfile"].include?("logs.")
  abort "scrypted blackbox probe should be omitted when disabled" if files["/etc/victoriametrics/scrape.yml"].include?(":11080")
  abort "homebox blackbox probe should be omitted when disabled" if files["/etc/victoriametrics/scrape.yml"].include?(":3100")
  abort "wallos blackbox probe should be omitted when disabled" if files["/etc/victoriametrics/scrape.yml"].include?(":8282")
  abort "speedtest blackbox probe should be omitted when disabled" if files["/etc/victoriametrics/scrape.yml"].include?(":3001")
  abort "nextcloud blackbox probe should be omitted when disabled" if files["/etc/victoriametrics/scrape.yml"].include?(":8080")
  abort "victorialogs scrape/probe should be omitted when disabled" if files["/etc/victoriametrics/scrape.yml"].include?(":9428")
  abort "victorialogs Grafana datasource should not have content when disabled" if files.key?("/etc/grafana/provisioning/datasources/victorialogs.yml")
  abort "logs built-in dashboard should be omitted when victorialogs is disabled" if files.key?("/var/lib/grafana/dashboards/homelab/logs.json")
  abort "hubitat-logs.json should not have content when disabled" if files.key?("/etc/homelab/hubitat-logs.json")
  abort "hubitat-export config.json should not have content when disabled" if files.key?("/etc/homelab/hubitat-export/config.json")
  abort "hubitat-diagnostics ci.json should not have content when disabled" if files.key?("/etc/homelab/hubitat-diagnostics/ci.json")
  abort "pushover_configs should be omitted from alertmanager.yml when disabled" if files["/etc/prometheus/alertmanager.yml"].include?("pushover_configs")
  upd_cfg = JSON.parse(files["/etc/homelab/update-alerts.json"])
  abort "optional_docker_containers should be empty when disabled" unless (upd_cfg["optional_docker_containers"] || []).empty?
end

abort "Missing /etc/modprobe.d/btusb.conf" unless files["/etc/modprobe.d/btusb.conf"]&.include?("options btusb enable_autosuspend=n")
abort "Missing /etc/udev/rules.d/99-bluetooth-usb-power.rules" unless files["/etc/udev/rules.d/99-bluetooth-usb-power.rules"]&.include?('ATTR{idVendor}=="0a5c"')
abort "Missing /etc/udev/rules.d/99-bluetooth-disable.rules for Intel AX201" unless files["/etc/udev/rules.d/99-bluetooth-disable.rules"]&.include?('ATTR{idVendor}=="8087"') && files["/etc/udev/rules.d/99-bluetooth-disable.rules"]&.include?('ATTR{authorized}="0"')
upd_cfg_all = JSON.parse(files["/etc/homelab/update-alerts.json"])
abort "update-alerts.json should enable check_fwupd" unless upd_cfg_all["check_fwupd"] == true
abort "update-alerts.json should include Broadcom BCM20702A1 firmware entry" unless (upd_cfg_all["bluetooth_firmware_files"] || {}).key?("brcm/BCM20702A1-0a5c-21e8.hcd")
abort "update-alerts.json should include Intel AX201 in bluetooth_disabled_adapters" unless (upd_cfg_all["bluetooth_disabled_adapters"] || []).any? { |d| d["vendor"] == "8087" && d["product"] == "0026" }
smoke_cfg_all = JSON.parse(files["/etc/homelab/smoke-test.json"])
abort "smoke-test.json should include bluetooth.firmware_files" unless (smoke_cfg_all.dig("bluetooth", "firmware_files") || {}).key?("brcm/BCM20702A1-0a5c-21e8.hcd")
abort "smoke-test.json should include Intel AX201 in bluetooth.disabled_adapters" unless (smoke_cfg_all.dig("bluetooth", "disabled_adapters") || []).any? { |d| d["vendor"] == "8087" && d["product"] == "0026" }

portal_doc = JSON.parse(files["/var/www/homelab-portal/config.json"])
portal_items = (portal_doc["sections"] || []).flat_map { |s| s["items"] || [] }
abort "portal public_host should be home.example.com" unless portal_doc["public_host"] == "home.example.com"
vm_card = portal_items.find { |i| i["name"] == "VictoriaMetrics" }
abort "VictoriaMetrics portal card should derive https://vm.example.com/vmui" unless vm_card && vm_card["remote_url"] == "https://vm.example.com/vmui"
am_card = portal_items.find { |i| i["name"] == "Alertmanager" }
abort "Alertmanager portal card should point to Grafana silences remotely" unless am_card && am_card["remote_url"] == "https://grafana.example.com/alerting/silences"
%w[AdGuard Scrypted Homebox Wallos Nextcloud VictoriaLogs].each do |lan_only_prefix|
  card = portal_items.find { |i| i["name"].start_with?(lan_only_prefix) }
  abort "#{lan_only_prefix} should remain LAN-only (no remote_url)" if card && card["remote_url"]
end
if remote_access
  caddy_txt = files["/etc/caddy/Caddyfile"]
  abort "Caddyfile should include http://home.example.com:80 when remote_access=true" unless caddy_txt.include?("http://home.example.com:80")
  abort "Caddyfile should omit http://dns.example.com:80 by default (homelab::dns::remote_enabled=false)" if caddy_txt.include?("http://dns.example.com:80")
  portal_block = caddy_txt.split("http://home.example.com:80", 2)[1].to_s.split("\nhttp://", 2)[0].to_s
  abort "home.example.com should inherit basic_auth from vm.example.com" unless portal_block.include?("basic_auth {")
else
  abort "Caddyfile should omit home.example.com when remote_access=false" if files["/etc/caddy/Caddyfile"].include?("home.example.com")
end

daemon_exports = {
  "/etc/caddy/Caddyfile" => "Caddyfile",
  "/etc/prometheus/alertmanager.yml" => "alertmanager.yml",
  "/etc/prometheus/blackbox.yml" => "blackbox.yml",
  "/etc/unbound/unbound.conf.d/homelab.conf" => "unbound-homelab.conf",
  "/etc/ssh/sshd_config.d/00-homelab-hardening.conf" => "sshd-hardening.conf",
  "/etc/sudoers.d/admin" => "sudoers-admin",
  "/etc/grafana/provisioning/alerting/homelab-rules.yml" => "homelab-rules.yml",
  "/etc/victoriametrics/scrape.yml" => "scrape.yml",
}
daemon_exports.each do |path, name|
  abort "Missing rendered daemon config in catalog: #{path}" unless files.key?(path)
  File.write(File.join(out_dir, name), files[path])
end

# Export all rendered systemd .service and .timer units for schedule/syntax validation
systemd_dir = File.join(out_dir, "systemd")
FileUtils.mkdir_p(systemd_dir)
unit_count = 0
files.each do |path, content|
  next unless path.start_with?("/etc/systemd/system/") && (path.end_with?(".service") || path.end_with?(".timer"))
  File.write(File.join(systemd_dir, File.basename(path)), content)
  unit_count += 1
end
abort "Expected rendered systemd units in catalog, found 0" if unit_count == 0

# Export rendered Docker Compose files (+ referenced env_file) for `docker compose config -q`
compose_dir = File.join(out_dir, "compose")
FileUtils.mkdir_p(compose_dir)
if files.key?("/etc/homelab/homebox.env")
  File.write(File.join(compose_dir, "homebox.env"), files["/etc/homelab/homebox.env"])
end
File.write(File.join(compose_dir, "homebox-pepper.env"), files["/etc/homelab/homebox-pepper.env"] || "HBOX_AUTH_API_KEY_PEPPER=ci-dummy-pepper-value-at-least-32-bytes\n")
if files.key?("/etc/homelab/nextcloud.env")
  File.write(File.join(compose_dir, "nextcloud.env"), files["/etc/homelab/nextcloud.env"])
end
if files.key?("/etc/homelab/nextcloud-db.env")
  File.write(File.join(compose_dir, "nextcloud-db.env"), files["/etc/homelab/nextcloud-db.env"])
end
File.write(File.join(compose_dir, "nextcloud-secrets.env"), files["/etc/homelab/nextcloud-secrets.env"] || "POSTGRES_PASSWORD=ci\nREDIS_HOST_PASSWORD=ci\n")
compose_exports = {
  "/opt/homelab/homeassistant/compose.yml" => "homeassistant.yml",
}
if optional_enabled
  compose_exports["/opt/homelab/scrypted/compose.yml"] = "scrypted.yml"
  compose_exports["/opt/homelab/homebox/compose.yml"] = "homebox.yml"
  compose_exports["/opt/homelab/wallos/compose.yml"] = "wallos.yml"
  compose_exports["/opt/homelab/lan-speedtest/compose.yml"] = "lan-speedtest.yml"
  compose_exports["/opt/homelab/nextcloud/compose.yml"] = "nextcloud.yml"
end
compose_exports.each do |path, name|
  abort "Missing rendered Compose file in catalog: #{path}" unless files.key?(path)
  content = files[path]
    .gsub("/etc/homelab/homebox.env", File.join(compose_dir, "homebox.env"))
    .gsub("/etc/homelab/homebox-pepper.env", File.join(compose_dir, "homebox-pepper.env"))
    .gsub("/etc/homelab/nextcloud.env", File.join(compose_dir, "nextcloud.env"))
    .gsub("/etc/homelab/nextcloud-db.env", File.join(compose_dir, "nextcloud-db.env"))
    .gsub("/etc/homelab/nextcloud-secrets.env", File.join(compose_dir, "nextcloud-secrets.env"))
  File.write(File.join(compose_dir, name), content)
end

# Export rendered bash scripts for ShellCheck validation
scripts_dir = File.join(out_dir, "scripts")
FileUtils.mkdir_p(scripts_dir)
script_exports = {
  "/usr/local/sbin/homelab-backup"          => "homelab-backup.sh",
  "/usr/local/sbin/homelab-docker-firewall" => "homelab-docker-firewall.sh",
  "/usr/local/sbin/puppet-homelab-sync"     => "puppet-homelab-sync.sh",
  "/usr/local/sbin/hubitat2prom-sync"       => "hubitat2prom-sync.sh",
  "/usr/local/sbin/victoriametrics-update"  => "victoriametrics-update.sh",
  "/usr/local/sbin/adguardhome-install"     => "adguardhome-install.sh",
  "/usr/local/sbin/homelab-heartbeat"       => "homelab-heartbeat.sh",
  "/etc/update-motd.d/99-homelab"           => "motd-homelab.sh",
  "/usr/local/bin/homelab"                  => "homelab-cli.sh",
}
if optional_enabled
  script_exports["/usr/local/sbin/victorialogs-update"] = "victorialogs-update.sh"
end
script_exports.each do |path, name|
  abort "Missing rendered shell script in catalog: #{path}" unless files.key?(path)
  File.write(File.join(scripts_dir, name), files[path])
end

puts "  Rendered JSON (#{json_targets.length}), YAML (#{yaml_targets.length}), Compose (#{compose_exports.length}), Systemd (#{unit_count}) & Shell (#{script_exports.length}) OK."
RUBY

  # Validate rendered Grafana alert rules (unique UIDs/titles, severities,
  # PromQL metric prefixes, runbook coverage) and VictoriaMetrics scrape.yml.
  python3 - "${rendered_dir}/homelab-rules.yml" "${rendered_dir}/scrape.yml" "${rendered_dir}/systemd" "${REPO_DIR}/docs/RUNBOOK.md" <<'PY'
import pathlib, re, sys, yaml

rules_doc = yaml.safe_load(pathlib.Path(sys.argv[1]).read_text(encoding="utf-8"))
runbook_txt = pathlib.Path(sys.argv[4]).read_text(encoding="utf-8") if pathlib.Path(sys.argv[4]).exists() else ""
seen_uids, seen_titles = set(), set()
valid_sevs = {"critical", "warning", "info"}
known_metric_prefixes = (
    "node_", "probe_", "up", "zigbeestatus", "cpu5min", "freememory",
    "isp_speedtest_", "homelab_container_", "homelab_nvme_", "homelab_disk_",
    "homelab_ata_", "homelab_backup_", "homelab_puppet_sync_", "homelab_router_",
    "homelab_hubitat_diag_", "homelab_reolink_",
    "homelab_log_", "homelab_hubitat_emitter_", "homelab_auth_failures_",
    "homelab_ufw_block", "homelab_caddy_auth_errors_",
    "lan_devices_",
)
promql_funcs = {
    "max", "min", "sum", "avg", "abs", "rate", "increase", "time", "by", "without",
    "avg_over_time", "clamp_min", "changes", "offset", "or", "and", "unless",
}
rule_count = 0
for grp in rules_doc.get("groups") or []:
    for rule in grp.get("rules") or []:
        rule_count += 1
        uid = rule.get("uid", "")
        title = rule.get("title", "")
        if not uid or uid in seen_uids:
            raise SystemExit(f"Duplicate or empty Grafana alert UID: {uid!r}")
        if not title or title in seen_titles:
            raise SystemExit(f"Duplicate or empty Grafana alert title: {title!r}")
        seen_uids.add(uid)
        seen_titles.add(title)
        sev = (rule.get("labels") or {}).get("severity", "")
        if sev not in valid_sevs:
            raise SystemExit(f"Invalid severity {sev!r} on alert {title}")
        for_dur = str(rule.get("for", ""))
        if not re.match(r"^\d+[smh]$", for_dur):
            raise SystemExit(f"Invalid 'for' duration {for_dur!r} on alert {title}")
        expr = rule["data"][0]["model"]["expr"]
        # Strip label matchers {...} and range vectors [...] before scanning metric identifiers
        stripped = re.sub(r"\{[^}]*\}", " ", expr)
        stripped = re.sub(r"\[[^\]]*\]", " ", stripped)
        tokens = re.findall(r"\b[a-zA-Z_][a-zA-Z0-9_]*\b", stripped)
        metrics = [t for t in tokens if t not in promql_funcs]
        if not metrics:
            raise SystemExit(f"No metric identifier found in alert {title}: {expr}")
        for m in metrics:
            if not any(m == p or m.startswith(p) for p in known_metric_prefixes):
                raise SystemExit(f"Unknown metric {m!r} in Grafana alert {title}: {expr}")
        if runbook_txt and title not in runbook_txt:
            raise SystemExit(f"Grafana alert {title!r} is missing from docs/RUNBOOK.md")

scrape_doc = yaml.safe_load(pathlib.Path(sys.argv[2]).read_text(encoding="utf-8"))
jobs = [j.get("job_name") for j in (scrape_doc.get("scrape_configs") or [])]
if len(jobs) != len(set(jobs)):
    raise SystemExit(f"Duplicate VictoriaMetrics scrape job_name(s): {jobs}")
for req_job in ("victoriametrics", "node_exporter", "blackbox_icmp", "blackbox_icmp_warning", "blackbox_http", "blackbox_dns_local", "blackbox_dns_recursive"):
    if req_job not in jobs:
        raise SystemExit(f"Expected VictoriaMetrics scrape job missing: {req_job}")

# Basic structural check on all rendered systemd .service and .timer units
systemd_dir = pathlib.Path(sys.argv[3])
for unit in sorted(systemd_dir.iterdir()):
    txt = unit.read_text(encoding="utf-8")
    if "<%" in txt or "%>" in txt:
        raise SystemExit(f"Unrendered template marker in {unit.name}")
    if "[Unit]" not in txt:
        raise SystemExit(f"Missing [Unit] section in {unit.name}")
    if unit.suffix == ".service" and ("[Service]" not in txt or "ExecStart=" not in txt):
        raise SystemExit(f"Invalid .service unit {unit.name}: missing [Service] or ExecStart=")
    if unit.suffix == ".timer" and ("[Timer]" not in txt or ("OnCalendar=" not in txt and "OnUnitActiveSec=" not in txt)):
        raise SystemExit(f"Invalid .timer unit {unit.name}: missing [Timer] schedule")

print(f"  Alert rules ({rule_count}), scrape jobs ({len(jobs)}) & systemd unit structure OK.")
PY

  # Validate every OnCalendar= and timer timespan with systemd-analyze (when available)
  if command -v systemd-analyze >/dev/null 2>&1; then
    local cal_count=0 ts_count=0
    for timer_f in "${rendered_dir}/systemd/"*.timer; do
      while IFS='=' read -r k v; do
        case "${k}" in
          OnCalendar)
            if [[ -n "${v}" ]]; then
              systemd-analyze calendar "${v}" >/dev/null
              cal_count=$((cal_count + 1))
            fi
            ;;
          OnBootSec|OnUnitActiveSec|AccuracySec|RandomizedDelaySec)
            if [[ -n "${v}" ]]; then
              systemd-analyze timespan "${v}" >/dev/null
              ts_count=$((ts_count + 1))
            fi
            ;;
        esac
      done < "${timer_f}"
    done
    echo "  Daemon validator OK (${label}): systemd-analyze (${cal_count} OnCalendar, ${ts_count} timespans)"
  fi

  # Validate rendered blackbox.yml with prometheus-blackbox-exporter --config.check
  local bb_bin=""
  if command -v prometheus-blackbox-exporter >/dev/null 2>&1; then
    bb_bin="$(command -v prometheus-blackbox-exporter)"
  elif command -v blackbox_exporter >/dev/null 2>&1; then
    bb_bin="$(command -v blackbox_exporter)"
  fi
  if [[ -n "${bb_bin}" ]]; then
    "${bb_bin}" --config.file="${rendered_dir}/blackbox.yml" --config.check >/dev/null
    echo "  Daemon validator OK (${label}): blackbox_exporter --config.check"
  elif [[ "${CI:-}" == "true" ]]; then
    echo "ERROR: prometheus-blackbox-exporter is required in CI to validate blackbox.yml." >&2
    exit 1
  fi

  # Run real daemon config validators against the rendered catalog files.
  if command -v caddy >/dev/null 2>&1; then
    local caddy_cfg="${rendered_dir}/Caddyfile"
    if grep -qE '/etc/caddy/certs/[^[:space:]]+\.pem' "${caddy_cfg}"; then
      local ci_cert_dir="${TMP_CI}/ci-caddy-certs"
      if [[ ! -f "${ci_cert_dir}/fullchain.pem" ]]; then
        mkdir -p "${ci_cert_dir}"
        openssl req -x509 -newkey rsa:2048 -nodes \
          -keyout "${ci_cert_dir}/privkey.pem" \
          -out "${ci_cert_dir}/fullchain.pem" \
          -days 1 -subj "/CN=*.lan.ci.invalid" >/dev/null 2>&1
      fi
      caddy_cfg="${rendered_dir}/Caddyfile.ci"
      sed -E \
        -e "s#/etc/caddy/certs/[^[:space:]]+/fullchain\.pem#${ci_cert_dir}/fullchain.pem#g" \
        -e "s#/etc/caddy/certs/[^[:space:]]+/privkey\.pem#${ci_cert_dir}/privkey.pem#g" \
        "${rendered_dir}/Caddyfile" > "${caddy_cfg}"
    fi
    caddy validate --config "${caddy_cfg}" --adapter caddyfile >/dev/null
    echo "  Daemon validator OK (${label}): caddy validate"
  elif [[ "${CI:-}" == "true" ]]; then
    echo "ERROR: caddy is required in CI to validate Caddyfile." >&2
    exit 1
  fi

  if command -v amtool >/dev/null 2>&1; then
    amtool check-config "${rendered_dir}/alertmanager.yml" >/dev/null
    for pair in "critical:homelab-critical" "warning:homelab-warning" "info:homelab-info"; do
      sev="${pair%%:*}"
      want_rcvr="${pair##*:}"
      route_out="$(amtool config routes test --config.file="${rendered_dir}/alertmanager.yml" "severity=${sev}")"
      if ! printf '%s\n' "${route_out}" | grep -qw "${want_rcvr}"; then
        echo "ERROR: Alertmanager route for severity=${sev} expected '${want_rcvr}', got: ${route_out}" >&2
        exit 1
      fi
    done
    echo "  Daemon validator OK (${label}): amtool check-config + route tests"
  elif [[ "${CI:-}" == "true" ]]; then
    echo "ERROR: amtool is required in CI to validate alertmanager.yml." >&2
    exit 1
  fi

  if command -v docker >/dev/null 2>&1 && docker compose version >/dev/null 2>&1; then
    local compose_count=0
    for cf in "${rendered_dir}/compose/"*.yml; do
      docker compose -f "${cf}" config -q
      compose_count=$((compose_count + 1))
    done
    echo "  Daemon validator OK (${label}): docker compose config (${compose_count} stacks)"
  elif [[ "${CI:-}" == "true" ]]; then
    echo "ERROR: docker compose is required in CI to validate Compose schemas." >&2
    exit 1
  fi

  if command -v shellcheck >/dev/null 2>&1; then
    shellcheck "${rendered_dir}/scripts/"*.sh
    echo "  Daemon validator OK (${label}): shellcheck on rendered templates"
  elif [[ "${CI:-}" == "true" ]]; then
    echo "ERROR: shellcheck is required in CI to validate rendered shell templates." >&2
    exit 1
  fi

  local unbound_chk=""
  if command -v unbound-checkconf >/dev/null 2>&1; then
    unbound_chk="$(command -v unbound-checkconf)"
  elif [[ -x /usr/sbin/unbound-checkconf ]]; then
    unbound_chk="/usr/sbin/unbound-checkconf"
  fi
  if [[ -n "${unbound_chk}" ]]; then
    "${unbound_chk}" "${rendered_dir}/unbound-homelab.conf" >/dev/null
    echo "  Daemon validator OK (${label}): unbound-checkconf"
  elif [[ "${CI:-}" == "true" ]]; then
    echo "ERROR: unbound-checkconf is required in CI to validate unbound config." >&2
    exit 1
  fi

  if [[ -x /usr/sbin/visudo ]]; then
    /usr/sbin/visudo -cf "${rendered_dir}/sudoers-admin" >/dev/null
    echo "  Daemon validator OK (${label}): visudo -cf"
  elif [[ "${CI:-}" == "true" ]]; then
    echo "ERROR: visudo is required in CI to validate sudoers." >&2
    exit 1
  fi

  if [[ -x /usr/sbin/sshd ]]; then
    local ssh_key="${TMP_CI}/ci_ssh_host_ed25519_key"
    if [[ ! -f "${ssh_key}" ]]; then
      ssh-keygen -q -t ed25519 -N '' -f "${ssh_key}"
    fi
    if [[ ! -d /run/sshd ]] && command -v sudo >/dev/null 2>&1; then
      sudo mkdir -p /run/sshd
    fi
    /usr/sbin/sshd -t -f "${rendered_dir}/sshd-hardening.conf" -o "HostKey=${ssh_key}"
    echo "  Daemon validator OK (${label}): sshd -t"
  elif [[ "${CI:-}" == "true" ]]; then
    echo "ERROR: sshd is required in CI to validate sshd-hardening.conf." >&2
    exit 1
  fi
}

compile_scenario "lan-only" "false" "true"
compile_scenario "remote-access" "true" "true"
compile_scenario "optional-disabled" "false" "false"

echo "All Puppet catalog compilation checks passed!"
