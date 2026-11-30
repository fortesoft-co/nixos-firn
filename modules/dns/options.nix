{
  config,
  lib,
  ...
}:
with lib;
let
  cfg = config.services.firn.dns;
  # "9.9.9.9#dns.quad9.net" (systemd-resolved's form) → the address.
  address = s: head (splitString "#" s);
  isSelf = a: hasPrefix "127." a || a == "::1" || a == cfg.address;
in
{
  options.services.firn.dns = {
    enable = mkEnableOption "local DNS server (dnsmasq) with a split-horizon zone";

    domain = mkOption {
      type = types.str;
      default = "example.com";
      description = ''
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
      '';
    };

    label = mkOption {
      type = types.str;
      default = "lan";
      description = ''
        Subdomain label prepended to services.firn.dns.domain to form the internal
        zone, e.g. "lan" + "example.com" → "lan.example.com". The label is just
        a namespacing choice under a domain you own, so it has no reservation
        risk; common picks are "lan", "int", "svc", "home".
      '';
    };

    # Computed (read-only) — the zone dnsmasq serves and that service vhosts
    # use as their server_name base (e.g. "hermes.${internalDomain}").
    internalDomain = mkOption {
      type = types.str;
      readOnly = true;
      description = "The internal zone = \"\${label}.\${domain}\". Read-only.";
    };

    address = mkOption {
      type = types.str;
      default = "127.0.0.1";
      example = "192.168.1.10";
      description = ''
        IPv4 address that "*.\${internalDomain}" and "\${internalDomain}" resolve
        to via a dnsmasq wildcard record. Typically the host's LAN IP, so LAN
        clients reach this host's services by name. Defaults to loopback — set
        explicitly for a homelab.
      '';
    };

    upstreamServers = mkOption {
      type = types.listOf types.str;
      default = filter (a: !isSelf a) (map address config.networking.nameservers);
      defaultText = literalMD "`networking.nameservers`, without this host itself";
      example = [ "192.168.1.1" "9.9.9.9" ];
      description = ''
        Resolvers dnsmasq forwards everything else to: the ones this host
        uses, by default. They have to be known from config: a host that
        takes its DNS servers over DHCP is told to ask itself once the
        network hands out this host, so an empty list is refused.
      '';
    };

    extraRecords = mkOption {
      type = types.attrsOf types.str;
      default = { };
      example = literalExpression ''
        {
          "workstation.lan.example.com" = "192.168.0.170";
          "printer.lan.example.com" = "192.168.0.50";
        }
      '';
      description = ''
        Extra A records, mapping a fully-qualified name → IPv4. Useful for
        naming other hosts on the LAN. Every vhost of firn web is added
        here, with `address`. Each name, exactly, is answered only here:
        its other record types (AAAA, HTTPS, …) come back empty rather than
        from public DNS. Names under it are resolved as usual. Readable
        with dns off too, as the records to give another DNS server.
      '';
    };

    useAsHostResolver = mkOption {
      type = types.bool;
      default = false;
      description = ''
        Point this host's own resolver at dnsmasq (127.0.0.1, with mkForce),
        so it resolves anything under the internal zone; if dnsmasq is down,
        the host resolves nothing. Needs upstreamServers. Off, the host
        keeps its own DNS servers and finds its services' names, and
        extraRecords, in /etc/hosts.
      '';
    };

    openFirewall = mkOption {
      type = types.bool;
      default = true;
      description = ''
        Open the firewall for DNS (53 tcp+udp) to allowedNetworks. Off, who
        reaches it is up to your own rules. With no firewall on the host,
        dnsmasq answers only clients on its own subnets.
      '';
    };

    allowedNetworks = mkOption {
      type = types.listOf types.str;
      default = [
        "10.0.0.0/8"
        "172.16.0.0/12"
        "192.168.0.0/16"
        "169.254.0.0/16"
        "100.64.0.0/10"
        "fc00::/7"
        "fe80::/10"
      ];
      description = ''
        Networks that may query this host: private ranges, and the one VPNs
        such as Tailscale use. A resolver open to the internet gets used for
        attacks on others. Add your LAN's prefix if it uses public
        addresses.
      '';
    };
  };

}