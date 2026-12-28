# services.firn.appAccess with Authentik on the same host: who may use an
# app comes from Authentik (services.firn.authentik.memberLists), a group
# inside the app's group counts, admins may, disabled people may not, and
# changes made in Authentik's UI reach the app's accounts within minutes.
# Apps get the person's declared ID; someone made in the UI gets an ID when
# signing in to an app, or from firn-users before that. Names the app holds
# can't be taken by someone joining.
{ pkgs, self }:
let
  ids = {
    alice = "aaaaaaaa-0000-4000-8000-00000000000a";
    bob = "bbbbbbbb-0000-4000-8000-00000000000b";
    olga = "00000000-0000-4000-8000-0000000000aa";
  };
  uids = {
    alice = 20001;
    bob = 20002;
    olga = 20003;
  };

  schema = pkgs.writeText "notes.sql" ''
    CREATE TABLE accounts (id INTEGER PRIMARY KEY, name TEXT, sso_id TEXT,
                           disabled INTEGER DEFAULT 0);
    CREATE TABLE orgs (name TEXT);
    INSERT INTO accounts (id, name, sso_id) VALUES
      (1, 'alice', '${ids.alice}'), (2, 'bob', '${ids.bob}'), (3, 'olga', '${ids.olga}');
    INSERT INTO orgs VALUES ('acme');
  '';
in
pkgs.testers.runNixOSTest {
  name = "firn-app-access-authentik";

  nodes.machine =
    { pkgs, ... }:
    {
      imports = [
        self.nixosModules.authentik
        self.nixosModules.appAccess
      ];

      virtualisation.memorySize = 4096;
      virtualisation.cores = 4;
      virtualisation.diskSize = 4096;

      environment.systemPackages = [
        pkgs.curl
        pkgs.jq
        pkgs.sqlite
      ];

      systemd.services.test-secrets = {
        wantedBy = [ "multi-user.target" ];
        before = [
          "firn-authentik-secrets.service"
          "firn-users.service"
          "firn-authentik-provider-secret-setup.service"
        ];
        serviceConfig.Type = "oneshot";
        serviceConfig.RemainAfterExit = true;
        script = ''
          install -d -m 0700 /run/test-secrets
          umask 077
          echo 'test-secret-key-0123456789abcdef0123456789abcdef' > /run/test-secrets/ak-secret
          echo 'akadmin-password-1' > /run/test-secrets/ak-admin
          echo 'test-api-token-0123456789' > /run/test-secrets/ak-token
          echo 'alice-initial-pw-1' > /run/test-secrets/alice
          echo 'notes-client-secret-0123456789' > /run/test-secrets/notes
        '';
      };
      systemd.services.firn-authentik-secrets.requires = [ "test-secrets.service" ];

      users.users.notes = {
        isSystemUser = true;
        group = "notes";
      };
      users.groups.notes = { };
      systemd.services.notes-setup = {
        wantedBy = [ "multi-user.target" ];
        serviceConfig = {
          Type = "oneshot";
          RemainAfterExit = true;
        };
        path = [ pkgs.sqlite ];
        script = ''
          install -d -o notes -g notes /var/lib/notes
          rm -f /var/lib/notes/notes.db
          sqlite3 /var/lib/notes/notes.db < ${schema}
          chown notes:notes /var/lib/notes/notes.db
        '';
      };
      # The test runs it itself, so it's known who got an ID from where.
      systemd.timers.firn-users-recheck.enable = false;

      services.firn.authentik = {
        enable = true;
        url = "http://127.0.0.1:9000";
        secrets.AUTHENTIK_SECRET_KEY = "/run/test-secrets/ak-secret";
        bootstrap = {
          email = "admin@example.com";
          passwordFile = "/run/test-secrets/ak-admin";
          tokenFile = "/run/test-secrets/ak-token";
        };
        groups = {
          readers.gidNumber = 20101;
          ops = {
            admin = true;
            gidNumber = 20100;
          };
        };
        users = {
          alice = {
            id = ids.alice;
            uidNumber = uids.alice;
            groups = [
              "firn_members"
              "readers"
            ];
            initialPasswordFile = "/run/test-secrets/alice";
          };
          bob = {
            id = ids.bob;
            uidNumber = uids.bob;
            groups = [ "firn_members" ];
          };
          olga = {
            id = ids.olga;
            uidNumber = uids.olga;
            groups = [
              "firn_members"
              "ops"
            ];
          };
        };
        oidcClients.notes = {
          name = "Notes";
          clientSecretFile = "/run/test-secrets/notes";
          redirectUris = [ "https://notes.example.com/cb" ];
        };
      };

      services.firn.appAccess.notes = {
        groups = [ "readers" ];
        adapter.sql = {
          identity = "subject";
          database = {
            type = "sqlite3";
            path = "/var/lib/notes/notes.db";
          };
          queries = {
            list = "SELECT id, name, sso_id, disabled FROM accounts";
            names = "SELECT name FROM accounts UNION SELECT name FROM orgs";
            block = "UPDATE accounts SET disabled = 1 WHERE id = :id";
            unblock = "UPDATE accounts SET disabled = 0 WHERE id = :id";
          };
        };
        serviceConfig = {
          User = "notes";
          Group = "notes";
          ReadWritePaths = [ "/var/lib/notes" ];
        };
        after = [ "notes-setup.service" ];
        # New accounts in the app are seen at the next interval.
        interval = "20s";
        dryRun = false;
      };
    };

  testScript = ''
    import json

    api = "http://127.0.0.1:9000/api/v3"
    admin = "Bearer test-api-token-0123456789"
    drive = "${pkgs.python3}/bin/python3 -I ${./lib/drive.py} http://127.0.0.1:9000"
    ids = json.loads('${builtins.toJSON ids}')
    members_dir = "/run/firn-authentik/members"

    def call(method, path, body=None):
        data = f"-d '{json.dumps(body)}'" if body is not None else ""
        code = machine.succeed(
            f"curl -s -o /tmp/out -w '%{{http_code}}' -X {method} -H 'Authorization: {admin}'"
            f" -H 'Content-Type: application/json' {data} '{api}{path}'"
        )
        out = machine.succeed("cat /tmp/out")
        return int(code), (json.loads(out) if out.strip().startswith(("{", "[")) else out)

    def get(path):
        code, out = call("GET", path)
        assert code == 200, (path, code, out)
        return out

    def post(path, body, want=(200, 201, 204)):
        code, out = call("POST", path, body)
        assert code in want, (path, code, out)
        return out

    def user(name):
        found = get(f"/core/users/?username={name}")["results"]
        return found[0] if found else None

    def group(name):
        return get(f"/core/groups/?name={name}")["results"][0]

    def run(*args):
        quoted = " ".join("'" + a + "'" for a in args)
        return json.loads(machine.succeed(f"{drive} {quoted}", timeout=300).strip().splitlines()[-1])

    def authorize(name, password):
        return run("authorize", name, password, "notes", "notes-client-secret-0123456789", "https://notes.example.com/cb")

    def listed(group_name):
        return machine.succeed(f"cat {members_dir}/{group_name}")

    def disabled(name):
        return machine.succeed(f"sqlite3 /var/lib/notes/notes.db \"SELECT disabled FROM accounts WHERE name = '{name}'\"").strip() == "1"

    def wait_disabled(name, want):
        machine.wait_until_succeeds(
            f"sqlite3 /var/lib/notes/notes.db \"SELECT disabled FROM accounts WHERE name = '{name}'\" | grep -qx {1 if want else 0}",
            timeout=240,
        )

    def new_person(name):
        u = post("/core/users/", {"username": name, "name": name.title(), "type": "internal", "path": "users"})
        post(f"/core/users/{u['pk']}/set_password/", {"password": f"{name}-password-1"})
        post(f"/core/groups/{group('firn_members')['pk']}/add_user/", {"pk": u["pk"]})
        return u

    machine.wait_for_unit("authentik.service")
    machine.wait_for_open_port(9000, timeout=600)
    machine.wait_until_succeeds("journalctl -u firn-users -o cat | grep 'user olga: created'", timeout=600)
    machine.wait_until_succeeds(f"curl -sf -H 'Authorization: {admin}' {api}/core/users/me/", timeout=300)
    machine.wait_until_succeeds(
        f"curl -sf -H 'Authorization: {admin}' '{api}/policies/expression/?name=firn-give-id' | jq -e '.results | length == 1'",
        timeout=300,
    )
    machine.wait_for_unit("firn-authentik-provider-secret-setup.service", timeout=300)

    with subtest("the lists come from Authentik: a group's members, and the admins"):
        machine.wait_until_succeeds(f"test -f {members_dir}/readers", timeout=180)
        assert listed("readers") == f"{ids['alice']} alice\n", listed("readers")
        admins = machine.succeed("cat /run/firn-authentik/admins")
        assert f"{ids['olga']} olga\n" in admins, admins
        assert "alice" not in admins and "bob" not in admins, admins
        machine.succeed(f"test $(stat -c %a {members_dir}/readers) = 644")

    with subtest("outside the app's groups is blocked; members and admins aren't"):
        wait_disabled("bob", True)
        assert not disabled("alice")
        assert not disabled("olga")

    with subtest("apps get the declared ID"):
        r = authorize("alice", "alice-initial-pw-1")
        assert r["claims"] and r["claims"]["sub"] == ids["alice"], r

    with subtest("someone made in Authentik's UI gets an ID at sign-in, and apps get that"):
        erin = new_person("erin")
        assert "upn" not in user("erin")["attributes"], user("erin")
        r = authorize("erin", "erin-password-1")
        erin_id = user("erin")["attributes"].get("upn")
        assert erin_id and len(erin_id) == 36, user("erin")
        assert r["claims"] and r["claims"]["sub"] == erin_id, r
        machine.succeed("journalctl -u authentik -o cat | grep 'ID given at sign-in' | grep erin")

    with subtest("a group inside the app's group counts, and disabling someone blocks them"):
        machine.succeed(f"sqlite3 /var/lib/notes/notes.db \"INSERT INTO accounts VALUES (4, 'erin', '{erin_id}', 0)\"")
        wait_disabled("erin", True)
        night = post("/core/groups/", {"name": "night-readers", "parents": [group("readers")["pk"]]})
        post(f"/core/groups/{night['pk']}/add_user/", {"pk": erin["pk"]})
        machine.wait_until_succeeds(f"grep -qx '{erin_id} erin' {members_dir}/readers", timeout=180)
        wait_disabled("erin", False)
        code, out = call("PATCH", f"/core/users/{erin['pk']}/", {"is_active": False})
        assert code == 200, (code, out)
        machine.wait_until_succeeds(f"! grep -q erin {members_dir}/readers", timeout=180)
        wait_disabled("erin", True)
        assert not disabled("alice")

    with subtest("firn-users gives an ID to someone who hasn't signed in yet"):
        new_person("fay")
        machine.succeed("systemctl start firn-users.service")
        fay_id = user("fay")["attributes"].get("upn")
        assert fay_id and len(fay_id) == 36, user("fay")
        machine.succeed(f"journalctl -u firn-users -o cat | grep -F 'user fay: given an ID, {fay_id}'")
        # Declared people keep theirs.
        assert user("alice")["attributes"]["upn"] == ids["alice"]

    with subtest("names the app holds can't be taken by someone joining"):
        machine.succeed("grep -qx acme /run/firn-held-names/notes")
        flow = get("/flows/instances/?slug=join")["results"][0]["pk"]
        token = post("/stages/invitation/invitations/", {"name": "newcomer", "single_use": True, "flow": flow})["pk"]
        r = run("join", "join", token, json.dumps([
            {"username": "Acme", "name": "A", "email": "a@example.com", "password": "acme-chosen-password-1"},
        ]))
        errors = [json.dumps(s.get("response_errors", {})) for s in r["steps"]]
        assert errors and "taken" in errors[0], r["steps"]
        assert user("acme") is None
  '';
}
