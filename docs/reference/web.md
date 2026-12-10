# web: options reference

<!-- Generated from the modules by `nix run .#update-reference`. Don't edit. -->

Every option under `services.firn.web`, grouped by the file that declares it, with the systemd units and commands each file makes. How to use them: [web](../web.md).

| File | Options | Units and commands |
|---|---|---|
| [options](#options) | 30 | 0 |

## options

[`modules/web/options.nix`](../../modules/web/options.nix)

### `acme`

ACME/DNS-01 settings for the TLS vhost registry.

- Type: submodule
- Default: `{ }`

### `acme.dnsCredentials`

DNS API credentials for answering DNS-01 challenges, keyed by
the env var name lego's DNS provider expects; each value is
the runtime path of a file holding the raw credential. The
acme units read each file through systemd credentials
(<VAR>_FILE) at issuance and renewal. For cloudflare: a scoped API token
maps to CLOUDFLARE_DNS_API_TOKEN, the global key to
CLOUDFLARE_API_KEY + CLOUDFLARE_EMAIL. Filled in by
services.firn.tunnelConfig when that has the provider's DNS
token. Empty = no TLS vhost may be declared on this host.

- Type: attribute set of absolute path to a runtime secret file (a string, outside the Nix store)
- Default: `{ }`
- Example:

  ```nix
  {
    CLOUDFLARE_DNS_API_TOKEN = config.age.secrets.dns-token.path;
  }
  ```

### `acme.dnsProvider`

lego DNS provider id used for ACME DNS-01 challenges (the
security.acme.certs dnsProvider value). "cloudflare" covers any
zone with DNS on Cloudflare, including the internal
"*.lan.<domain>" names (they live in the real zone's TXT space).

- Type: string
- Default: `"cloudflare"`

### `enable`

Whether to enable the shared nginx web backbone (subdomain port 80).

- Type: boolean
- Default: `false`
- Example: `true`

### `openFirewall`

Open the firewall for port 80, and 443 when any vhost has tls, so
LAN/VPN clients reach subdomain vhosts by name. Defaults to true —
the module owns the shared HTTP(S) ports.

- Type: boolean
- Default: `true`

### `rateLimit`

Request rate limits per client address.

- Type: submodule
- Default: `{ }`

### `rateLimit.connections`

Requests one client address may have open at once, per
vhost (over HTTP/2, each request counts). null = no limit.

- Type: null or (positive integer, meaning >0)
- Default: `256`

### `rateLimit.enable`

Limit how fast each client address may send requests to the
vhosts (nginx limit_req, keyed on the address `realIp` finds),
and how many it may have open at once. Requests over a limit
get 429. Clients are slowed down, never blocked: the count
forgets them as they slow down.

- Type: boolean
- Default: `true`

### `rateLimit.exempt`

Addresses (or CIDR ranges) never limited. Loopback, the private
ranges and link-local are always in it, so the LAN and services
on the host aren't counted; what you list is added (mkForce to
replace them). Through a tunnel, the address is the client's
(`realIp`); with `realIp.header` null, every tunnel request
comes from loopback and so isn't limited.

- Type: list of string
- Default:

  ```nix
  [
    "127.0.0.0/8" "::1"                                   # loopback
    "10.0.0.0/8" "172.16.0.0/12" "192.168.0.0/16" "fc00::/7" # private
    "169.254.0.0/16" "fe80::/10"                          # link-local
  ]
  ```
- Example:

  ```nix
  [
    "100.64.0.0/10"
  ]
  ```

### `rateLimit.levels`

Named limits that vhosts and paths pick from. `default`
(20r/s, burst 200) is loose enough for an app's pages and
their assets; `strict` (30r/m, burst 20) is for sign-in and
other paths worth guessing at. Both can be changed, and more
added.

- Type: attribute set of (submodule)
- Default:

  ```nix
  {
    default = { rate = "20r/s"; burst = 200; };
    strict = { rate = "30r/m"; burst = 20; };
  }
  ```

### `rateLimit.levels.<name>.burst`

Requests a client may send at once above `rate`
(a page and its assets), served without delay. The
allowance refills at `rate`.

- Type: unsigned integer, meaning >=0
- Example: `200`

### `rateLimit.levels.<name>.rate`

Sustained requests per client address, per second
(r/s) or minute (r/m).

- Type: string matching the pattern [1-9][0-9]*r/[sm]
- Example: `"20r/s"`

### `realIp`

Where nginx learns the client's address behind a tunnel.

- Type: submodule
- Default: `{ }`

### `realIp.header`

Request header holding the client's address, set by the tunnel
or proxy in front of nginx. Cloudflare's tunnel sets
CF-Connecting-IP and overwrites any value a client sends.
nginx takes the client address from it ($remote_addr, so
access logs, X-Real-IP and X-Forwarded-For to the backend)
only for requests from `trustedProxies`; anyone else's header
is ignored. null = always use the connection's address.

- Type: null or string
- Default: ``the header of `services.firn.tunnelConfig.provider`, `CF-Connecting-IP` for Cloudflare``

### `realIp.trustedProxies`

Addresses (or CIDR ranges) whose `header` is believed: where
the tunnel or proxy connects to nginx from. Loopback by
default, for a tunnel daemon on this host.

- Type: list of string
- Default:

  ```nix
  [
    "127.0.0.1"
    "::1"
  ]
  ```

### `vhosts`

Subdomain vhosts, keyed by server_name — the nginx analog of
cloudflared's ingress map. Service modules register their web UI here
(one entry: backend host + port) and this module emits the nginx
virtualHost (listen on 80, proxyPass, recommended proxy settings) and
opens the firewall. With firn dns on this host, the name is answered
with this host on the LAN, whether it's under the internal zone or
not, public or not. Set basicAuthFile for a vhost that
must be password-gated (e.g. a public-domain vhost fronting cloudflared).
Use scheme/extraLocations/extraConfig for backends that need more than a
plain HTTP root proxy (HTTPS upstreams, static assets, websockets).

- Type: attribute set of (submodule)
- Default: `{ }`

### `vhosts.<name>.basicAuthFile`

Runtime path to an htpasswd file for HTTP basic auth on this
vhost. null = no auth. nginx workers read it at request time,
so it must be readable by the nginx group (e.g. agenix
`group = "nginx"`). Generate it with e.g.
`htpasswd -cB htpasswd <user>`; it must never be in the Nix
store.

- Type: null or absolute path to a runtime secret file (a string, outside the Nix store)
- Default: `null`

### `vhosts.<name>.extraConfig`

Raw nginx config appended to the vhost's server block
(services.nginx.virtualHosts.<name>.extraConfig). Use for ad
hoc server-level directives none of the typed options cover.
Definitions from several modules are concatenated.

- Type: strings concatenated with "\n"
- Default: `""`

### `vhosts.<name>.extraLocations`

Extra nginx location blocks merged into this vhost's
`locations`, keyed by location string (e.g. "/static/",
"/ws/"). Values are location-config attrsets (proxyPass,
alias, proxyWebsockets, extraConfig, ...) — the same shape as
`services.nginx.virtualHosts.<name>.locations.<path>`. Lets an
app module add its own locations (static assets, websockets,
auth callbacks) through the registry without localweb knowing
why. The root "/" location is owned by this module and should
not be overridden here.

- Type: attribute set of (attribute set)
- Default: `{ }`

### `vhosts.<name>.host`

Backend host to proxy to (the proxyPass target host).

- Type: string
- Default: `"127.0.0.1"`

### `vhosts.<name>.port`

Backend port to proxy to (the proxyPass target port).

- Type: 16 bit unsigned integer; between 0 and 65535 (both inclusive)

### `vhosts.<name>.proxyHostHeader`

Override the Host header sent to the backend. When null, the
default $host (the incoming request hostname) is used. Set to
e.g. "localhost" for backends that validate the Host header
against their bind address and reject external hostnames —
nginx still sends X-Forwarded-Host with the original hostname
(via recommendedProxySettings) so the backend can generate
correct redirect URLs.

- Type: null or string
- Default: `null`

### `vhosts.<name>.proxyWebsockets`

Enable WebSocket proxying on the root location. Adds
proxy_set_header Upgrade and Connection upgrade headers,
overriding the recommendedProxySettings Connection "" that
would otherwise prevent WebSocket upgrades. Set to true for
apps that use WebSockets (e.g. chat, live dashboards).

- Type: boolean
- Default: `false`

### `vhosts.<name>.public`

Reachable from the internet too, under the same name. Implies
`tls`. With a Cloudflare tunnel on this host
(services.firn.tunnelConfig), the tunnel gets an ingress
entry for it, pointed at nginx over HTTPS, and
nixos-cloudflared adds the public DNS record. Without a
tunnel, exposing it is up to you (a warning says so). Put a login in front of anything
that doesn't have one (services.firn.authentik.apps).

- Type: boolean
- Default: `false`

### `vhosts.<name>.rateLimit`

Which rate limit applies to this vhost, and to which of its paths.

- Type: submodule
- Default: `{ }`

### `vhosts.<name>.rateLimit.level`

The `services.firn.web.rateLimit.levels` entry for the
whole vhost. null = no rate limit (the connection
limit still applies).

- Type: null or string
- Default: `"default"`

### `vhosts.<name>.rateLimit.paths`

Other levels for some paths, keyed by nginx location
(a prefix, or "= /exact"). Each gets a location
proxying like "/", login gate included; a key that is
also in `extraLocations` gets the limit added to that
location instead. A path's level replaces the vhost's.

- Type: attribute set of string
- Default: `{ }`
- Example:

  ```nix
  {
    "/login" = "strict";
    "= /api/token" = "strict";
  }
  ```

### `vhosts.<name>.rootExtraConfig`

Raw nginx directives added inside the root "/" location,
which this module owns. Lets another module gate or adjust
the root proxy (e.g. an auth_request subrequest) without
replacing it. Definitions from several modules are
concatenated.

- Type: strings concatenated with "\n"
- Default: `""`
- Example: `"auth_request /auth;"`

### `vhosts.<name>.scheme`

Upstream scheme for the root proxyPass. "https" fronts an
HTTPS upstream (e.g. authentik on :9443); the module then emits
`proxy_ssl_verify off` on the root location so a self-signed /
internal upstream cert is accepted. Use the `extraLocations`
escape hatch to add any per-location ssl bits for non-root
locations you add.

- Type: one of "http", "https"
- Default: `"http"`

### `vhosts.<name>.tls`

Terminate TLS with an ACME-issued certificate for this vhost's
server_name. Requires services.firn.web.acme.dnsCredentials
(the DNS API credentials for the zone) and
security.acme.acceptTerms. nginx
serves :443 ssl and the :80 vhost 301s to https; the backend
still receives plain http with X-Forwarded-Proto=https.
Apps whose prod-mode cookies are forced Secure (outline)
require this. The cert is publicly trusted (Let's Encrypt
via DNS-01), so no CA distribution is needed on clients.

- Type: boolean
- Default: `config.public`
