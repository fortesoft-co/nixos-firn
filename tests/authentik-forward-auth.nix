# Forward auth, with real requests through nginx and the proxy outpost:
# anonymous requests never reach the app, whatever their path looks like
# (GHSA-55mc-jpww-xm3p), members sign in and land where they were going, and
# people outside the app's groups are refused.
{ pkgs, self }:
let
  backend = pkgs.writeText "backend.py" ''
    from http.server import BaseHTTPRequestHandler, HTTPServer

    class H(BaseHTTPRequestHandler):
        def do_GET(self):
            self.send_response(200)
            self.end_headers()
            self.wfile.write(("BACKEND " + self.path).encode())

    HTTPServer(("127.0.0.1", 8123), H).serve_forever()
  '';
  # Signs in like a browser: follows the gate's redirect, answers the flow.
  login = pkgs.writeText "login.py" ''
    import http.cookiejar, json, sys
    import urllib.error, urllib.parse as up, urllib.request as ur

    user, password, url = sys.argv[1:4]
    opener = ur.build_opener(ur.HTTPCookieProcessor(http.cookiejar.CookieJar()))

    def go(url, data=None):
        headers = {"Accept": "application/json"}
        if data is not None:
            data = json.dumps(data).encode()
            headers["Content-Type"] = "application/json"
        try:
            r = opener.open(ur.Request(url, data=data, headers=headers))
        except urllib.error.HTTPError as e:
            r = e
        return r.geturl(), r.read().decode(errors="replace")

    at, _ = go(url)
    root = "%s://%s" % up.urlsplit(at)[:2]
    flow = root + "/api/v3/flows/executor/default-authentication-flow/?query=" + up.quote(up.urlsplit(at).query)
    body = go(flow)[1]
    for _ in range(8):
        challenge = json.loads(body)
        stage = challenge.get("component")
        if stage == "xak-flow-redirect":
            break
        body = go(flow, {"component": stage, "uid_field": user, "password": password})[1]
    else:
        sys.exit("sign-in did not finish: " + body[:300])
    at, body = go(up.urljoin(root, challenge["to"]))
    print(at, body.strip().splitlines()[0])
  '';
in
pkgs.testers.runNixOSTest {
  name = "firn-authentik-forward-auth";

  nodes.machine =
    { pkgs, ... }:
    {
      imports = [
        self.nixosModules.authentik
        self.nixosModules.web
      ];

      virtualisation.memorySize = 6144;
      virtualisation.cores = 4;
      virtualisation.diskSize = 4096;

      environment.systemPackages = [
        pkgs.curl
        pkgs.jq
        pkgs.python3
      ];
      networking.hosts."127.0.0.1" = [
        "dash.example.com"
        "open.example.com"
      ];

      systemd.services.test-secrets = {
        wantedBy = [ "multi-user.target" ];
        before = [
          "firn-authentik-secrets.service"
          "firn-authentik-outpost-setup.service"
        ];
        serviceConfig.Type = "oneshot";
        script = ''
          install -d -m 0700 /run/test-secrets
          umask 077
          echo 'test-secret-key-0123456789abcdef0123456789abcdef' > /run/test-secrets/ak-secret
          echo 'akadmin-password-1' > /run/test-secrets/ak-admin
          echo 'test-api-token-0123456789' > /run/test-secrets/ak-token
          echo 'proxy-outpost-token-0123456789abcdef' > /run/test-secrets/proxy-token
        '';
      };
      systemd.services.firn-authentik-secrets.requires = [ "test-secrets.service" ];

      systemd.services.backend = {
        wantedBy = [ "multi-user.target" ];
        serviceConfig.ExecStart = "${pkgs.python3}/bin/python3 -I ${backend}";
      };

      services.firn.web = {
        enable = true;
        vhosts."dash.example.com".port = 8123;
        vhosts."open.example.com".port = 8123;
      };
      services.firn.authentik = {
        enable = true;
        url = "http://127.0.0.1:9000";
        secrets.AUTHENTIK_SECRET_KEY = "/run/test-secrets/ak-secret";
        bootstrap = {
          email = "admin@example.com";
          passwordFile = "/run/test-secrets/ak-admin";
          tokenFile = "/run/test-secrets/ak-token";
        };
        outposts.proxy = {
          enable = true;
          tokenKeyFile = "/run/test-secrets/proxy-token";
        };
        apps.dash = {
          host = "http://dash.example.com";
          groups = [ "authentik Admins" ];
        };
        apps.open.host = "http://open.example.com";
      };
    };

  testScript = ''
    api = "curl -sf -X POST -H 'Authorization: Bearer test-api-token-0123456789' -H 'Content-Type: application/json'"

    machine.wait_for_unit("authentik.service")
    machine.wait_for_open_port(9000, timeout=600)
    machine.wait_for_unit("backend.service")
    machine.wait_for_unit("nginx.service")
    # The outpost has fetched its apps once both gates answer with a redirect.
    for host in ("dash", "open"):
        machine.wait_until_succeeds(
            f"curl -s -o /dev/null -w '%{{http_code}}' http://{host}.example.com/ | grep -qx 302", timeout=600
        )

    with subtest("anonymous requests are sent to sign in, whatever the path"):
        for host in ("dash", "open"):
            for path in (
                "/",
                "/api/v1/info",
                "/outpost.goauthentik.io/../api",
                "/outpost.goauthentik.io/%2e%2e/api",
                "/outpost.goauthentik.io/..%2fapi",
                "/outpost.goauthentik.io%2f..%2fapi",
                "/%6futpost.goauthentik.io/../api",
                "//outpost.goauthentik.io/../api",
                "/outpost.goauthentik.io/auth/../../api",
                "/outpost.goauthentik.io/ping/%2e%2e/%2e%2e/api",
                "/outpost.goauthentik.io/static/../../api",
                "/api?/outpost.goauthentik.io/",
                "/api/x%3f/outpost.goauthentik.io/",
            ):
                for extra in (
                    "",
                    "-H 'X-Original-URL: http://open.example.com/outpost.goauthentik.io/ping'",
                    "-H 'X-Original-URI: /outpost.goauthentik.io/ping' -H 'X-Forwarded-Uri: /outpost.goauthentik.io/ping'",
                ):
                    out = machine.succeed(
                        f"curl -s --path-as-is {extra} -w ' code=%{{http_code}}' 'http://{host}.example.com{path}'"
                    )
                    assert "BACKEND" not in out, (host, path, extra, out[:200])
                    assert out.endswith("code=302"), (host, path, extra, out[-200:])

    with subtest("members get in and land where they were going; others don't"):
        machine.succeed(f"""
          {api} -d '{{"username":"plain","name":"Plain","is_active":true}}' http://127.0.0.1:9000/api/v3/core/users/ > /tmp/user.json
          {api} -d '{{"password":"plain-password-1"}}' http://127.0.0.1:9000/api/v3/core/users/$(jq .pk /tmp/user.json)/set_password/
        """)
        # Only members sign in at all.
        machine.wait_until_succeeds(
            "curl -sf -H 'Authorization: Bearer test-api-token-0123456789' 'http://127.0.0.1:9000/api/v3/core/groups/?name=firn_members'"
            " | jq -r '.results[0].pk' | grep -v null > /tmp/members",
            timeout=300,
        )
        machine.succeed(f"""
          {api} -d "$(jq -c '{{pk: .pk}}' /tmp/user.json)" http://127.0.0.1:9000/api/v3/core/groups/$(cat /tmp/members)/add_user/
        """)

        def sign_in(user, password, host):
            return machine.succeed(
                f"python3 -I ${login} {user} {password} 'http://{host}.example.com/api/deep?x=1'"
            ).strip()

        for user, password, host in (
            ("akadmin", "akadmin-password-1", "dash"),
            ("plain", "plain-password-1", "open"),
        ):
            out = sign_in(user, password, host)
            assert out == f"http://{host}.example.com/api/deep?x=1 BACKEND /api/deep?x=1", (user, out)
        out = sign_in("plain", "plain-password-1", "dash")
        assert "BACKEND" not in out and "dash.example.com/api" not in out.split()[0], out
  '';
}
