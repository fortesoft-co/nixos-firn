# services.firn.dns: names under the internal zone and single names
# elsewhere, exactly; who may ask (a LAN and a VPN range, not a public
# address), with iptables, with nftables beside systemd-resolved, and with
# no firewall; the host's own lookups, with dnsmasq down too; upstreams
# taken from networking.nameservers. And services.firn.tunnelConfig's
# defaults and refusals (evaluation).
{ pkgs, self }:
let
  inherit (pkgs) lib;

  # vlan 1 is the LAN (192.168.1.0/24); vlan 2 is the internet
  # (203.0.113.0/24), with a VPN-range address on it too.
  gateway =
    { outside, extra }:
    { config, ... }:
    {
      imports = [
        self.nixosModules.dns
        self.nixosModules.web
        extra
      ];
      virtualisation.vlans = [ 1 2 ];
      networking.interfaces.eth2.ipv4.addresses = lib.mkForce [
        { address = "203.0.113.${toString outside}"; prefixLength = 24; }
        { address = "100.64.0.${toString outside}"; prefixLength = 24; }
      ];
      networking.nameservers = [ "192.168.1.1" ];
      services.firn.dns = {
        enable = true;
        domain = "example.com";
        address = config.networking.primaryIPAddress;
        extraRecords."printer.lan.example.com" = "192.168.1.50";
      };
      services.firn.web = {
        enable = true;
        # Not public, and not under the internal zone.
        vhosts."git.example.com".port = 8000;
        # The apex: the names under it are somebody else's business.
        vhosts."example.com".port = 8000;
        vhosts."wiki.lan.example.com".port = 8000;
        vhosts."_".port = 8000;
        vhosts."192.168.1.77".port = 8000;
      };
      environment.systemPackages = [ pkgs.dnsutils ];
    };

  evalTunnel =
    modules:
    (import "${pkgs.path}/nixos/lib/eval-config.nix" {
      system = pkgs.stdenv.hostPlatform.system;
      inherit modules;
    }).config;
  failed = c: map (a: a.message) (lib.filter (a: !a.assertion) c.assertions);
  mentions = s: c: lib.any (lib.hasInfix s) (failed c);

  base = {
    services.firn.web = {
      enable = true;
      vhosts."app.example.com" = {
        port = 8000;
        public = true;
      };
    };
  };
  cloudflare = {
    dnsTokenFile = "/run/secrets/dns";
    tunnel = {
      accountIdFile = "/run/secrets/account";
      apiTokenFile = "/run/secrets/tunnel";
    };
  };
  full = evalTunnel [
    self.nixosModules.default
    base
    { services.firn.tunnelConfig = { inherit cloudflare; }; }
  ];
  half = evalTunnel [
    self.nixosModules.default
    base
    { services.firn.tunnelConfig.cloudflare.tunnel.apiTokenFile = "/run/secrets/tunnel"; }
  ];
  alone = evalTunnel [
    self.nixosModules.web
    base
    { services.firn.tunnelConfig = { inherit cloudflare; }; }
  ];
  none = evalTunnel [
    self.nixosModules.default
    base
  ];
  own = evalTunnel [
    self.nixosModules.default
    base
    {
      services.firn.tunnelConfig = { inherit cloudflare; };
      services.firn.web.acme = {
        dnsProvider = "rfc2136";
        dnsCredentials.RFC2136_TSIG_SECRET = "/run/secrets/tsig";
      };
    }
  ];
  noUpstream = evalTunnel [
    self.nixosModules.dns
    {
      services.firn.dns = {
        enable = true;
        address = "192.168.1.10";
      };
      # Itself only.
      networking.nameservers = [ "127.0.0.1" "192.168.1.10" ];
    }
  ];
in
assert full.services.cloudflared-tunnel.enable;
assert full.services.cloudflared-tunnel.accountIdFile == "/run/secrets/account";
assert full.services.cloudflared-tunnel.apiTokenFile == "/run/secrets/tunnel";
assert full.services.firn.web.acme.dnsProvider == "cloudflare";
assert full.services.firn.web.acme.dnsCredentials == { CLOUDFLARE_DNS_API_TOKEN = "/run/secrets/dns"; };
assert full.services.firn.web.realIp.header == "CF-Connecting-IP";
assert !(mentions "services.firn" full);
assert mentions "needs both accountIdFile and apiTokenFile" half;
assert mentions "needs nixos-cloudflared" alone;
assert !none.services.cloudflared-tunnel.enable;
assert mentions "tunnelConfig.cloudflare.dnsTokenFile" none;
# The options underneath win, whole.
assert own.services.firn.web.acme.dnsProvider == "rfc2136";
assert own.services.firn.web.acme.dnsCredentials == { RFC2136_TSIG_SECRET = "/run/secrets/tsig"; };
assert mentions "no upstream DNS servers" noUpstream;
pkgs.testers.runNixOSTest {
  name = "firn-dns";

  # Numbered in this order on the LAN: 192.168.1.1, .2, …
  nodes.aupstream =
    { ... }:
    {
      # The network's resolver: answers everything, differently.
      services.dnsmasq = {
        enable = true;
        resolveLocalQueries = false;
        settings = {
          no-resolv = true;
          address = "/#/198.51.100.1";
        };
      };
      networking.firewall.allowedUDPPorts = [ 53 ];
    };

  nodes.client =
    { pkgs, ... }:
    {
      virtualisation.vlans = [ 1 2 ];
      networking.interfaces.eth2.ipv4.addresses = lib.mkForce [
        { address = "203.0.113.200"; prefixLength = 24; }
        { address = "100.64.0.200"; prefixLength = 24; }
      ];
      environment.systemPackages = [ pkgs.dnsutils ];
    };

  nodes.gwiptables = gateway {
    outside = 10;
    extra = { };
  };
  nodes.gwnftables = gateway {
    outside = 11;
    extra = {
      networking.nftables.enable = true;
      services.resolved.enable = true;
    };
  };
  nodes.gwopen = gateway {
    outside = 12;
    extra.networking.firewall.enable = false;
  };

  testScript =
    { nodes, ... }:
    ''
      start_all()
      aupstream.wait_for_unit("dnsmasq.service")
      client.wait_for_unit("multi-user.target")
      client.wait_for_unit("network.target")

      gateways = [
          (gwiptables, "${nodes.gwiptables.networking.primaryIPAddress}", 10),
          (gwnftables, "${nodes.gwnftables.networking.primaryIPAddress}", 11),
          (gwopen, "${nodes.gwopen.networking.primaryIPAddress}", 12),
      ]

      assert "${nodes.aupstream.networking.primaryIPAddress}" == "192.168.1.1"

      def ask(server, name, rtype="A", opts=""):
          return client.succeed(f"dig +short +tries=2 +time=2 {opts} @{server} {name} {rtype}").strip()

      for gw, ip, n in gateways:
          gw.wait_for_unit("dnsmasq.service")
          gw.wait_for_unit("multi-user.target")

          with subtest(f"{gw.name}: our names, public or not, under the zone or not"):
              for name in ["git.example.com", "example.com", "wiki.lan.example.com",
                           "anything.lan.example.com", "lan.example.com"]:
                  assert ask(ip, name) == ip, (name, ask(ip, name))
              assert ask(ip, "printer.lan.example.com") == "192.168.1.50"
              for rtype in ["AAAA", "HTTPS", "MX"]:
                  for name in ["git.example.com", "example.com"]:
                      out = client.succeed(f"dig +tries=2 +time=2 @{ip} {name} {rtype}")
                      assert "status: NOERROR" in out and "ANSWER: 0" in out, out

          with subtest(f"{gw.name}: everything else goes upstream, names under ours too"):
              for name in ["other.test", "mail.example.com", "sub.git.example.com"]:
                  assert ask(ip, name) == "198.51.100.1", (name, ask(ip, name))

          with subtest(f"{gw.name}: the host's own names for itself aren't served"):
              assert ask(ip, gw.name) == "", ask(ip, gw.name)

          with subtest(f"{gw.name}: local networks and the VPN's may ask"):
              assert ask(f"100.64.0.{n}", "git.example.com", opts="-b 100.64.0.200") == ip
              assert ask(f"100.64.0.{n}", "git.example.com", opts="+tcp -b 100.64.0.200") == ip
              assert ask(ip, "git.example.com", opts="+tcp") == ip

          with subtest(f"{gw.name}: the host finds its names without dnsmasq"):
              gw.succeed("systemctl stop dnsmasq.service")
              for name in ["git.example.com", "example.com", "wiki.lan.example.com"]:
                  out = gw.succeed(f"getent ahostsv4 {name}")
                  assert out.split()[0] == ip, out
              gw.succeed("getent hosts printer.lan.example.com | grep -qw 192.168.1.50")
              gw.succeed("getent ahostsv4 other.test | grep -qw 198.51.100.1")
              # Its own name and localhost are what they were.
              assert gw.succeed("getent hosts 127.0.0.1").split()[1] == "localhost"
              gw.succeed("systemctl start dnsmasq.service")

      with subtest("the internet gets no answer from a firewalled gateway"):
          for gw, ip, n in gateways[:2]:
              client.succeed(f"ping -c1 -W2 -I 203.0.113.200 203.0.113.{n}")
              for opts in ["", "+tcp"]:
                  client.fail(f"dig +short +tries=1 +time=2 {opts} -b 203.0.113.200 @203.0.113.{n} git.example.com")

      with subtest("with no firewall, only its own subnets are answered"):
          # A source it has no subnet for: the client's LAN address replaced.
          client.succeed("ip addr add 198.18.0.5/32 dev eth1")
          gwopen.succeed("ip route add 198.18.0.5/32 dev eth1")
          client.succeed(f"ping -c1 -W2 -I 198.18.0.5 {gateways[2][1]}")
          out = client.execute(f"dig +tries=1 +time=2 -b 198.18.0.5 @{gateways[2][1]} git.example.com")[1]
          assert "ANSWER: 1" not in out, out

      with subtest("after a firewall reload it's the same"):
          gwiptables.succeed("systemctl reload firewall.service")
          assert ask(gateways[0][1], "git.example.com") == gateways[0][1]
          client.fail("dig +short +tries=1 +time=2 -b 203.0.113.200 @203.0.113.10 git.example.com")

      with subtest("names that aren't DNS names stay out"):
          for gw, ip, n in gateways:
              assert ask(ip, "192.168.1.77") == "198.51.100.1" or ask(ip, "192.168.1.77") == ""
              gw.fail("grep -E '[[:space:]](_|192\\.168\\.1\\.77)([[:space:]]|$)' /etc/hosts")
    '';
}
