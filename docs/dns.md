# dns

`nixosModules.dns` · options under `services.firn.dns`

A dnsmasq resolver for your LAN. It answers an internal zone under a domain
you own (`lan.example.com` for `example.com`) with this host's address,
wildcard included, every name you register with [web](web.md) wherever it
is, and forwards everything else upstream.

```nix
services.firn.dns = {
  enable = true;
  domain = "example.com";            # a domain you own
  address = "192.168.1.10";          # this host on the LAN
};

networking.nameservers = [ "192.168.1.1" "9.9.9.9" ]; # this host's own DNS
```

Then point your network at it: set this host as the DNS server your router
hands out over DHCP. That step lives on the router, not in NixOS.

Set the host's own DNS servers in config, as above, rather than taking them
over DHCP: once the router hands out this host, it would be told to ask
itself. With none set, the build stops.

## Why a domain you own

The internal zone is `<label>.<domain>`. Using a real domain, rather than a
made-up TLD or `.local`, keeps two doors open:

- **Real certificates for LAN names.** [web](web.md) gets publicly trusted
  certificates for `*.lan.example.com` through DNS-01, with no private CA
  to install on every device.
- **One name inside and out.** `git.example.com` is answered here on the
  LAN whether or not it's public, so making it public later renames
  nothing.

Avoid `.local`: macOS and systemd-resolved send it to mDNS first, and
unicast names under it resolve unreliably.

## Local answers for other names

`extraRecords` adds A records, for other hosts on the LAN. Every
[web](web.md) vhost is added for you.

```nix
services.firn.dns.extraRecords = {
  "printer.lan.example.com" = "192.168.1.50";
};
```

A name answered here is answered *only* here: its other record types (AAAA,
HTTPS, MX) come back empty instead of from the public zone. That is on
purpose. A public name kept on the LAN would otherwise mix the local A
record with the public IPv6 and HTTPS records and send browsers elsewhere.
The names under it are not affected: with a vhost for `example.com`,
`mail.example.com` still resolves as usual.

## Who may ask

Only `allowedNetworks`: private addresses, and the range VPNs such as
Tailscale use. A DNS server that answers the whole internet gets used to
attack others. If your LAN uses public addresses (IPv6 prefixes included),
add its prefix. This is done in the host's firewall; on a host without one,
dnsmasq answers only its own subnets.

## This host

The host keeps its own DNS servers, so it resolves names while dnsmasq is
down. It finds its vhosts and `extraRecords` in `/etc/hosts`; names that are
only covered by the zone's wildcard aren't there. `useAsHostResolver` points
it at dnsmasq instead.

## Another DNS server

- **Forward to this one.** Keep dns on, and have yours forward
  `lan.example.com` (and any other name you serve) to this host.
- **Copy the records.** Leave dns off, set `domain` and `address`, and read
  the list from `config.services.firn.dns.extraRecords`.

## With the other modules

- **web and directory and authentik** derive their default names from
  `internalDomain`: `ldap.lan.example.com`, `auth.lan.example.com`.

## Options

| Option | Default | |
|---|---|---|
| `enable` | `false` | Run dnsmasq with the internal zone. |
| `domain` | `"example.com"` | Your apex domain. The default is a documentation placeholder; set it. |
| `label` | `"lan"` | Label before the domain: the zone is `<label>.<domain>`. |
| `internalDomain` | read-only | `<label>.<domain>`, for other modules and your config. Set even when dns is off. |
| `address` | `"127.0.0.1"` | IPv4 the zone and every name under it resolve to: this host's LAN address. |
| `upstreamServers` | `networking.nameservers` | Resolvers for everything else. |
| `extraRecords` | every vhost | Full name → IPv4. Each name, exactly, is answered only here. |
| `useAsHostResolver` | `false` | Point this host's own resolver at dnsmasq. Needs `upstreamServers`. |
| `openFirewall` | `true` | Open port 53 (TCP and UDP) to `allowedNetworks`. |
| `allowedNetworks` | private ranges | Networks that may query. |
