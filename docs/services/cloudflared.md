# Cloudflare Tunnel (On-Demand Remote Access)

Runs `cloudflared` as a systemd service forwarding outbound-only encrypted tunnel traffic to local Caddy (`127.0.0.1:80`) with zero open router ports. Automatically stopped, disabled, and stripped of its token file whenever `homelab::remote_access` is `false`.

## Quick Reference

- **Puppet class(es):** [`homelab::cloudflared`](../../site-modules/homelab/manifests/cloudflared.pp)
- **Default Hiera file(s):** [`data/services/cloudflared.yaml`](../../data/services/cloudflared.yaml)
- **Enabled by default:** Controlled by `homelab::remote_access` (`false`)
- **External project page(s):** [Cloudflare Tunnel Documentation](https://developers.cloudflare.com/cloudflare-one/connections/connect-networks/)

## Main Configuration Options

- **`homelab::remote_access`:** Top-level travel switch (`false` = stopped/disabled, `true` = running).
- **`homelab::cloudflared::tunnel_token`:** Cloudflare Zero Trust Tunnel token stored encrypted in `secrets.eyaml`.

### Example Site Override

```yaml
# In data/homelab.yaml:
homelab::remote_access: true
# In data/secrets.eyaml:
# homelab::cloudflared::tunnel_token: ENC[PKCS7,...]
```

## All Configuration Options

| Hiera Key | Puppet Type | Default | Description |
| :--- | :--- | :--- | :--- |
| `homelab::cloudflared::tunnel_token` | `Optional[String[1]]` | `undef` | Cloudflare Tunnel connector token (encrypted in `secrets.eyaml`). |

## Related Documentation

[`../REMOTE_ACCESS.md`](../REMOTE_ACCESS.md) · [`caddy.md`](caddy.md)
