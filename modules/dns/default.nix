# Local DNS (dnsmasq) — split-horizon zone for *.<internalDomain> → host IP.
#
# Serves a wildcard A record so every vhost server_name under the internal
# zone resolves to this host without per-service DNS records — the standard
# building block for subdomain-based access to local web services. Non-local
# queries are forwarded to upstreamServers. Only local networks may ask. The
# host keeps its own resolvers and finds its names in /etc/hosts;
# useAsHostResolver points it at dnsmasq instead.
#
# For LAN clients to use this resolver, the network's DHCP DNS must point at
# this host — that step is environment-specific (router/gateway config) and
# belongs in the host config, not this module.
{
  config,
  lib,
  pkgs,
  options,
  ...
}:
with lib;
let
  cfg = config.services.firn.dns;

  # Single names the internal zone doesn't already cover.
  outsideZone = filter (
    name: name != cfg.internalDomain && !hasSuffix ".${cfg.internalDomain}" name
  ) (attrNames cfg.extraRecords);
in
{
  imports = [ ./options.nix ];

  config = mkMerge [
    # Computed read-only value, set unconditionally so other modules and the
    # host can reference config.services.firn.dns.internalDomain even when disabled.
    { services.firn.dns.internalDomain = "${cfg.label}.${cfg.domain}"; }

    (mkIf cfg.enable {
      services.dnsmasq = {
        enable = true;
        # networking.nameservers stays as the host has it.
        resolveLocalQueries = false;
        settings = {
          # Hygiene: don't forward bare hostnames or RFC1918 reverse lookups.
          domain-needed = true;
          bogus-priv = true;

          # Only the `server=` lines below, not /etc/resolv.conf; and this
          # host's /etc/hosts is its own (loopback names, see below).
          no-resolv = true;
          no-hosts = true;

          # Every name answered here is local: queries for it are never
          # forwarded, so record types not set here (AAAA, HTTPS, MX, …) get
          # an empty answer instead of the public zone's. A public name kept
          # on the LAN would otherwise mix its local A record with the
          # public AAAA and HTTPS records (a CDN's IPv6 addresses, ECH and
          # HTTP/3 hints) and send browsers elsewhere.
          local = map (name: "/${name}/") ([ cfg.internalDomain ] ++ outsideZone);

          # Wildcard: *.internalDomain AND internalDomain → address.
          address = [ "/${cfg.internalDomain}/${cfg.address}" ];

          # Single names, exactly.
          host-record = mapAttrsToList (name: ip: "${name},${ip}") cfg.extraRecords;

          # Upstream, for everything else: the names under a single name
          # included (`local` would take them too), so a record for
          # example.com doesn't hide mail.example.com.
          server = cfg.upstreamServers ++ map (name: "/*.${name}/#") outsideZone;
        }
        # systemd-resolved holds 127.0.0.53:53.
        // optionalAttrs config.services.resolved.enable { bind-dynamic = true; }
        # Nothing filters who asks: own subnets only.
        // optionalAttrs (!config.networking.firewall.enable) { local-service = true; };
      };

      networking = mkMerge [
        (mkIf cfg.useAsHostResolver { nameservers = mkForce [ "127.0.0.1" ]; })

        # This host's own lookups don't depend on dnsmasq. Not before
        # localhost and the host's name, which stay the canonical ones.
        (mkIf (!cfg.useAsHostResolver) {
          hosts = mapAttrs (_: names: mkAfter names) (
            groupBy (name: cfg.extraRecords.${name}) (attrNames cfg.extraRecords)
          );
        })

        (mkIf cfg.openFirewall {
          firewall =
            if config.networking.nftables.enable then
              {
                extraInputRules = concatMapStrings (
                  net: "${if hasInfix ":" net then "ip6" else "ip"} saddr ${net} meta l4proto { tcp, udp } th dport 53 accept\n"
                ) cfg.allowedNetworks;
              }
            else
              {
                extraCommands = concatMapStrings (
                  net:
                  concatMapStrings (
                    proto:
                    "${if hasInfix ":" net then "ip6tables" else "iptables"} -A nixos-fw -p ${proto} -s ${net} --dport 53 -j nixos-fw-accept\n"
                  ) [ "tcp" "udp" ]
                ) (filter (net: !hasInfix ":" net || config.networking.enableIPv6) cfg.allowedNetworks);
              };
        })
      ];

      assertions = [
        {
          assertion = cfg.upstreamServers != [ ];
          message = "services.firn.dns has no upstream DNS servers to forward to. Set networking.nameservers (this host's own DNS servers), or services.firn.dns.upstreamServers.";
        }
      ];
    })
  ];
}