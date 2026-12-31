---
description: Repository conventions for puppet-homelab
---

# Repository Rules (`puppet-homelab`)

## Project Conventions

- **No external Puppet Forge modules:** Use Puppet 8 (OpenVox 8) core types and built-in functions only (no `puppetlabs-stdlib` types/functions; use ERB + Ruby `JSON.pretty_generate` for JSON templates).
- **Keep site-specific data out of code:** Never hardcode personal domains, IPs, usernames, MACs, or credentials in manifests, templates, scripts, tests, or public defaults; put site overrides in your private config overlay (`/opt/puppet-homelab-config/data/` or `data/site/`).
- **Keep per-service documentation in sync:** Whenever you add a new service, change service behavior, or add/rename/remove Hiera parameters in `site-modules/homelab/manifests/*.pp`, update the corresponding `docs/services/<service>.md` (and `docs/services/README.md` + `README.md` for new services) in the same change.
- **Review `README.md` and key docs on code updates:** Whenever code or defaults change (e.g., features, alert rules, dashboards, CLI subcommands, counts, or security/backup defaults), review `README.md` and any other affected documentation (`docs/*.md`) and update them so descriptions and numbers never drift.
- **Validate before finishing:** Run `./scripts/validate.sh --public-check` after editing manifests, templates, Hiera data, scripts, or docs.
- **Git hygiene:** Never commit automatically without explicit user approval, and never run `git push` unless explicitly requested.
