# dns: options reference

<!-- Generated from the modules by `nix run .#update-reference`. Don't edit. -->

Every option under `services.firn.dns`, grouped by the file that declares it, with the systemd units and commands each file makes. How to use them: [dns](../dns.md).

| File | Options | Units and commands |
|---|---|---|
| [options](#options) | 10 | 0 |

## options

[`modules/dns/options.nix`](../../modules/dns/options.nix)

### `address`

IPv4 address that `*.<internalDomain>` and `<internalDomain>` resolve
to via a dnsmasq wildcard record. Typically the host's LAN IP, so LAN
clients reach this host's services by name. Defaults to loopback — set
explicitly for a homelab.

- Type: string
- Default: `"127.0.0.1"`
- Example: `"192.168.1.10"`

### `allowedNetworks`

Networks that may query this host: private ranges, and the one VPNs
such as Tailscale use. A resolver open to the internet gets used for
attacks on others. Add your LAN's prefix if it uses public
addresses.

- Type: list of string
- Default:

  ```nix
  [
    "10.0.0.0/8"
    "172.16.0.0/12"
    "192.168.0.0/16"
    "169.254.0.0/16"
    "100.64.0.0/10"
    "fc00::/7"
    "fe80::/10"
  ]
  ```

### `domain`

The real (publicly-owned) apex domain to host a split-horizon zone
under. The internal zone served by dnsmasq is "<label>.<domain>" (see
services.firn.dns.label). Use a domain you own so the internal zone is
future-proof — a name like "<service>.<label>.<domain>" can be dual-homed
(internal via dnsmasq, public via a tunnel) without renaming.

The default "example.com" is the RFC 2606 documentation placeholder — set
it to a domain you actually own. Do NOT use a made-up TLD (ICANN may
delegate it later) or ".local" (reserved for mDNS — macOS and
systemd-resolved route ".local" to mDNS first, making unicast subdomains
flaky).

- Type: string
- Default: `"example.com"`

### `enable`

Whether to enable local DNS server (dnsmasq) with a split-horizon zone.

- Type: boolean
- Default: `false`
- Example: `true`

### `extraRecords`

Extra A records, mapping a fully-qualified name → IPv4. Useful for
naming other hosts on the LAN. Every vhost of firn web is added
here, with `address`. Each name, exactly, is answered only here:
its other record types (AAAA, HTTPS, …) come back empty rather than
from public DNS. Names under it are resolved as usual. Readable
with dns off too, as the records to give another DNS server.

- Type: attribute set of string
- Default: `{ }`
- Example:

  ```nix
  {
    "workstation.lan.example.com" = "192.168.0.170";
    "printer.lan.example.com" = "192.168.0.50";
  }
  ```

### `internalDomain`

The internal zone = "${label}.${domain}". Read-only.

- Type: string
- Read-only

### `label`

Subdomain label prepended to services.firn.dns.domain to form the internal
zone, e.g. "lan" + "example.com" → "lan.example.com". The label is just
a namespacing choice under a domain you own, so it has no reservation
risk; common picks are "lan", "int", "svc", "home".

- Type: string
- Default: `"lan"`

### `openFirewall`

Open the firewall for DNS (53 tcp+udp) to allowedNetworks. Off, who
reaches it is up to your own rules. With no firewall on the host,
dnsmasq answers only clients on its own subnets.

- Type: boolean
- Default: `true`

### `upstreamServers`

Resolvers dnsmasq forwards everything else to: the ones this host
uses, by default. They have to be known from config: a host that
takes its DNS servers over DHCP is told to ask itself once the
network hands out this host, so an empty list is refused.

- Type: list of string
- Default: ```networking.nameservers`, without this host itself``
- Example:

  ```nix
  [
    "192.168.1.1"
    "9.9.9.9"
  ]
  ```

### `useAsHostResolver`

Point this host's own resolver at dnsmasq (127.0.0.1, with mkForce),
so it resolves anything under the internal zone; if dnsmasq is down,
the host resolves nothing. Needs upstreamServers. Off, the host
keeps its own DNS servers and finds its services' names, and
extraRecords, in /etc/hosts.

- Type: boolean
- Default: `false`
