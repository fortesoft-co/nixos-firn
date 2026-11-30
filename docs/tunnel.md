# tunnel

Part of [web](web.md) and [authentik](authentik.md) · options under
`services.firn.tunnelConfig`

The provider behind your domain, and its credentials: it proves names are
yours for certificates, and carries public sites to this host without open
ports. Cloudflare, for now.

```nix
services.firn.tunnelConfig.cloudflare = {
  dnsTokenFile = "/run/secrets/cloudflare-dns";
  # For public sites:
  tunnel = {
    accountIdFile = "/run/secrets/cloudflare-account-id";
    apiTokenFile = "/run/secrets/cloudflare-tunnel";
  };
};
```

- **`dnsTokenFile`** is for certificates: a token with *Zone › DNS › Edit*
  and *Zone › Zone › Read*. LAN-only sites need it too, with no tunnel.
- **`tunnel`** is for [public sites](web.md#public-sites). Its token also
  needs *Account › Cloudflare Tunnel › Edit*. Setting it turns on
  [nixos-cloudflared](https://github.com/fortesoft-co/nixos-cloudflared),
  which comes with `nixosModules.default`.

Both may be the same file.

These are defaults for the settings underneath, which win when you set them:
[`services.firn.web.acme`](web.md#certificates), for a DNS provider with no
namespace here, and `services.cloudflared-tunnel`, for the tunnel's name and
state.

## Options

| Option | Default | |
|---|---|---|
| `provider` | `"cloudflare"` | The active provider; its settings are under its name. |
| `cloudflare.dnsTokenFile` | `null` | API token for certificates. |
| `cloudflare.tunnel.accountIdFile` | `null` | Account ID. |
| `cloudflare.tunnel.apiTokenFile` | `null` | API token for the tunnel and its public records. |
