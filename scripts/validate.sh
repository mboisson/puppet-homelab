#!/usr/bin/env bash
set -euo pipefail

# Runs repository validation checks locally (macOS/Linux) and in GitHub Actions CI.

REPO_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
CONFIG_DIR=""
PUBLIC_CHECK="false"
while [[ $# -gt 0 ]]; do
  case "$1" in
    --config-dir)
      CONFIG_DIR="$2"
      shift 2
      ;;
    --public-check)
      PUBLIC_CHECK="true"
      shift
      ;;
    *)
      echo "Usage: $0 [--config-dir PATH] [--public-check]" >&2
      exit 2
      ;;
  esac
done
cd "${REPO_DIR}"

echo "==> 1. Checking for accidentally committed plaintext private keys..."
if git ls-files | grep -qE 'private_key.*\.pem$'; then
  echo "ERROR: Plaintext private key file is tracked in Git!" >&2
  exit 1
fi
if git grep -IlE -- '-----BEGIN [A-Z ]*PRIVATE KEY-----' -- ':!scripts/validate.sh' ':!*.gpg' >/dev/null 2>&1; then
  echo "ERROR: Plaintext PEM private key content detected in tracked file(s)!" >&2
  git grep -IlE -- '-----BEGIN [A-Z ]*PRIVATE KEY-----' -- ':!scripts/validate.sh' ':!*.gpg' >&2
  exit 1
fi
echo "OK: no plaintext private keys tracked."

echo "==> 2. Validating YAML syntax and eyaml PKCS7 envelopes..."
ruby -ryaml -rbase64 -ropenssl - "${CONFIG_DIR}" <<'RUBY'
  config_dir = ARGV[0].to_s
  yaml_files = %w[hiera.yaml autoinstall/user-data.example].select { |f| File.exist?(f) }
  yaml_files.concat(Dir.glob("data/**/*.{yaml,eyaml}").sort)
  yaml_files.concat(Dir.glob("examples/**/*.{yaml,eyaml}").sort)
  if !config_dir.empty? && Dir.exist?(config_dir)
    yaml_files.concat(Dir.glob(File.join(config_dir, "data/**/*.{yaml,eyaml}")).sort)
  end
  yaml_files.uniq!

  eyaml_files = yaml_files.select { |f| f.end_with?(".eyaml") }
  yaml_files.each do |f|
    YAML.safe_load_file(f)
    puts "  YAML OK: #{f}"
  end

  count = 0
  walk = lambda do |obj, path|
    case obj
    when Hash
      obj.each { |k, v| walk.call(v, "#{path}.#{k}") }
    when Array
      obj.each_with_index { |v, idx| walk.call(v, "#{path}[#{idx}]") }
    when String
      next unless obj.include?("ENC[")
      m = obj.match(/\AENC\[PKCS7,([A-Za-z0-9+\/=]+)\]\z/)
      abort "ERROR: Invalid single-line PKCS7 format at #{path}" unless m
      OpenSSL::PKCS7.new(Base64.strict_decode64(m[1]))
      count += 1
    end
  end
  eyaml_files.each do |ef|
    walk.call(YAML.safe_load_file(ef), ef)
  end
  puts "  PKCS7 OK: #{count} encrypted values verified across #{eyaml_files.length} eyaml file(s)."

  cert_candidates = []
  cert_candidates << File.join(config_dir, "keys/public_key.pkcs7.pem") unless config_dir.empty?
  cert_candidates << "keys/public_key.pkcs7.pem"
  cert_candidates.uniq.each do |cert_path|
    next unless File.exist?(cert_path)
    cert = OpenSSL::X509::Certificate.new(File.read(cert_path))
    days_left = (cert.not_after - Time.now.utc) / 86400.0
    abort "ERROR: #{cert_path} expired on #{cert.not_after}!" if days_left <= 0
    if days_left <= 30
      warn "  WARN: #{cert_path} expires in #{days_left.round(1)} days (#{cert.not_after})"
    else
      puts "  PKCS7 cert OK (#{cert_path}): valid until #{cert.not_after.utc.strftime("%Y-%m-%d")} (#{days_left.to_i}d left)"
    end
  end
RUBY

echo "==> 3. Validating ERB template syntax..."
for erb_file in site-modules/homelab/templates/*.erb; do
  erb -P -x -T '-' "${erb_file}" | ruby -c >/dev/null
  echo "  ERB OK: ${erb_file}"
done

echo "==> 4. Validating Python templates, Bash scripts, EPP params, and Markdown links..."
python3 - <<'PY'
import ast
import os
import pathlib
import re
import shutil
import subprocess
import tempfile
import time

root = pathlib.Path(".")

# 4a. Python AST on *.py.epp
py_files = sorted((root / "site-modules/homelab/templates").glob("*.py.epp"))
for py_tpl in py_files:
    src = py_tpl.read_text(encoding="utf-8")
    clean = re.sub(r"\A<%-?[ \t]*\|.*?\|[ \t]*-?%>\n?", "", src, flags=re.S)
    clean = re.sub(r"<%=.*?%>", "123", clean)
    ast.parse(clean, filename=str(py_tpl))
print(f"  Python AST OK: {len(py_files)} templates")

# 4b. Bash syntax on scripts/*.sh and rendered *.sh.epp
sh_scripts = sorted((root / "scripts").glob("*.sh"))
for sh in sh_scripts:
    res = subprocess.run(["bash", "-n", str(sh)], capture_output=True, text=True)
    if res.returncode != 0:
        raise SystemExit(f"bash -n failed on {sh}: {res.stderr}")

sh_tpls = sorted((root / "site-modules/homelab/templates").glob("*.sh.epp"))
for sh_tpl in sh_tpls:
    src = sh_tpl.read_text(encoding="utf-8")
    clean = re.sub(r"\A<%-?[ \t]*\|.*?\|[ \t]*-?%>\n?", "", src, flags=re.S)
    clean = re.sub(r"<%=.*?%>", "dummy", clean)
    clean = re.sub(r"<%-?.*?-?%>", "", clean, flags=re.S)
    with tempfile.NamedTemporaryFile("w", suffix=".sh", delete=True) as tf:
        tf.write(clean)
        tf.flush()
        res = subprocess.run(["bash", "-n", tf.name], capture_output=True, text=True)
        if res.returncode != 0:
            raise SystemExit(f"bash -n failed on {sh_tpl}: {res.stderr}")
print(f"  Bash syntax OK: {len(sh_scripts)} scripts, {len(sh_tpls)} .sh.epp templates")

# 4c. EPP parameter matching across manifests (supports optional `= default` params)
epp_all = {}
epp_required = {}
for p in sorted((root / "site-modules/homelab/templates").glob("*.epp")):
    txt = p.read_text(encoding="utf-8")
    m = re.match(r"\A<%-?[ \t]*\|(.*?)\|[ \t]*-?%>", txt, flags=re.S)
    all_p = set()
    req_p = set()
    if m:
        for pm in re.finditer(r"\$([a-zA-Z_][a-zA-Z0-9_]*)\s*(=)?", m.group(1)):
            pname = pm.group(1)
            all_p.add(pname)
            if not pm.group(2):
                req_p.add(pname)
    epp_all[p.name] = all_p
    epp_required[p.name] = req_p

manifests = sorted((root / "site-modules/homelab/manifests").glob("*.pp"))
errors = []
for mf in manifests:
    txt = mf.read_text(encoding="utf-8")
    for m in re.finditer(r"epp\(\s*'homelab/([^']+)'\s*(?:,\s*\{(.*?)\}\s*)?\)", txt, flags=re.S):
        tpl = m.group(1)
        if tpl not in epp_all:
            errors.append(f"{mf}: missing template {tpl}")
            continue
        passed = set()
        if m.group(2):
            for km in re.finditer(r"'([a-zA-Z_][a-zA-Z0-9_]*)'\s*=>", m.group(2)):
                passed.add(km.group(1))
        missing = epp_required[tpl] - passed
        extra = passed - epp_all[tpl]
        if missing or extra:
            errors.append(f"{mf} -> {tpl}: missing={missing}, extra={extra}")
if errors:
    raise SystemExit("EPP parameter errors:\n" + "\n".join(errors))
print(f"  EPP params OK: {len(manifests)} manifests, {len(epp_all)} EPP templates")

# 4c-2. Check for reserved Puppet class/define parameter names (catches CI failures on macOS)
reserved_params = {
    "title", "name", "alias", "audit", "before", "loglevel",
    "noop", "notify", "require", "schedule", "stage", "subscribe", "tag",
}
param_errors = []
for mf in manifests:
    txt = mf.read_text(encoding="utf-8")
    for m in re.finditer(r"\b(?:class|define)\s+[a-zA-Z0-9_:]+\s*\((.*?)\)\s*\{", txt, flags=re.S):
        block = re.sub(r"#.*", "", m.group(1))
        for pm in re.finditer(r"(?:^|,)\s*[^=,$]*\$([a-zA-Z_][a-zA-Z0-9_]*)", block, flags=re.M):
            pname = pm.group(1)
            if pname in reserved_params:
                param_errors.append(f"{mf}: reserved Puppet parameter name '${pname}'")
if param_errors:
    raise SystemExit("Puppet reserved parameter errors:\n" + "\n".join(param_errors))
print(f"  Puppet reserved param check OK: {len(manifests)} manifests")

# 4d. Relative Markdown links (skip append-only historical logs)
skip_logs = {"CONVERSATION_LOG.md", "HARDWARE_SHOPPING_LOG.md"}
md_files = [root / "README.md"] + [
    p for p in sorted((root / "docs").rglob("*.md")) if p.name not in skip_logs
]
broken = []
link_count = 0
for md in md_files:
    txt = md.read_text(encoding="utf-8")
    for m in re.finditer(r"\[[^\]]+\]\(([^)]+)\)", txt):
        target = m.group(1)
        if target.startswith(("http://", "https://", "mailto:", "#")):
            continue
        path_part = target.split("#", 1)[0]
        resolved = (md.parent / path_part).resolve()
        link_count += 1
        if not resolved.exists():
            broken.append(f"{md}: broken link -> {target}")
if broken:
    raise SystemExit("Broken Markdown links:\n" + "\n".join(broken))
print(f"  Markdown links OK: {link_count} links across {len(md_files)} files")

# 4e. Ensure conversation logs contain no unredacted secrets
secret_checks = [
    ("bcrypt hash", r"\$2[aby]\$\d{2}\$[./A-Za-z0-9]{53}"),
    ("Cloudflare R2 account endpoint", r"[0-9a-f]{32}\.r2\.cloudflarestorage\.com"),
    ("GitHub PAT", r"\b(?:ghp|gho|ghu|ghs|ghr|github_pat)_[A-Za-z0-9_]{10,}\b"),
    ("PEM private key", r"-----BEGIN [A-Z ]*PRIVATE KEY-----"),
    ("JWT token", r"\beyJ[A-Za-z0-9_-]{20,}\.[A-Za-z0-9_-]{10,}\.[A-Za-z0-9_-]{10,}\b"),
]
for log_name in sorted(skip_logs):
    conv_log = root / "docs" / log_name
    if conv_log.exists():
        log_txt = conv_log.read_text(encoding="utf-8")
        leaks = [label for label, pat in secret_checks if re.search(pat, log_txt)]
        if leaks:
            raise SystemExit(f"Unredacted secrets detected in docs/{log_name}: " + ", ".join(leaks))
print("  Conversation log redaction OK.")

# 4f. Verify GPG signer key files are not expired or revoked
gpg_bin = shutil.which("gpg")
if gpg_bin:
    for asc_file in sorted((root / "keys").glob("*signers.asc")):
        with tempfile.TemporaryDirectory(prefix="homelab-val-gpg-") as tmp_gpg:
            res = subprocess.run(
                [gpg_bin, "--batch", "--show-keys", "--with-colons", str(asc_file)],
                capture_output=True,
                text=True,
                env=dict(os.environ, GNUPGHOME=tmp_gpg),
            )
            if res.returncode != 0:
                raise SystemExit(f"gpg --show-keys failed on {asc_file}: {res.stderr}")
            now_ts = time.time()
            checked_keys = 0
            for raw in res.stdout.splitlines():
                fields = raw.split(":")
                if not fields or fields[0] not in ("pub", "sub"):
                    continue
                validity = fields[1] if len(fields) > 1 else ""
                keyid = fields[4] if len(fields) > 4 else ""
                exp_raw = fields[6] if len(fields) > 6 else ""
                caps = fields[11] if len(fields) > 11 else ""
                if fields[0] == "pub" or "s" in caps.lower():
                    checked_keys += 1
                    if validity == "r":
                        raise SystemExit(f"ERROR: GPG signing key {keyid} in {asc_file} is revoked!")
                    if exp_raw.isdigit():
                        days_left = (int(exp_raw) - now_ts) / 86400.0
                        if days_left <= 0:
                            raise SystemExit(f"ERROR: GPG signing key {keyid} in {asc_file} is expired!")
                        if days_left <= 30:
                            print(f"  WARN: GPG signing key {keyid} in {asc_file.name} expires in {days_left:.1f} days")
            print(f"  GPG {asc_file.name} OK: {checked_keys} signing key(s) valid.")

# 4g. Validate Subiquity autoinstall structure & embedded cloud-init user-data
autoinstall_file = root / "autoinstall/user-data.example"
if autoinstall_file.exists():
    try:
        import yaml as _yaml
    except ImportError:
        _yaml = None
    if _yaml is not None:
        ai_doc = _yaml.safe_load(autoinstall_file.read_text(encoding="utf-8"))
        ai = (ai_doc or {}).get("autoinstall") or {}
        if ai.get("version") != 1:
            raise SystemExit("ERROR: autoinstall/user-data.example missing autoinstall.version: 1")
        for req_k in ("locale", "timezone", "storage", "network", "ssh", "user-data", "late-commands"):
            if req_k not in ai:
                raise SystemExit(f"ERROR: autoinstall/user-data.example missing autoinstall.{req_k}")
        ci_bin = shutil.which("cloud-init")
        if ci_bin:
            with tempfile.NamedTemporaryFile("w", suffix=".yaml", delete=True) as cf:
                cf.write("#cloud-config\n" + _yaml.safe_dump(ai["user-data"]))
                cf.flush()
                res = subprocess.run([ci_bin, "schema", "--config-file", cf.name], capture_output=True, text=True)
                if res.returncode != 0:
                    raise SystemExit(f"cloud-init schema failed on autoinstall.user-data:\n{res.stdout}\n{res.stderr}")
            print("  Autoinstall & cloud-init schema OK.")
        else:
            print("  Autoinstall structure OK (cloud-init schema runs in CI).")
# 4h. Validate shipped built-in Grafana dashboard JSON files
builtin_dash_dir = root / "site-modules/homelab/files/grafana/dashboards"
if builtin_dash_dir.exists():
    import json as _json
    dash_files = sorted(builtin_dash_dir.glob("*.json"))
    seen_uids = set()
    for df in dash_files:
        doc = _json.loads(df.read_text(encoding="utf-8"))
        uid = doc.get("uid", "")
        if not uid or uid in seen_uids:
            raise SystemExit(f"ERROR: Missing or duplicate built-in dashboard UID in {df}: {uid!r}")
        seen_uids.add(uid)
        if doc.get("id") is not None:
            raise SystemExit(f"ERROR: Built-in dashboard {df} must have id=null")
    print(f"  Built-in Grafana dashboards OK: {len(dash_files)} dashboards")
PY

echo "==> 5. Running Python unit tests..."
GIT_CONFIG_GLOBAL=/dev/null python3 -B -m unittest discover -s tests -v

echo "==> 6. Running ShellCheck (if installed)..."
if command -v shellcheck >/dev/null 2>&1; then
  shellcheck scripts/*.sh
  echo "  ShellCheck OK: scripts/*.sh"
elif [[ "${CI:-}" == "true" ]]; then
  echo "ERROR: shellcheck is required in CI but not installed." >&2
  exit 1
else
  echo "  Skipped (shellcheck not installed locally; runs in GitHub Actions CI)."
fi

echo "==> 7. Running Puppet/OpenVox parser & EPP validation (if installed)..."
PUPPET_BIN=""
if [[ -x /opt/puppetlabs/bin/puppet ]]; then
  PUPPET_BIN="/opt/puppetlabs/bin/puppet"
elif command -v puppet >/dev/null 2>&1; then
  PUPPET_BIN="$(command -v puppet)"
fi

if [[ -n "${PUPPET_BIN}" ]]; then
  "${PUPPET_BIN}" parser validate manifests/site.pp site-modules/homelab/manifests/*.pp
  "${PUPPET_BIN}" epp validate site-modules/homelab/templates/*.epp
  echo "  Puppet/OpenVox parser & EPP OK."
elif [[ "${CI:-}" == "true" ]]; then
  echo "ERROR: puppet/openvox is required in CI but not installed." >&2
  exit 1
else
  echo "  Skipped (puppet/openvox not installed locally; runs in GitHub Actions CI)."
fi

echo "All validation checks passed!"

if [[ "${PUBLIC_CHECK}" == "true" ]]; then
  echo "==> 8. Running public-export PII leak check (excluding data/site/, keys/, personal logs & migration script)..."
  PII_PATTERN='(mboisson|maxime|patrice|joannick|boissonneault|macamano|zepto\.ca|calculquebec|ulaval\.ca|192\.168\.6\.|192\.168\.1\.2\b|84:47:09|A0:AD:9F:37|60:CF:84:FC)'
  if git grep -inE "${PII_PATTERN}" -- \
    ':!data/site/*' \
    ':!keys/*' \
    ':!LICENSE' \
    ':!docs/CONVERSATION_LOG.md' \
    ':!docs/HARDWARE_SHOPPING_LOG.md' \
    ':!scripts/migrate-from-old-host.sh' \
    ':!scripts/validate.sh'; then
    echo "ERROR: Personal/site-specific identifiers detected outside data/site/ and keys/!" >&2
    exit 1
  fi
  echo "  Public PII leak check OK: zero leaks detected."
fi
