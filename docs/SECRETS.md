# Managing & Rotating Secrets (`hiera-eyaml`)

All secrets for this repository live encrypted in [`data/secrets.eyaml`](../examples/site-config/data/secrets.eyaml.example) using `hiera-eyaml` PKCS7 encryption.

> **On a fresh rebuild using this repo as-is**, all secrets and keys are already committed—you only need to follow [`docs/INSTALL.md`](INSTALL.md) (pipe `keys/private_key.pkcs7.pem.gpg` to the new Ubuntu box via `gpg --decrypt | ssh`). Use this document when **adding, rotating, or regenerating** keys or secrets.

---

## 1. Keypair & GPG Backup (`keys/`)

* `keys/public_key.pkcs7.pem` — Committed in Git; used on your Mac (or anywhere) to encrypt new secrets with `eyaml encrypt`.
* `keys/private_key.pkcs7.pem.gpg` — Committed in Git, encrypted to your personal GPG key (`<YOUR_GPG_FINGERPRINT>`).
* `keys/private_key.pkcs7.pem` — **Gitignored** (`*private_key*.pem` in `.gitignore`); must never be committed in plaintext.
* `keys/allowed-signers.asc` — Committed in Git; your exported GPG public key used by `homelab::autodeploy` to verify signed commits.

### Regenerating the `eyaml` PKCS7 keypair (from scratch)

```bash
cd ~/git/puppet-homelab

eyaml createkeys \
  --pkcs7-private-key=keys/private_key.pkcs7.pem \
  --pkcs7-public-key=keys/public_key.pkcs7.pem
chmod 0400 keys/private_key.pkcs7.pem

# Encrypt the private key to your personal GPG key (safe to commit)
gpg --encrypt \
  --recipient <YOUR_GPG_FINGERPRINT> \
  --output keys/private_key.pkcs7.pem.gpg \
  keys/private_key.pkcs7.pem

# Verify plaintext private key is ignored by Git
git status -s
# Expected: ONLY keys/public_key.pkcs7.pem and keys/private_key.pkcs7.pem.gpg
```

*(Note: After regenerating the keypair, every existing value in `data/secrets.eyaml` must be re-encrypted with the new public key. Always keep your personal GPG private key backed up safely outside Git.)*

### Re-exporting your GPG public key (`keys/allowed-signers.asc`)

```bash
mkdir -p keys
gpg --armor --export <YOUR_GPG_FINGERPRINT> > keys/allowed-signers.asc
```

---

## 2. Encrypting New or Rotated Values on macOS

**Important formatting rule:** Always use **`-o string`** (single-line `ENC[PKCS7,...]`), **not** `-o block`. Wrapping `ENC[PKCS7,...]` across multiple lines under a YAML folded scalar (`>` / `>-`) turns line breaks into spaces inside the Base64 payload, which breaks `eyaml` decryption. Also avoid trailing newlines in secret values (`printf '%s'` or `jq -jr`).

### Bash helper (`enc`) — keeps secrets out of shell history

```bash
cd ~/git/puppet-homelab

enc() {
  local val
  read -rsp "Secret value: " val && echo
  printf '%s' "$val" | eyaml encrypt --pkcs7-public-key=keys/public_key.pkcs7.pem --stdin -o string
  unset val
}
```

*(In `zsh`, replace `read -rsp "Secret value: " val` with `read -rs "val?Secret value: "`.)*

### Encrypting directly from the macOS clipboard (for password manager entries)

```bash
pbpaste | tr -d '\r\n' | eyaml encrypt --pkcs7-public-key=keys/public_key.pkcs7.pem --stdin -o string
```

*(Only use `tr -d '\r\n'` for single-line secrets like passwords/tokens—not multi-line SSH private keys.)*

### Editing `data/secrets.eyaml` decrypted in-place with Vim

Run the wrapper script [`scripts/edit-secrets.sh`](../scripts/edit-secrets.sh) from anywhere in the repo:

```bash
./scripts/edit-secrets.sh
```

It decrypts `keys/private_key.pkcs7.pem.gpg` into memory only (`EYAML_PRIVKEY`) and opens `data/secrets.eyaml` directly in Vim with swap, viminfo, backup, and undo files disabled (`-n -i NONE -c 'set nobackup nowritebackup noundofile'`).

* **How to edit:**
  * Existing secrets appear as `DEC(<n>)::PKCS7[plaintext]!` — edit only the text inside `[...]` and **do not change `<n>`**.
  * To add a new encrypted secret, write `DEC::PKCS7[your new secret]!` (with **no** number in parentheses, and keep the trailing `!`).
  * Save and quit (`:wq`) to re-encrypt automatically in place as single-line `ENC[PKCS7,...]`. Untouched secrets keep their original ciphertext (clean `git diff`), and `eyaml` securely overwrites and deletes its temp file on exit.
  * To abort without saving changes, quit with `:q!` (or `:cq`).
* **Notes:**
  * The decrypted `eyaml` private key stays strictly in memory (`EYAML_PRIVKEY`) and is never written to disk.
  * You may see a harmless warning `both private_key and private_key_env_var specified, using private_key_env_var` due to `eyaml`'s default flag value—it can be ignored.
  * You can also pass another `.eyaml` file path as an argument (`./scripts/edit-secrets.sh path/to/file.eyaml`).

---

## 3. Extracting or Generating Each Secret

### Hubitat Maker API Tokens (`homelab::hubitat2prom::instances.{primary,secondary}.token`)

Extract directly from a running `hubitat2prom` `/info` endpoint using `jq -jr` (`-j` omits the trailing newline):

```bash
# Primary (port 5000)
curl -s http://192.168.1.10:5000/info | jq -jr '.config.HE_TOKEN' | \
  eyaml encrypt --pkcs7-public-key=keys/public_key.pkcs7.pem --stdin -o string

# Secondary (port 5001)
curl -s http://192.168.1.10:5001/info | jq -jr '.config.HE_TOKEN' | \
  eyaml encrypt --pkcs7-public-key=keys/public_key.pkcs7.pem --stdin -o string
```

Or copy each access token from **Hubitat → Apps → Maker API** and encrypt with `enc`.

### Cloudflare Tunnel Token (`homelab::cloudflared::tunnel_token`)

* Extract from an existing `cloudflared` box: `ssh admin@192.168.1.10 'sudo systemctl cat cloudflared'`
* Or create/copy it in **Cloudflare Zero Trust → Networks → Tunnels → Configure**.
* Encrypt with `enc`.

### `hubitat2prometheus` Read-Only SSH Deploy Key (`homelab::hubitat2prom::config_deploy_key_content`)

```bash
ssh-keygen -t ed25519 -N '' -f /tmp/hubitat2prometheus_deploy_key -C "hubitat2prometheus-ro@homelab"

# 1. Add PUBLIC key to GitHub -> youruser/hubitat2prometheus -> Settings -> Deploy keys (read-only):
cat /tmp/hubitat2prometheus_deploy_key.pub

# 2. Encrypt PRIVATE key (uses -f to preserve multi-line PEM newlines):
eyaml encrypt --pkcs7-public-key=keys/public_key.pkcs7.pem -f /tmp/hubitat2prometheus_deploy_key -o string

# 3. Remove temporary files:
rm -f /tmp/hubitat2prometheus_deploy_key /tmp/hubitat2prometheus_deploy_key.pub
```

*(Note: `homelab::autodeploy::deploy_key_content` for `puppet-homelab` itself is normally left commented out and generated directly on the Ubuntu box during Phase 3/4 of [`docs/INSTALL.md`](INSTALL.md), because you need it to run the initial `git clone` before Puppet runs.)*

### Grafana Passwords (`homelab::grafana::admin_password` & `homelab::grafana::users.secondary.password`)

Grafana stores salted hashes in `/var/lib/grafana/grafana.db` and cannot export plaintext passwords:

* **`admin_password`:** Encrypt your existing Grafana `admin` password (if migrating `grafana.db`) or generate a new one (`openssl rand -base64 24`) and save it in your password manager.
* **`users.secondary.password`:** Encrypt an initial password for Secondary. Puppet only uses it on initial creation and will not overwrite it if he changes it later in Grafana.

### Grafana 12 Git Sync GitHub PAT (`homelab::grafana::git_sync_github_token`)

1. Ensure the private GitHub repo **`youruser/grafana-dashboards`** exists (initialized with `main`).
2. In GitHub → **Settings → Developer settings → Personal access tokens → Fine-grained tokens → Generate new token**:
   * **Repository access:** *Only select repositories* → `youruser/grafana-dashboards`
   * **Repository permissions:** **Contents** (*Read and write*), **Pull requests** (*Read and write*)
3. Encrypt the `github_pat_...` token with `enc`.

### Caddy `basic_auth` (`homelab::caddy::vhosts.vm.example.com.basic_auth.admin`)

Caddy expects a bcrypt hash (`$2a$14$...`), not a plaintext password:

```bash
# Generate a new bcrypt hash on a host with Caddy installed:
caddy hash-password

# Or reuse an existing hash from /etc/caddy/Caddyfile, then encrypt it:
printf '%s' '$2a$14$...' | eyaml encrypt --pkcs7-public-key=keys/public_key.pkcs7.pem --stdin -o string
```

*(Do not enable Caddy `basic_auth` on Home Assistant or Grafana, as it conflicts with their own `Authorization` headers / mobile app auth.)*

### Optional: SMTP Credentials for Update & Reboot Email Alerts (`homelab::update_alerts`)

For Gmail (requires 2-Step Verification enabled on your Google account):
1. Create an **App Password** at **Google Account → Security → 2-Step Verification → App passwords** (copy the 16-character password without spaces).
2. `smtp_host` (`smtp.gmail.com`), `smtp_port` (`587`), and `smtp_use_ssl` (`false` → STARTTLS) are already the defaults in `data/homelab.yaml` / `data/services/*.yaml`.
3. Encrypt `smtp_password` (and optionally `smtp_user`, `mail_from`, `mail_to`) with `enc` and add them to `data/secrets.eyaml`.
4. Test delivery on the Ubuntu box with:

```bash
sudo /usr/local/sbin/homelab-update-check --test
```

### Optional: HealthKit Shared Header (`homelab::caddy::vhosts.health.example.com.required_header_value`)

```bash
openssl rand -hex 24   # save into Health Auto Export iOS custom header, then encrypt with `enc`
```

### Optional: Restic Backup Credentials (`homelab::backup`)

1. **Shared repository password (`homelab::backup::password`):**
   ```bash
   openssl rand -base64 32   # save in password manager + offline backup, then encrypt with `enc`
   ```
2. **Cloudflare R2 repository URL & API token (`homelab::backup::targets.cloudflare_r2.{repository,env.AWS_ACCESS_KEY_ID,env.AWS_SECRET_ACCESS_KEY}`):**
   Create a bucket-scoped *Object Read & Write* token in **Cloudflare Account Home → Storage & databases → R2 Object Storage → Overview → API Tokens → Manage**, then encrypt the `s3:https://<ACCOUNT_ID>.r2.cloudflarestorage.com/<bucket>/homelab` URL and both keys with `enc` (or `./scripts/edit-secrets.sh`).
3. **Local LAN SFTP private key (`homelab::backup::targets.local_lan.sftp_key_content`):**
   ```bash
   ssh-keygen -t ed25519 -N '' -f /tmp/homelab_backup_sftp_key -C "homelab-backup@mini-pc"
   cat /tmp/homelab_backup_sftp_key.pub   # add to backup user's authorized_keys on destination host
   eyaml encrypt --pkcs7-public-key=keys/public_key.pkcs7.pem -f /tmp/homelab_backup_sftp_key -o string
   rm -f /tmp/homelab_backup_sftp_key /tmp/homelab_backup_sftp_key.pub
   ```

See [`BACKUPS.md`](BACKUPS.md) for the full bucket/host setup, `data/homelab.yaml` / `data/services/*.yaml` snippets, testing, and restore steps.

### Optional: External Dead-Man's-Switch Heartbeat URLs (`homelab::monitoring::heartbeat_url` & `homelab::backup::heartbeat_url`)

Create free checks at [Healthchecks.io](https://healthchecks.io) (e.g., a 5-minute check for host liveness and a 24-hour check for nightly backups), then encrypt each `https://hc-ping.com/<uuid>` ping URL into `data/secrets.eyaml` using `enc` or `./scripts/edit-secrets.sh`. Both stay disabled until set.

### Optional: AdGuard Home Web UI Password (`homelab::dns::admin_password_hash`)

Generate a bcrypt hash (`caddy hash-password` or `htpasswd -bnBC 10 "" 'password' | tr -d ':\n'`), encrypt it with `enc` or `./scripts/edit-secrets.sh`, and add it as `homelab::dns::admin_password_hash` in `data/secrets.eyaml` (uses `homelab::dns::admin_user`, default `admin`).

### Optional: Hubitat Git Exporter Write Deploy Key (`homelab::hubitat_export::deploy_key_content`)

1. Create a **private** GitHub repository (default: `youruser/hubitat-config`).
2. Generate a dedicated Ed25519 SSH keypair on your Mac, add the `.pub` key in **GitHub repo → Settings → Deploy keys → Add deploy key** with **Allow write access** checked, and encrypt the private key:
   ```bash
   ssh-keygen -t ed25519 -N '' -f /tmp/hubitat_export_deploy_key -C "homelab-hubitat-export@mini-pc"
   cat /tmp/hubitat_export_deploy_key.pub
   eyaml encrypt --pkcs7-public-key=keys/public_key.pkcs7.pem -f /tmp/hubitat_export_deploy_key -o string
   rm -f /tmp/hubitat_export_deploy_key /tmp/hubitat_export_deploy_key.pub
   ```
3. Uncomment and replace the placeholder `homelab::hubitat_export::deploy_key_content` at the bottom of `data/secrets.eyaml` (via `./scripts/edit-secrets.sh` or directly with the `ENC[PKCS7,...]` output). Each hub exports to its own branch (`primary`, `secondary`) at the repo root so you can compare hubs directly with `git diff primary..secondary`. (Hubitat Hub Login Security credentials are inherited automatically from `homelab::hubitat_hubs.<name>`.) Until this deploy key is added, `homelab-hubitat-export` still commits cleanly into `/var/lib/homelab-hubitat-export/repo` without failing.

### Optional: Nextcloud Admin Password (`homelab::nextcloud::admin_password`)

Uncomment and set `homelab::nextcloud::admin_password` at the bottom of `data/secrets.eyaml` (via `./scripts/edit-secrets.sh` or `enc`) for zero-click headless provisioning of the initial `admin` account at `https://cloud.lan.example.com`. Internal PostgreSQL and Redis passwords are generated host-locally into `/etc/homelab/nextcloud-secrets.env` (`0600`) automatically (or can be overridden with `homelab::nextcloud::db_password`), and Gmail SMTP is reused from `homelab::update_alerts`.

### Optional: Local Wildcard HTTPS via Cloudflare DNS-01 (`homelab::caddy::cloudflare_api_token`)

Enables real, publicly trusted Let's Encrypt wildcard HTTPS on `https://*.lan.example.com` (strictly LAN/VPN-only, with automatic HTTP→HTTPS redirects):

1. In the Cloudflare Dashboard → **My Profile → API Tokens → Create Token** → use template **Edit zone DNS**:
   - **Permissions:** `Zone` → `DNS` → `Edit`
   - **Zone Resources:** `Include` → `Specific zone` → `example.com`
2. Add it to `data/secrets.eyaml` via `./scripts/edit-secrets.sh`:
   ```yaml
   homelab::caddy::cloudflare_api_token: DEC::PKCS7[<your-cloudflare-dns-token>]!
   ```
3. Until this token is set, `homelab::caddy` automatically falls back to plain HTTP without failing. Once set, Certbot (`python3-certbot-dns-cloudflare`) issues the wildcard cert, installs it into `/etc/caddy/certs/lan.example.com/`, and auto-renews via `certbot.timer` + deploy hook.

---

## 4. Validating `data/secrets.eyaml` Before Committing

### Validate YAML syntax and PKCS7 envelopes (only needs Ruby, no private key)

```bash
ruby -ryaml -rbase64 -ropenssl -e '
d = YAML.load_file("data/secrets.eyaml")
walk = lambda do |obj, path|
  case obj
  when Hash then obj.each { |k, v| walk.call(v, "#{path}.#{k}") }
  when String
    next unless obj.include?("ENC[")
    m = obj.match(/\AENC\[PKCS7,([A-Za-z0-9+\/=]+)\]\z/) or raise "Invalid format at #{path}"
    OpenSSL::PKCS7.new(Base64.strict_decode64(m[1]))
    puts "OK: #{path}"
  end
end
walk.call(d, "root")
'
```

### Full decryption check (requires temporarily decrypted `keys/private_key.pkcs7.pem`)

```bash
eyaml decrypt \
  --pkcs7-public-key=keys/public_key.pkcs7.pem \
  --pkcs7-private-key=keys/private_key.pkcs7.pem \
  -f data/secrets.eyaml | less
```
