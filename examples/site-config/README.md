# Example Site Configuration

This directory is a complete, sanitized starter template for your private homelab configuration. Every key in [../../data/homelab.yaml](../../data/homelab.yaml) and `../../data/services/*.yaml` has safe defaults; your site config only needs to define your host identity, feature toggles, per-service overrides, and encrypted secrets.

## Two Supported Deployment Workflows

`hiera.yaml` layers configuration in strict precedence order:

1. **External private config repo (recommended for public-code + private-config GitOps):**
   Keep this public repository clean at `/opt/puppet-homelab` and store your personal config in a separate private Git repository cloned to `/opt/puppet-homelab-config`:
   ```text
   /opt/puppet-homelab-config/
   ├── data/
   │   ├── homelab.yaml          # Host identity, admin users & feature toggles
   │   ├── secrets.eyaml         # PKCS7-encrypted credentials (hiera-eyaml)
   │   ├── nodes/<fqdn>.yaml     # Optional per-host overrides
   │   └── services/             # One or more *.yaml files (all loaded automatically)
   │       ├── caddy.yaml
   │       ├── grafana.yaml
   │       └── ...
   └── keys/
       ├── public_key.pkcs7.pem  # eyaml public key (safe to commit)
       └── allowed-signers.asc   # Your GPG public key(s) for config repo verification (isolated from upstream code key)
   ```
   > Never commit `private_key.pkcs7.pem` to Git — copy it only to `/etc/puppetlabs/puppet/eyaml/private_key.pkcs7.pem` (`0600 root:root`) and your password manager.

2. **Single-repo private fork (`data/site/`):**
   Copy `examples/site-config/data/` into `data/site/` inside your private fork and place your `public_key.pkcs7.pem` and `allowed-signers.asc` in `keys/`.

## Quickstart

1. **Copy the starter files** into your private config repo (or `data/site/`):
   ```bash
   mkdir -p /path/to/puppet-homelab-config/data/services /path/to/puppet-homelab-config/keys
   cp examples/site-config/data/homelab.yaml /path/to/puppet-homelab-config/data/homelab.yaml
   cp examples/site-config/data/services/example.yaml /path/to/puppet-homelab-config/data/services/site.yaml
   cp examples/site-config/data/secrets.eyaml.example /path/to/puppet-homelab-config/data/secrets.eyaml
   ```

2. **Generate `hiera-eyaml` encryption keys** (once):
   ```bash
   eyaml createkeys \
     --pkcs7-public-key=/path/to/puppet-homelab-config/keys/public_key.pkcs7.pem \
     --pkcs7-private-key=/path/to/secure-backup/private_key.pkcs7.pem
   ```

3. **Customize your config & encrypt secrets:**
   - Edit `data/homelab.yaml` (domain, timezone, admin SSH key, and feature toggles).
   - Edit `data/services/*.yaml` (split into per-service files as it grows).
   - Encrypt credentials in `data/secrets.eyaml`:
     ```bash
     ./scripts/edit-secrets.sh --config-dir /path/to/puppet-homelab-config
     ```

4. **Validate locally before deploying:**
   ```bash
   ./scripts/validate.sh --config-dir /path/to/puppet-homelab-config
   ```

5. **Dry-run and apply on your Ubuntu host:**
   ```bash
   sudo ./scripts/apply.sh --config-dir /opt/puppet-homelab-config --noop
   sudo ./scripts/apply.sh --config-dir /opt/puppet-homelab-config
   ```

See [../../README.md](../../README.md) and [../../docs/INSTALL.md](../../docs/INSTALL.md) for the full bare-metal installation and GitOps setup walkthrough.
