# services.firn.authentik.joining, and reset links: an invitation makes a
# member with a permanent ID and the groups it may give, who sets up a second
# factor while joining; what an invitation may not do is refused; inviters can
# invite and do nothing else; only members and admins sign in; invitations
# are made single use and short; a reset link gives a new password and a new
# second factor; closed removes the way in. Plus the build refusals.
{ pkgs, self }:
let
  inherit (pkgs) lib;
  ids = {
    alice = "aaaaaaaa-0000-4000-8000-00000000000a";
    carol = "cccccccc-0000-4000-8000-00000000000c";
    dave = "dddddddd-0000-4000-8000-00000000000d";
  };
  uids = {
    alice = 20001;
    carol = 20002;
    dave = 20003;
  };

  driver = ./lib/drive.py;

  # What the build refuses.
  evalJoining =
    settings:
    (import "${pkgs.path}/nixos/lib/eval-config.nix" {
      system = pkgs.stdenv.hostPlatform.system;
      modules = [
        self.nixosModules.authentik
        {
          system.stateVersion = "26.05";
          services.firn.authentik = lib.recursiveUpdate {
            enable = true;
            secrets.AUTHENTIK_SECRET_KEY = "/run/secrets/key";
            groups.ops = {
              admin = true;
              gidNumber = 20100;
            };
            groups.readers.gidNumber = 20101;
          } settings;
        }
      ];
    }).config;
  mentions =
    s: settings:
    lib.any (lib.hasInfix s) (
      map (a: a.message) (lib.filter (a: !a.assertion) (evalJoining settings).assertions)
    );
  warns = s: settings: lib.any (lib.hasInfix s) (evalJoining settings).warnings;
in
assert mentions "ops makes its members admins" { joining.offeredGroups = [ "ops" ]; };
assert mentions "staff not declared" { joining.offeredGroups = [ "staff" ]; };
assert mentions "so it can't make them admins" { groups.firn_members.admin = lib.mkForce true; };
assert !(mentions "services.firn.authentik" { joining.offeredGroups = [ "readers" ]; });
assert warns "dave can't sign in" {
  users.dave = {
    id = ids.dave;
    uidNumber = uids.dave;
    groups = [ "readers" ];
  };
};
assert !(warns "can't sign in" {
  users.alice = {
    id = ids.alice;
    uidNumber = uids.alice;
    groups = [ "ops" ];
  };
  users.spare = {
    id = ids.carol;
    uidNumber = uids.carol;
    builtIn = true;
  };
});
pkgs.testers.runNixOSTest {
  name = "firn-authentik-joining";

  nodes.machine =
    { pkgs, ... }:
    {
      imports = [ self.nixosModules.authentik ];

      virtualisation.memorySize = 4096;
      virtualisation.cores = 4;
      virtualisation.diskSize = 4096;
      system.switch.enable = true;

      environment.systemPackages = [
        pkgs.curl
        pkgs.jq
      ];

      systemd.services.test-secrets = {
        wantedBy = [ "multi-user.target" ];
        before = [
          "firn-authentik-secrets.service"
          "firn-users.service"
        ];
        serviceConfig.Type = "oneshot";
        serviceConfig.RemainAfterExit = true;
        script = ''
          install -d -m 0700 /run/test-secrets
          umask 077
          echo 'test-secret-key-0123456789abcdef0123456789abcdef' > /run/test-secrets/ak-secret
          echo 'akadmin-password-1' > /run/test-secrets/ak-admin
          echo 'test-api-token-0123456789' > /run/test-secrets/ak-token
          echo 'carol-initial-pw-1' > /run/test-secrets/carol
          echo 'dave-initial-pw-1' > /run/test-secrets/dave
        '';
      };
      systemd.services.firn-authentik-secrets.requires = [ "test-secrets.service" ];
      # The test runs it itself, so invitations stay as made until then.
      systemd.timers.firn-joining-recheck.enable = false;

      services.firn.authentik = {
        enable = true;
        secrets.AUTHENTIK_SECRET_KEY = "/run/test-secrets/ak-secret";
        bootstrap = {
          email = "admin@example.com";
          passwordFile = "/run/test-secrets/ak-admin";
          tokenFile = "/run/test-secrets/ak-token";
        };
        mfa = {
          enforce = true;
          methods = [ "totp" ];
          recoveryCodes = false;
        };
        groups = {
          ops = {
            admin = true;
            gidNumber = 20100;
          };
          readers.gidNumber = 20101;
          staff.gidNumber = 20102;
        };
        reservedUsernames = [ "alerts" ];
        users = {
          alice = {
            id = ids.alice;
            uidNumber = uids.alice;
            email = "alice@example.com";
            groups = [
              "firn_members"
              "readers"
            ];
          };
          carol = {
            id = ids.carol;
            uidNumber = uids.carol;
            email = "carol@example.com";
            groups = [
              "firn_members"
              "firn_inviters"
            ];
            initialPasswordFile = "/run/test-secrets/carol";
          };
          # Declared, but not a member: can't sign in.
          dave = {
            id = ids.dave;
            uidNumber = uids.dave;
            groups = [ "readers" ];
            initialPasswordFile = "/run/test-secrets/dave";
          };
        };
        joining.offeredGroups = [ "readers" ];
      };

      specialisation.closed.configuration.services.firn.authentik.joining.mode = "closed";
    };

  testScript =
    { nodes, ... }:
    ''
      import json
      from datetime import datetime, timedelta, timezone

      api = "http://127.0.0.1:9000/api/v3"
      admin = "Bearer test-api-token-0123456789"
      inviter = "Bearer carol-api-token-0123456789"
      top = "${nodes.machine.system.build.toplevel}"
      drive = "${pkgs.python3}/bin/python3 -I ${driver} http://127.0.0.1:9000"
      bob_pw = "bob-chosen-password-1"
      ids = json.loads('${builtins.toJSON ids}')

      def call(method, path, body=None, token=admin):
          data = f"-d '{json.dumps(body)}'" if body is not None else ""
          code = machine.succeed(
              f"curl -s -o /tmp/out -w '%{{http_code}}' -X {method} -H 'Authorization: {token}'"
              f" -H 'Content-Type: application/json' {data} '{api}{path}'"
          )
          out = machine.succeed("cat /tmp/out")
          return int(code), (json.loads(out) if out.strip().startswith(("{", "[")) else out)

      def get(path, token=admin):
          code, out = call("GET", path, token=token)
          assert code == 200, (path, code, out)
          return out

      def user(name):
          found = get(f"/core/users/?username={name}")["results"]
          return found[0] if found else None

      def groups(name):
          return sorted(g["name"] for g in user(name)["groups_obj"])

      def run(*args):
          quoted = " ".join("'" + a + "'" for a in args)
          return json.loads(machine.succeed(f"{drive} {quoted}", timeout=300).strip().splitlines()[-1])

      def join(token, *forms):
          return run("join", "join", token, json.dumps(list(forms)))

      def flow_pk(slug):
          found = get(f"/flows/instances/?slug={slug}")["results"]
          return found[0]["pk"] if found else None

      def invite(name, token=admin, days=3, **extra):
          body = {
              "name": name, "single_use": True, "flow": flow_pk("join"),
              "expires": (datetime.now(timezone.utc) + timedelta(days=days)).isoformat(),
              **extra,
          }
          code, out = call("POST", "/stages/invitation/invitations/", body, token=token)
          assert code == 201, (code, out)
          return out["pk"]

      def shell(code):
          machine.succeed("sed 's/--pty/--wait --pipe/' $(command -v ak) > /tmp/ak-pipe && chmod +x /tmp/ak-pipe")
          return machine.succeed(f"/tmp/ak-pipe shell -c '{code}' 2>&1", timeout=300)

      def joining(ok=True):
          status, _ = machine.execute("systemctl start firn-joining.service")
          assert (status == 0) == ok, machine.succeed("journalctl -u firn-joining -n 30 --no-pager")
          return machine.succeed("journalctl _SYSTEMD_INVOCATION_ID=$(systemctl show -P InvocationID firn-joining) -o cat | grep -v '^{' || true")

      def denied(result, text=""):
          final = result["final"]
          return final["component"] == "ak-stage-access-denied" and text in json.dumps(final)

      machine.wait_for_unit("authentik.service")
      machine.wait_for_open_port(9000, timeout=600)
      machine.wait_until_succeeds("journalctl -u firn-users -o cat | grep 'user carol: created'", timeout=600)
      machine.wait_until_succeeds(f"curl -sf -H 'Authorization: {admin}' {api}/core/users/me/", timeout=300)
      machine.wait_until_succeeds(
          f"curl -sf -H 'Authorization: {admin}' '{api}/flows/instances/?slug=join' | jq -e '.results | length == 1'",
          timeout=300,
      )
      machine.wait_until_succeeds(
          f"curl -sf -H 'Authorization: {admin}' '{api}/flows/instances/?slug=firn-recovery' | jq -e '.results | length == 1'",
          timeout=300,
      )
      print(joining())
      # carol's API token, to act as her through the API.
      shell(
          "from authentik.core.models import Token, TokenIntents, User\n"
          "Token.objects.create(identifier=\"carol-api\", user=User.objects.get(username=\"carol\"),"
          " intent=TokenIntents.INTENT_API, expiring=False, key=\"carol-api-token-0123456789\")"
      )

      with subtest("without an invitation the join flow is closed"):
          assert denied(join("-", {"username": "mallory", "name": "M", "email": "m@example.com", "password": "mallory-password-1"}))

      with subtest("an inviter can invite, and nothing else"):
          token = invite("bob-invite", token=inviter, fixed_data={"groups": ["readers"]})
          assert [f["slug"] for f in get("/flows/instances/", token=inviter)["results"]] == ["join"]
          assert len(get("/stages/invitation/invitations/", token=inviter)["results"]) == 1
          for method, path, body in [
              ("POST", "/core/groups/", {"name": "sneaky"}),
              ("POST", "/core/users/", {"username": "sneaky", "name": "S"}),
              ("POST", "/rbac/roles/", {"name": "sneaky"}),
          ]:
              code, out = call(method, path, body, token=inviter)
              assert code == 403, (path, code, out)
          code, out = call("GET", "/core/users/", token=inviter)
          assert code == 403 or [u["username"] for u in out["results"]] in ([], ["carol"]), (code, out)

      with subtest("the form refuses taken, held and reserved names (firn prefix too) and a short password"):
          r = join(token,
              {"username": "alice", "name": "Bob", "email": "bob@example.com", "password": bob_pw},
              {"username": "ALERTS", "name": "Bob", "email": "bob@example.com", "password": bob_pw},
              {"username": "ak-bob", "name": "Bob", "email": "bob@example.com", "password": bob_pw},
              {"username": "Firnbob", "name": "Bob", "email": "bob@example.com", "password": bob_pw},
              {"username": "bob", "name": "Bob", "email": "Alice@Example.com", "password": bob_pw},
              {"username": "bob", "name": "Bob", "email": "bob@example.com", "password": "short"},
          )
          errors = [json.dumps(s.get("response_errors", {})) for s in r["steps"]]
          assert len(errors) == 6 and all(e != "{}" for e in errors), r["steps"]
          assert all("taken" in e for e in errors[:4]), errors
          assert "email address is already used" in errors[4], errors
          assert "at least 12 characters" in errors[5], errors
          assert user("bob") is None and user("ak-bob") is None and user("Firnbob") is None

      with subtest("joining makes a member with an ID and the invitation's groups, and sets up a second factor"):
          # The visit above spent the invitation.
          assert denied(join(token, {"username": "bob", "name": "Bob", "email": "bob@example.com", "password": bob_pw}))
          token = invite("bob-invite-2", token=inviter, fixed_data={"groups": ["readers"], "email": "bob@example.com"})
          r = join(token, {"username": "bob", "name": "Bob", "email": "bob@example.com", "password": bob_pw})
          assert r["final"]["component"] == "xak-flow-redirect", r
          assert r["secret"], r
          bob_secret = r["secret"]
          b = user("bob")
          assert groups("bob") == ["firn_members", "readers"], groups("bob")
          assert b["type"] == "internal" and b["is_active"] and not b["is_superuser"], b
          assert len(b["attributes"]["upn"]) == 36 and b["attributes"]["upn"] not in ids.values(), b
          assert "nixos-firn-managed" not in b["attributes"], b
          # A uid number at once, from those firn gives.
          assert int(b["attributes"]["uidNumber"]) >= 30000, b
          machine.fail("journalctl -u firn-users -o cat | grep 'user bob: given uidNumber'")
          bob_id = b["attributes"]["upn"]

      with subtest("the person who joined signs in with password and code"):
          r = run("login", "bob", bob_pw, bob_secret)
          assert r["final"]["component"] == "xak-flow-redirect", r

      with subtest("an invitation that asks for more than it may is refused"):
          # The reason is logged, and shown to the person as a message.
          for name, extra, why in [
              ("staff", {"fixed_data": {"groups": ["staff"]}}, "it gives staff, which invitations don't offer"),
              ("admins", {"fixed_data": {"groups": ["ops"]}}, "it gives ops, which invitations don't offer"),
              ("id", {"fixed_data": {"attributes": {"upn": ids["alice"]}}}, "it sets attributes, which an invitation can't"),
              ("type", {"fixed_data": {"type": "service_account"}}, "it sets type, which an invitation can't"),
              ("not-single-use", {"single_use": False}, "it isn't single use"),
              ("too-long", {"days": 30}, "it's valid for more than 14 days"),
          ]:
              days = extra.pop("days", 3)
              token = invite(f"bad-{name}", days=days, **extra)
              r = join(token, {"username": f"x{name}", "name": "X", "email": f"x{name}@example.com", "password": "x-chosen-password-1"})
              assert denied(r, "can't be used"), (name, r)
              assert user(f"x{name}") is None, name
              machine.succeed("journalctl -u authentik -o cat | grep 'invitation refused' | grep -F " + json.dumps(why))

      with subtest("only members and admins can sign in"):
          r = run("login", "dave", "dave-initial-pw-1")
          assert denied(r, "can't sign in yet"), r
          r = run("login", "akadmin", "akadmin-password-1")
          assert not denied(r), r

      with subtest("an invitation stops working when its inviter can no longer invite"):
          token = invite("carol-later", token=inviter)
          call("PATCH", f"/core/users/{user('carol')['pk']}/", {"is_active": False})
          r = join(token, {"username": "frank", "name": "F", "email": "frank@example.com", "password": "frank-chosen-pw-1"})
          assert denied(r, "can't be used"), r
          machine.succeed("journalctl -u authentik -o cat | grep 'invitation refused' | grep -F 'carol can no longer invite'")
          call("PATCH", f"/core/users/{user('carol')['pk']}/", {"is_active": True})

      with subtest("invitations become single use and short"):
          code, out = call("POST", "/stages/invitation/invitations/", {"name": "forever", "single_use": False, "flow": flow_pk("join"),
              "expires": (datetime.now(timezone.utc) + timedelta(days=60)).isoformat()})
          assert code == 201, out
          out = joining()
          assert "invitation forever (by akadmin): now single use, valid until" in out, out
          inv = [i for i in get("/stages/invitation/invitations/")["results"] if i["name"] == "forever"][0]
          assert inv["single_use"], inv
          expires = datetime.fromisoformat(inv["expires"].replace("Z", "+00:00"))
          assert expires < datetime.now(timezone.utc) + timedelta(days=14, minutes=5), inv
          assert "invitation" not in joining()

      with subtest("the inviters' role is kept to inviting"):
          shell(
              "from authentik.rbac.models import Role\n"
              "Role.objects.get(name=\"firn-inviters\").assign_perms(\"authentik_core.add_user\")"
          )
          out = joining()
          assert "role firn-inviters: removed authentik_core.add_user, added in Authentik" in out, out
          code, _ = call("POST", "/core/users/", {"username": "sneaky", "name": "S"}, token=inviter)
          assert code == 403, code
          machine.succeed("systemctl start firn-users.service")
          machine.fail("journalctl -u firn-users -o cat | grep firn-inviters")
          machine.fail("firn-users list | grep -i 'given in authentik'")

      with subtest("a reset link gives a new password and a new second factor"):
          code, out = call("POST", f"/core/users/{user('bob')['pk']}/recovery/", {})
          assert code == 200, (code, out)
          r = run("link", out["link"], "bob-new-password-1")
          assert r["final"]["component"] == "xak-flow-redirect", r
          assert r["secret"] and r["secret"] != bob_secret, r
          devices = [d for d in get("/authenticators/admin/totp/")["results"] if d["user"]["username"] == "bob"]
          assert len(devices) == 1, devices
          r = run("login", "bob", "bob-new-password-1", bob_secret)
          assert r["final"]["component"] != "xak-flow-redirect", r
          assert user("bob")["attributes"]["upn"] == bob_id

      with subtest("the reset flow does nothing without a link"):
          r = run("link", "http://127.0.0.1:9000/if/flow/firn-recovery/", "mallory-password-1")
          assert denied(r), r

      with subtest("closed: no join flow, no invitations, still members only"):
          invite("left-over")
          status, out = machine.execute(f"{top}/specialisation/closed/bin/switch-to-configuration test 2>&1")
          assert status == 0, out
          joining()
          out = machine.succeed("journalctl -u firn-joining -o cat")
          assert "removed the join flow join" in out and "invitation(s): joining is closed" in out, out
          assert flow_pk("join") is None
          assert get("/stages/invitation/invitations/")["results"] == []
          code, _ = call("POST", "/stages/invitation/invitations/", {"name": "nope", "single_use": True}, token=inviter)
          assert code == 403, code
          assert denied(run("login", "dave", "dave-initial-pw-1"), "can't sign in yet")

      with subtest("no password appears on a command line or in the journal"):
          machine.fail(f"ps -eo args | grep -F -e {bob_pw} -e carol-initial-pw-1 | grep -v grep")
          machine.fail(f"journalctl -b --no-pager | grep -F -e {bob_pw} -e bob-new-password-1 -e carol-initial-pw-1")
    '';
}
