# services.firn.web: a public vhost (local answer, tunnel ingress into
# nginx) and the client's address behind the tunnel: believed from the
# tunnel's side (loopback), ignored from anyone else; rate limits per
# client address, by vhost and path, the LAN exempt. There is no network
# for ACME here; nginx serves the placeholder self-signed certificates
# NixOS creates before the first order.
{ pkgs, self }:
let
  # The backend: answers every request with the client headers nginx sent.
  echo = pkgs.writeText "echo.py" ''
    import http.server, json

    class H(http.server.BaseHTTPRequestHandler):
        def do_GET(self):
            body = json.dumps({
                "real_ip": self.headers.get("X-Real-IP"),
                "forwarded_for": self.headers.get("X-Forwarded-For"),
                "proto": self.headers.get("X-Forwarded-Proto"),
            }).encode()
            self.send_response(200)
            self.send_header("Content-Type", "application/json")
            self.end_headers()
            self.wfile.write(body)

    http.server.HTTPServer(("127.0.0.1", 8000), H).serve_forever()
  '';
in
pkgs.testers.runNixOSTest {
  name = "firn-web";

  nodes.server =
    { config, pkgs, ... }:
    {
      imports = [
        self.nixosModules.dns
        self.nixosModules.web
      ];

      environment.systemPackages = [ pkgs.curl pkgs.dnsutils ];

      systemd.services.echo = {
        wantedBy = [ "multi-user.target" ];
        serviceConfig.ExecStart = "${pkgs.python3}/bin/python3 -I ${echo}";
      };

      security.acme = {
        acceptTerms = true;
        defaults.email = "admin@example.com";
      };

      services.firn.tunnelConfig.cloudflare.dnsTokenFile = "/run/dns-token";

      services.firn.dns = {
        enable = true;
        domain = "example.com";
        address = config.networking.primaryIPAddress;
        upstreamServers = [ "127.0.0.53" ];
      };

      services.firn.web = {
        enable = true;
        vhosts."app.example.com" = {
          port = 8000;
          public = true;
          rateLimit.paths."/login" = "strict";
        };
        # A level of its own for the whole vhost, and a path let off it.
        vhosts."busy.lan.example.com" = {
          port = 8000;
          tls = true;
          rateLimit = {
            level = "tight";
            paths."/open" = "default";
          };
        };
        # Added to the defaults, which still exempt the LAN client.
        rateLimit.exempt = [ "198.51.100.0/24" ];
        # Small enough to reach in a test: 1 request, then the burst.
        rateLimit.levels = {
          strict = {
            rate = "1r/m";
            burst = 2;
          };
          tight = {
            rate = "1r/m";
            burst = 3;
          };
        };
        vhosts."lan-only.lan.example.com" = {
          port = 8000;
          tls = true;
        };
      };

      # A tunnel for the ingress to land in. It can't connect here; only its
      # configuration is checked.
      services.cloudflared = {
        enable = true;
        tunnels.server = {
          credentialsFile = "/dev/null";
          default = "http_status:404";
        };
      };
    };

  nodes.client =
    { pkgs, ... }:
    {
      environment.systemPackages = [ pkgs.curl pkgs.dnsutils ];
    };

  testScript =
    { nodes, ... }:
    let
      server = nodes.server;
      ingress = server.services.cloudflared.tunnels.server.ingress;
      expected = {
        "app.example.com" = {
          service = "https://127.0.0.1:443";
          originRequest.originServerName = "app.example.com";
        };
      };
      # Only the fields this module sets; the type fills in the rest.
      ingressOk =
        builtins.attrNames ingress == [ "app.example.com" ]
        && ingress."app.example.com".service == expected."app.example.com".service
        && ingress."app.example.com".originRequest.originServerName == "app.example.com";
      serverIp = server.networking.primaryIPAddress;
    in
    assert ingressOk;
    assert server.services.firn.web.vhosts."app.example.com".tls;
    assert !server.services.firn.web.vhosts."lan-only.lan.example.com".public;
    ''
      import json

      start_all()
      server.wait_for_unit("dnsmasq.service")
      server.wait_for_unit("nginx.service")
      server.wait_for_unit("echo.service")
      server.wait_for_open_port(8000)
      server.wait_for_open_port(443)
      client.wait_for_unit("multi-user.target")

      def get(machine, name, *headers):
          h = " ".join(f"-H '{x}'" for x in headers)
          ip = "127.0.0.1" if machine is server else "${serverIp}"
          return json.loads(machine.succeed(
              f"curl -sfk --resolve {name}:443:{ip} {h} https://{name}/"
          ))

      with subtest("the public name is answered locally, and only locally"):
          out = client.succeed("dig +short @${serverIp} app.example.com").strip()
          assert out == "${serverIp}", out
          for rtype in ["AAAA", "HTTPS"]:
              out = client.succeed(f"dig +tries=1 +time=2 @${serverIp} app.example.com {rtype}")
              assert "status: NOERROR" in out and "ANSWER: 0" in out, out

      with subtest("a tunnel request carries the client's address to the backend"):
          r = get(server, "app.example.com", "CF-Connecting-IP: 203.0.113.7")
          assert r["real_ip"] == "203.0.113.7", r
          assert r["forwarded_for"].split(",")[-1].strip() == "203.0.113.7", r
          assert r["proto"] == "https", r
          server.succeed("grep -q '^203.0.113.7 ' /var/log/nginx/access.log")

      with subtest("a LAN client can't claim another address"):
          client_ip = "${nodes.client.networking.primaryIPAddress}"
          for name in ["app.example.com", "lan-only.lan.example.com"]:
              r = get(client, name, "CF-Connecting-IP: 203.0.113.9")
              assert r["real_ip"] == client_ip, r
              assert r["forwarded_for"].split(",")[-1].strip() == client_ip, r

      def status(machine, name, path, *headers):
          h = " ".join(f"-H '{x}'" for x in headers)
          ip = "127.0.0.1" if machine is server else "${serverIp}"
          return machine.succeed(
              f"curl -sk -o /dev/null -w '%{{http_code}}' --resolve {name}:443:{ip} {h} https://{name}{path}"
          )

      with subtest("a strict path slows a tunnel client down, alone"):
          a = "CF-Connecting-IP: 203.0.113.20"
          codes = [status(server, "app.example.com", "/login", a) for _ in range(4)]
          assert codes == ["200", "200", "200", "429"], codes
          # The rest of the vhost is on its own, looser count.
          assert status(server, "app.example.com", "/", a) == "200"
          # Another address has its own count.
          b = "CF-Connecting-IP: 203.0.113.21"
          assert status(server, "app.example.com", "/login", b) == "200"
          server.succeed("journalctl -u nginx | grep -q 'limiting requests.*client: 203.0.113.20'")

      with subtest("a vhost's level, and a path let off it"):
          c = "CF-Connecting-IP: 203.0.113.30"
          codes = [status(server, "busy.lan.example.com", "/x", c) for _ in range(5)]
          assert codes == ["200"] * 4 + ["429"], codes
          assert status(server, "busy.lan.example.com", "/open", c) == "200"

      with subtest("the LAN isn't counted, nor a range the host adds"):
          codes = {status(client, "app.example.com", "/login") for _ in range(10)}
          assert codes == {"200"}, codes
          added = "CF-Connecting-IP: 198.51.100.5"
          codes = {status(server, "app.example.com", "/login", added) for _ in range(10)}
          assert codes == {"200"}, codes

      with subtest("public implies TLS: plain http redirects"):
          out = client.succeed(
              "curl -s -o /dev/null -w '%{http_code} %{redirect_url}'"
              " --resolve app.example.com:80:${serverIp} http://app.example.com/x"
          )
          assert out == "301 https://app.example.com/x", out
    '';
}
