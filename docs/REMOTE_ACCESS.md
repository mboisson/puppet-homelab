# Remote Access, Caddy & Cloudflare Tunnel

Managed by [`homelab::caddy`](../site-modules/homelab/manifests/caddy.pp) and [`homelab::cloudflared`](../site-modules/homelab/manifests/cloudflared.pp).

---

## 1. Travel Switch (`homelab::remote_access`)

External access from outside your home network is **disabled by default** (`homelab::remote_access: false` in [`data/homelab.yaml` / `data/services/*.yaml`](../data/homelab.yaml)):

### At Home (`homelab::remote_access: false`)
* **`cloudflared` is stopped and disabled** (and `/etc/cloudflared/tunnel.env` is removed), and public `*.example.com` vhosts are omitted from Caddy—so nothing is reachable from outside your home network.
* **Caddy stays up on LAN port `80`** (`homelab::caddy::local_access: true`) to serve your local split-DNS `*.home.arpa` URLs (`http://ha.home.arpa`, `http://grafana.home.arpa`, etc.; see [`DNS.md`](DNS.md)). *(Set `homelab::caddy::local_access: false` if you want Caddy stopped at home too.)*
* Grafana omits `GF_SERVER_ROOT_URL` (also omitted when `git_sync_enabled: true` so Grafana Git Sync stays in outbound polling mode rather than attempting GitHub webhook registration behind Cloudflare Access), allowing both `http://grafana.home.arpa` and `http://<mini-pc-ip>:3000` to work without redirecting to `grafana.example.com`.
* All local LAN services remain up normally: Home Assistant instances (e.g., `:8123`, `:9000`, ...), Grafana (`:3000`), VictoriaMetrics (`:8428`), AdGuard Home (`:53` & `:3080`), HealthKit (`:5353`), and all configured `hubitat2prom` scrapers (e.g., `:5000`, `:5001`, ...).

### When Traveling (`homelab::remote_access: true`)
* Change `homelab::remote_access: true` in [`data/homelab.yaml` / `data/services/*.yaml`](../data/homelab.yaml) (via a local GPG-signed commit or directly in the GitHub web UI / mobile app).
* [`homelab::autodeploy`](AUTODEPLOY.md) picks up the change within 5 minutes (or run `sudo ./scripts/apply.sh` directly).
* `caddy` and `cloudflared` start automatically, exposing `*.example.com` via your Cloudflare Tunnel. Flip back to `false` when you return home.

---

## 2. Cloudflare Tunnel Setup (`*.example.com`)

Caddy listens on `http://127.0.0.1:80` (`auto_https off`) and routes based on the `Host` header forwarded by `cloudflared` (Cloudflare terminates TLS):

1. In **Cloudflare Zero Trust → Networks → Tunnels**, create a tunnel (e.g., `homelab`) and store its **Tunnel Token** encrypted in [`data/secrets.eyaml`](../examples/site-config/data/secrets.eyaml.example) as `homelab::cloudflared::tunnel_token` (see [`SECRETS.md`](SECRETS.md)).
2. Under **Public Hostname**, map each hostname to **`HTTP`** → **`127.0.0.1:80`**:
   * `home.example.com` → `http://127.0.0.1:80` *(travel-mode Startpage Portal; auto-switches links to `*.example.com` and hides LAN-only cards)*
   * `routeur.example.com` → `http://127.0.0.1:80`
   * `hubitat.example.com` → `http://127.0.0.1:80`
   * `grafana.example.com` → `http://127.0.0.1:80`
   * `ha.example.com` → `http://127.0.0.1:80`
   * `ha-secondary.example.com` → `http://127.0.0.1:80`
   * `vm.example.com` → `http://127.0.0.1:80`
   * `health.example.com` → `http://127.0.0.1:80`
   * *(Optional: `dns.example.com` → `http://127.0.0.1:80` only if `homelab::dns::remote_enabled: true`; AdGuard Home is LAN/VPN-only by default)*
   *(Alternatively, configure a single wildcard hostname `*.example.com` → `http://127.0.0.1:80`.)*

---

## 3. Authentication & Proxy Protection

* **Caddy `basic_auth`:** Enabled on `vm.example.com` in [`data/secrets.eyaml`](../examples/site-config/data/secrets.eyaml.example) and automatically reused on `home.example.com` via `homelab::portal::inherit_basic_auth_from` (override with `homelab::portal::basic_auth`, or set `inherit_basic_auth_from: ~` to rely solely on Cloudflare Access). Do **not** enable Caddy `basic_auth` on Home Assistant or Grafana—it conflicts with their own `Authorization` headers and mobile apps.
* **Cloudflare Access (recommended):** Put Cloudflare Access (Zero Trust authentication) in front of `home.example.com`, `router.example.com`, `hubitat.example.com`, and `vm.example.com`. Same-origin `/api/vm/query` and `/api/alerts` requests from `home.example.com` automatically carry your Cloudflare Access session cookie.
* **HealthKit endpoint (`health.example.com`):** Since the iOS *Health Auto Export* app pushes in the background, either use a Cloudflare Access Service Token **or** enable `required_header_name` / `required_header_value` in [`data/secrets.eyaml`](../examples/site-config/data/secrets.eyaml.example) and add the same custom HTTP header in the iOS app.
