# tunnel: options reference

<!-- Generated from the modules by `nix run .#update-reference`. Don't edit. -->

Every option under `services.firn.tunnelConfig`, grouped by the file that declares it, with the systemd units and commands each file makes. How to use them: [tunnel](../tunnel.md).

| File | Options | Units and commands |
|---|---|---|
| [modules/tunnel](#modulestunnel) | 4 | 0 |

## modules/tunnel

[`modules/tunnel/default.nix`](../../modules/tunnel/default.nix)

### `cloudflare.dnsTokenFile`

Runtime path to a file holding a Cloudflare API token with
Zone › DNS › Edit and Zone › Zone › Read, readable by root. It
answers the DNS-01 challenges for certificates, LAN-only names
included, so it's needed without a tunnel too. null = set
services.firn.web.acme yourself.

- Type: null or absolute path to a runtime secret file (a string, outside the Nix store)
- Default: `null`
- Example: `"/run/secrets/cloudflare-dns"`

### `cloudflare.tunnel.accountIdFile`

Runtime path to a file holding the Cloudflare account ID,
readable by root. With apiTokenFile, turns the tunnel on
(services.cloudflared-tunnel). null = no tunnel.

- Type: null or absolute path to a runtime secret file (a string, outside the Nix store)
- Default: `null`
- Example: `"/run/secrets/cloudflare-account-id"`

### `cloudflare.tunnel.apiTokenFile`

Runtime path to a file holding a Cloudflare API token with
Account › Cloudflare Tunnel › Edit, Zone › DNS › Edit and
Zone › Zone › Read, readable by root. It creates the tunnel and
its public records. May be the same file as dnsTokenFile.

- Type: null or absolute path to a runtime secret file (a string, outside the Nix store)
- Default: `null`
- Example: `"/run/secrets/cloudflare-tunnel"`

### `provider`

Who answers for this host's names on the internet: holds the DNS
zone certificates are proven in, and carries public vhosts through
its tunnel. One at a time; its settings are under its name. Nothing
happens until credentials are set there.

- Type: value "cloudflare" (singular enum)
- Default: `"cloudflare"`
