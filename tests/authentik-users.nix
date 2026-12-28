# services.firn.authentik.users and .groups: declared people are created,
# kept as declared and never unlocked; existing ones are taken over only when
# they match; removed ones are disabled and come back; what config doesn't
# declare is left alone. Built-in accounts: made at once, password always
# the file's, never taken over. Reserved usernames, and roles given in
# Authentik reported once. The build refusals (evaluation).
{ pkgs, self }:
let
  inherit (pkgs) lib;
  ids = {
    alice = "aaaaaaaa-0000-4000-8000-00000000000a";
    # A version 3 UUID: any version works.
    bob = "6a074758-8db6-3003-8ad5-fe6d1a3118a7";
    carol = "cccccccc-0000-4000-8000-00000000000c";
    dave = "dddddddd-0000-4000-8000-00000000000d";
    monitor = "eeeeeeee-0000-4000-8000-00000000000e";
    spare = "ffffffff-0000-4000-8000-00000000000f";
    ghost = "99999999-0000-4000-8000-000000000009";
  };
  uids = {
    alice = 20001;
    bob = 20002;
    carol = 20003;
    dave = 20004;
    monitor = 20005;
    spare = 20006;
    ghost = 20007;
  };
  # Built-in: one a service signs in with, one with no password yet.
  builtIns = {
    monitor = {
      id = ids.monitor;
      uidNumber = uids.monitor;
      builtIn = true;
      passwordFile = "/run/test-secrets/monitor";
      usedBy = [ "a dashboard" ];
      groups = [ "readers" ];
    };
    spare = {
      id = ids.spare;
      uidNumber = uids.spare;
      builtIn = true;
    };
  };
  alice = {
    id = ids.alice;
    uidNumber = uids.alice;
    email = "alice@example.com";
    displayName = "Alice";
    groups = [
      "ops"
      "readers"
    ];
    initialPasswordFile = "/run/test-secrets/alice";
  };
  # A member: signs in, with a session of his own.
  bob = {
    id = ids.bob;
    uidNumber = uids.bob;
    groups = [
      "firn_members"
      "readers"
    ];
    initialPasswordFile = "/run/test-secrets/bob";
  };
  dave = {
    id = ids.dave;
    uidNumber = uids.dave;
    email = "dave@example.com";
    displayName = "Dave";
    groups = [ "readers" ];
  };
  # Other people; the built-in accounts stay.
  with' = users: {
    configuration =
      { config, ... }:
      {
        services.firn.authentik.users = lib.mkForce (users // builtIns // shippedUsers config);
      };
  };
  # What firn ships stays too: forcing the list replaces it.
  shippedUsers =
    config:
    lib.mapAttrs (_: s: {
      inherit (s) id uidNumber groups;
      builtIn = true;
    }) config.services.firn.authentik.shipped.users;

  # What the build refuses.
  evalUsers = users: evalWith { services.firn.authentik.users = users; };
  evalWith =
    extra:
    (import "${pkgs.path}/nixos/lib/eval-config.nix" {
      system = pkgs.stdenv.hostPlatform.system;
      modules = [
        self.nixosModules.authentik
        extra
        {
          system.stateVersion = "26.05";
          services.firn.authentik = {
            enable = true;
            secrets.AUTHENTIK_SECRET_KEY = "/run/secrets/key";
            reservedUsernames = [ "alerts" ];
            groups.readers.gidNumber = 20101;
          };
        }
      ];
    }).config;
  failing = config: map (a: a.message) (lib.filter (a: !a.assertion) config.assertions);
  mentions = s: users: lib.any (lib.hasInfix s) (failing (evalUsers users));
  refuses = s: extra: lib.any (lib.hasInfix s) (failing (evalWith extra));
  ak = settings: { services.firn.authentik = settings; };
in
assert mentions "passwordFile isn't set, but netdata signs in as monitor" {
  monitor = {
    id = ids.monitor;
    uidNumber = uids.monitor;
    builtIn = true;
    usedBy = [ "netdata" ];
  };
};
assert mentions "initialPasswordFile is for people" {
  monitor = {
    id = ids.monitor;
    uidNumber = uids.monitor;
    builtIn = true;
    initialPasswordFile = "/run/secrets/x";
  };
};
assert mentions "are for built-in accounts" {
  alice = {
    id = ids.alice;
    uidNumber = uids.alice;
    passwordFile = "/run/secrets/x";
  };
};
assert mentions "is in reservedUsernames" {
  Alerts = {
    id = ids.alice;
    uidNumber = uids.alice;
  };
};
# uid numbers: required, the next free one named; never twice, people and
# groups alike.
assert mentions "alice.uidNumber is missing: the number their files are owned by. The next free one is 20000" {
  alice.id = ids.alice;
};
assert mentions "uid/gid numbers declared twice: 20101" {
  alice = {
    id = ids.alice;
    uidNumber = 20101;
  };
};
assert !(mentions "services.firn.authentik.users" builtIns);
# What firn ships: names starting with firn (any case, any separator) are
# its alone, and stratus's prefix once stratus reserves it.
assert mentions "firnhaber starts with `firn`" {
  firnhaber = {
    id = ids.alice;
    uidNumber = uids.alice;
  };
};
assert mentions "FIRN-x starts with" {
  FIRN-x = {
    id = ids.alice;
    uidNumber = uids.alice;
  };
};
assert refuses "firn.team starts with" (ak { groups."firn.team".gidNumber = 20102; });
assert refuses "stratus_x starts with `firn`, `stratus`" (
  ak {
    reservedPrefixes = [ "stratus" ];
    users.stratus_x = {
      id = ids.alice;
      uidNumber = uids.alice;
    };
  }
);
# Their numbers are theirs too.
assert mentions "29000-29999 are for accounts and groups firn and stratus ship; alice uses one" {
  alice = {
    id = ids.alice;
    uidNumber = 29500;
  };
};
# firn_admin's own values can't change, mkForce included; the rest can.
assert refuses "firn_admin: uidNumber changed" (ak { users.firn_admin.uidNumber = lib.mkForce 20005; });
assert refuses "firn_admin: id changed" (
  ak { users.firn_admin.id = lib.mkForce "00000000-0000-4000-8000-000000000000"; }
);
assert refuses "firn_admin: groups changed" (ak { users.firn_admin.groups = [ "readers" ]; });
assert refuses "firn_admin: builtIn changed" (ak { users.firn_admin.builtIn = lib.mkForce false; });
assert refuses "firn_admin: the account itself (removed)" (ak { users = lib.mkForce { }; });
assert refuses "firn_members: admin changed" (ak { groups.firn_members.admin = lib.mkForce true; });
# Without mkForce, Nix itself refuses: two different values.
assert !(builtins.tryEval (builtins.deepSeq (evalWith (ak { users.firn_admin.uidNumber = 20005; })).services.firn.authentik.users.firn_admin.uidNumber true)).success;
assert refuses "firn_members: gidNumber changed" (ak { groups.firn_members.gidNumber = lib.mkForce 20200; });
assert !(lib.any (lib.hasInfix "firn_admin") (failing (evalWith (ak {
  users.firn_admin = {
    passwordFile = "/run/secrets/admin";
    email = "admin@example.com";
    displayName = "Admin";
  };
}))));
# What is shipped has a shape every app takes.
assert refuses "shipped account firn_bad_name" (
  ak {
    shipped.users.firn_bad_name = {
      id = ids.alice;
      uidNumber = 29400;
    };
  }
);
assert refuses "shipped account firnplain" (
  ak {
    shipped.users.firnplain = {
      id = ids.alice;
      uidNumber = 29400;
    };
  }
);
pkgs.testers.runNixOSTest {
  name = "firn-authentik-users";

  nodes.machine =
    { pkgs, ... }:
    {
      imports = [
        self.nixosModules.web
        self.nixosModules.authentik
      ];

      virtualisation.memorySize = 4096;
      virtualisation.cores = 4;
      virtualisation.diskSize = 4096;
      system.switch.enable = true;

      environment.systemPackages = [
        pkgs.curl
        pkgs.jq
      ];
      networking.hosts."127.0.0.1" = [ "auth.example.com" ];

      systemd.services.test-secrets = {
        wantedBy = [ "multi-user.target" ];
        before = [
          "firn-authentik-secrets.service"
          "firn-authentik-provider-secret-setup.service"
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
          echo 'notes-client-secret-0123456789' > /run/test-secrets/notes
          echo 'alice-initial-pw-1' > /run/test-secrets/alice
          echo 'bob-initial-pw-1' > /run/test-secrets/bob
          echo 'monitor-pw-1' > /run/test-secrets/monitor
          echo 'firn-admin-pw-1' > /run/test-secrets/firn-admin
        '';
      };
      systemd.services.firn-authentik-secrets.requires = [ "test-secrets.service" ];
      # Changed by a switch to no-bob-slow and back, and slow to stop: that
      # switch is stopping units for long enough for a timer to fire
      # meanwhile.
      systemd.services.slow-to-stop = {
        wantedBy = [ "multi-user.target" ];
        environment.SPEC = "base";
        serviceConfig = {
          Type = "oneshot";
          RemainAfterExit = true;
          ExecStart = "${pkgs.coreutils}/bin/true";
          ExecStop = "${pkgs.coreutils}/bin/sleep 10";
        };
      };
      # The test starts it itself, so that what it finds is predictable.
      systemd.timers.firn-users-recheck.enable = false;

      services.firn.web.enable = true;
      services.firn.authentik = {
        enable = true;
        url = "http://auth.example.com";
        dashboard.domain = "auth.example.com";
        secrets.AUTHENTIK_SECRET_KEY = "/run/test-secrets/ak-secret";
        bootstrap = {
          email = "admin@example.com";
          passwordFile = "/run/test-secrets/ak-admin";
          tokenFile = "/run/test-secrets/ak-token";
        };
        groups = {
          ops = {
            admin = true;
            gidNumber = 20100;
          };
          readers.gidNumber = 20101;
        };
        users = { inherit alice bob; } // builtIns // {
          firn_admin.passwordFile = "/run/test-secrets/firn-admin";
        };
        reservedUsernames = [ "alerts" ];
        oidcClients.notes = {
          clientSecretFile = "/run/test-secrets/notes";
          redirectUris = [ "https://notes.example.com/cb" ];
          groups = [ "readers" ];
        };
      };

      specialisation = {
        adopt = with' {
          inherit alice bob dave;
          carol = {
            id = ids.carol;
            uidNumber = uids.carol;
            groups = [ "readers" ];
          };
        };
        no-bob = with' { inherit alice; };
        no-bob-slow.configuration = {
          imports = [ (with' { inherit alice; }).configuration ];
          systemd.services.slow-to-stop.environment.SPEC = lib.mkForce "no-bob-slow";
        };
        nobody = with' { };
        nobody-limited.configuration =
          { config, ... }:
          {
            services.firn.authentik = {
              users = lib.mkForce (builtIns // shippedUsers config);
              maxUserRemovals = 1;
            };
          };
        ghost = with' {
          inherit alice bob;
          ghost = {
            id = ids.ghost;
            uidNumber = uids.ghost;
            builtIn = true;
          };
        };
        new-id = with' {
          inherit alice;
          bob = bob // {
            id = ids.carol;
          };
        };
        # The first number firn gives, already someone else's.
        taken-number = with' {
          inherit bob;
          alice = alice // {
            uidNumber = 30000;
          };
        };
        # Each takes the name the other one frees.
        renamed = with' {
          alicia = alice;
          alice = bob;
        };
        mfa.configuration.services.firn.authentik.mfa = {
          enforce = true;
          methods = [ "totp" ];
        };
        admin-readers.configuration.services.firn.authentik.groups.readers.admin = true;
        admin-team.configuration.services.firn.authentik.groups.team = {
          admin = true;
          gidNumber = 20102;
        };
      };
    };

  testScript =
    { nodes, ... }:
    ''
      import json

      api = "http://127.0.0.1:9000/api/v3"
      auth = "-H 'Authorization: Bearer test-api-token-0123456789' -H 'Content-Type: application/json'"
      top = "${nodes.machine.system.build.toplevel}"
      ids = json.loads('${builtins.toJSON ids}')
      uids = json.loads('${builtins.toJSON uids}')

      def get(path):
        return json.loads(machine.succeed(f"curl -sf {auth} '{api}{path}'"))

      def call(method, path, body=None, base=api, code=False):
        data = f"-d '{json.dumps(body)}'" if body is not None else ""
        if code:
          return machine.succeed(f"curl -s -o /tmp/out -w '%{{http_code}}' -X {method} {auth} {data} '{base}{path}'")
        out = machine.succeed(f"curl -sf -X {method} {auth} {data} '{base}{path}'")
        return json.loads(out) if out else None

      def user(name):
        found = get(f"/core/users/?username={name}")["results"]
        return found[0] if found else None

      def groups(name):
        return sorted(g["name"] for g in user(name)["groups_obj"])

      def group(name):
        found = get(f"/core/groups/?include_users=false&name={name}")["results"]
        return found[0] if found else None

      def patch(username_, **body):
        call("PATCH", f"/core/users/{user(username_)["pk"]}/", body)

      def join(g, name):
        call("POST", f"/core/groups/{group(g)['pk']}/add_user/", {"pk": user(name)["pk"]})

      def add(username_, **body):
        call("POST", "/core/users/", {"username": username_, "name": username_, "is_active": True, **body})

      def password_ok(name, password):
        # The login flow's password stage, through the API.
        machine.succeed("rm -f /tmp/jar")
        flow = "http://127.0.0.1:9000/api/v3/flows/executor/default-authentication-flow/?query="
        curl = "curl -sfL -c /tmp/jar -b /tmp/jar -H 'Content-Type: application/json'"
        machine.succeed(f"{curl} '{flow}'")
        out = machine.succeed(f"""{curl} -d '{json.dumps({"component": "ak-stage-identification", "uid_field": name})}' '{flow}'""")
        if json.loads(out)["component"] == "ak-stage-password":
          out = machine.succeed(f"""{curl} -d '{json.dumps({"component": "ak-stage-password", "password": password})}' '{flow}'""")
        # Right password: signed in, or stopped after it for not being a member.
        return "xak-flow-redirect" in out or "can't sign in yet" in out

      def session(path, jar="/tmp/jar"):
          return machine.succeed(f"curl -s -o /dev/null -w '%{{http_code}}' -b {jar} '{api}{path}'")

      def settings(**fields):
          # The person's own settings form, as the session in /tmp/jar.
          flow = f"{api}/flows/executor/default-user-settings-flow/?query="
          curl = "curl -sL -c /tmp/jar -b /tmp/jar -H 'Content-Type: application/json'"
          form = json.loads(machine.succeed(f"{curl} '{flow}'"))
          assert form["component"] == "ak-stage-prompt", form
          body = {f["field_key"]: f.get("initial_value", "") for f in form["fields"]}
          body.update(component="ak-stage-prompt", **fields)
          csrf = machine.succeed("awk '$6 == \"authentik_csrf\" {print $7}' /tmp/jar").strip()
          return machine.succeed(f"{curl} -H 'X-authentik-CSRF: {csrf}' -d '{json.dumps(body)}' '{flow}'")

      def apply(ok=True):
        status, _ = machine.execute("systemctl start firn-users.service")
        assert (status == 0) == ok, machine.succeed("journalctl -u firn-users -n 30 --no-pager")
        return machine.succeed("journalctl _SYSTEMD_INVOCATION_ID=$(systemctl show -P InvocationID firn-users) -o cat | grep -v '^{' || true")

      def switch(spec="", ok=True):
        path = f"{top}/specialisation/{spec}" if spec else top
        status, out = machine.execute(f"{path}/bin/switch-to-configuration test 2>&1")
        assert (status == 0) == ok, out
        machine.wait_until_succeeds("curl -sf http://127.0.0.1:9000/-/health/ready/", timeout=300)
        return machine.succeed("journalctl _SYSTEMD_INVOCATION_ID=$(systemctl show -P InvocationID firn-users) -o cat | grep -v '^{' || true")

      machine.wait_for_unit("authentik.service")
      machine.wait_for_open_port(9000, timeout=600)
      machine.wait_until_succeeds("systemctl show -P Result firn-users | grep -x success && journalctl -u firn-users -o cat | grep 'user bob: created'", timeout=600)
      machine.wait_for_unit("nginx.service")
      # The token is made on the worker's first run.
      machine.wait_until_succeeds(f"curl -sf {auth} {api}/core/users/me/", timeout=300)
      machine.wait_until_succeeds(f"curl -sfL -H 'Content-Type: application/json' '{api}/flows/executor/default-authentication-flow/?query='", timeout=300)

      with subtest("declared people and groups exist as declared"):
        a, b = user("alice"), user("bob")
        assert a["email"] == "alice@example.com" and a["name"] == "Alice" and a["is_active"], a
        assert a["attributes"]["upn"] == ids["alice"] and a["attributes"]["nixos-firn-managed"] is True, a
        assert a["attributes"]["goauthentik.io/user/can-change-username"] is False, a
        assert a["attributes"]["goauthentik.io/user/can-change-email"] is False, a
        assert "goauthentik.io/user/can-change-email" not in b["attributes"], b
        assert groups("alice") == ["ops", "readers"] and groups("bob") == ["firn_members", "readers"]
        assert a["is_superuser"] and not b["is_superuser"], a
        assert group("ops")["is_superuser"] and not group("readers")["is_superuser"]
        assert password_ok("alice", "alice-initial-pw-1")
        assert not password_ok("alice", "wrong-password")

      with subtest("apps limited to a declared group are set up"):
        machine.wait_for_unit("firn-authentik-gate-groups.service", timeout=300)
        app = get("/core/applications/notes/")
        assert [x["group_obj"]["name"] for x in get(f"/policies/bindings/?target={app['pk']}")["results"]] == ["readers"]

      with subtest("people Authentik made itself get an ID too"):
        # akadmin may come after firn-users' first run.
        apply()
        assert user("akadmin")["attributes"].get("upn"), user("akadmin")

      with subtest("a second run changes nothing"):
        # Authentik's blueprints for its own groups may apply after the
        # first run and take their numbers away: one run puts them back.
        apply()
        out = apply()
        assert "user" not in out and "group" not in out, out

      def number(name, kind="user"):
        found = user(name) if kind == "user" else group(name)
        return found["attributes"].get("uidNumber" if kind == "user" else "gidNumber")

      with subtest("uid and gid numbers: config's, and everyone else's given"):
        assert number("alice") == "20001" and number("monitor") == "20005", user("alice")
        assert number("readers", "group") == "20101" and number("ops", "group") == "20100"
        assert number("firn_members", "group") == "29001" and number("firn_inviters", "group") == "29002"
        # Authentik's own: given from 30000, as text, each once.
        given = [number("akadmin"), number("authentik%20Admins", "group")]
        assert all(isinstance(n, str) and int(n) >= 30000 for n in given), given
        assert len(set(given)) == len(given), given
        shown = machine.succeed("firn-users show alice")
        assert "uidNumber = 20001;" in shown, shown
        shown = machine.succeed("firn-users show-group ops")
        assert "gidNumber = 20100;" in shown and "admin = true;" in shown, shown
        assert "\t20001" in machine.succeed("firn-users list")

      with subtest("a pinned number is put back, a given one is kept"):
        patch("alice", attributes={**user("alice")["attributes"], "uidNumber": "25000"})
        call("PATCH", f"/core/groups/{group('readers')['pk']}/", {"attributes": {"gidNumber": "25001"}})
        out = apply()
        assert "user alice: attributes set from config" in out and number("alice") == "20001", out
        assert "group readers: gidNumber 20101 set from config (was 25001)" in out, out
        assert number("readers", "group") == "20101"
        before = number("akadmin")
        apply()
        assert number("akadmin") == before

      with subtest("a given number that went missing is the same one again"):
        # As Authentik's blueprints do to its own groups: all attributes set.
        name = "authentik%20Read-only"
        before = number(name, "group")
        assert before and int(before) >= 30000, before
        call("PATCH", f"/core/groups/{group(name)['pk']}/", {"attributes": {"notes": "from the blueprint"}})
        assert number(name, "group") is None
        out = apply()
        assert f"group authentik Read-only: gidNumber {before} was gone, put back" in out, out
        assert number(name, "group") == before

      with subtest("numbers are never given twice"):
        add("zed")
        apply()
        zed = int(number("zed"))
        call("DELETE", f"/core/users/{user('zed')['pk']}/")
        add("yan")
        out = apply()
        assert int(number("yan")) > zed, out
        # Someone made with a number as a plain integer: kept, as text.
        add("xia", attributes={"uidNumber": 30999})
        assert "user xia: uidNumber 30999 stored as text" in apply()
        assert number("xia") == "30999"

      with subtest("a number firn gave someone else is refused in config"):
        out = switch("taken-number", ok=False)
        assert "user alice: uidNumber 30000 was given to" in out, out
        assert number("alice") == "20001"
        switch()

      with subtest("two holding one number is reported"):
        patch("yan", attributes={**user("yan")["attributes"], "uidNumber": "20002"})
        out = apply(ok=False)
        assert "uid/gid number 20002 is held by bob and yan" in out, out
        patch("yan", attributes={**user("yan")["attributes"], "uidNumber": "31999"})
        apply()
        call("DELETE", f"/core/users/{user('yan')['pk']}/")
        call("DELETE", f"/core/users/{user('xia')['pk']}/")

      def password_hash(name):
        return machine.succeed(f"sudo -u postgres psql -At authentik -c \"select password from authentik_core_user where username = '{name}'\"").strip()

      with subtest("built-in accounts: there from the start, password always the file's"):
        m, sp = user("monitor"), user("spare")
        assert m["attributes"]["upn"] == ids["monitor"] and groups("monitor") == ["readers"], m
        assert sp["attributes"]["upn"] == ids["spare"] and sp["is_active"], sp
        assert password_ok("monitor", "monitor-pw-1")
        assert password_hash("spare").startswith("!"), "spare has a usable password"
        call("POST", f"/core/users/{m['pk']}/set_password/", {"password": "changed-elsewhere-1"})
        call("POST", f"/core/users/{sp['pk']}/set_password/", {"password": "changed-elsewhere-2"})
        out = apply()
        assert "user monitor: password set from its file" in out and "user spare: no passwordFile, so no password" in out, out
        assert password_ok("monitor", "monitor-pw-1") and not password_ok("monitor", "changed-elsewhere-1")
        assert password_hash("spare").startswith("!")
        assert "password" not in apply()

      with subtest("a built-in account: locks kept, recreated with its ID and password"):
        patch("monitor", is_active=False)
        apply()
        assert not user("monitor")["is_active"]
        machine.succeed("firn-users unlock monitor")
        call("DELETE", f"/core/users/{user('monitor')['pk']}/")
        out = apply()
        assert "user monitor: was deleted, recreated with the same ID" in out and "reset link" not in out, out
        m = user("monitor")
        assert m["attributes"]["upn"] == ids["monitor"] and groups("monitor") == ["readers"] and m["is_active"], m
        assert password_ok("monitor", "monitor-pw-1")

      with subtest("a built-in account is never taken over"):
        add("ghost")
        out = switch("ghost", ok=False)
        assert "user ghost: a built-in account, but ghost already has" in out, out
        assert "nixos-firn-managed" not in user("ghost")["attributes"]
        call("DELETE", f"/core/users/{user('ghost')['pk']}/")
        out = apply()
        assert "user ghost: created" in out, out
        assert user("ghost")["attributes"]["upn"] == ids["ghost"]
        switch()
        assert not user("ghost")["is_active"]

      with subtest("a reserved username can't be had by anyone"):
        add("Alerts")
        out = apply(ok=False)
        assert "user Alerts: the username is reserved" in out, out
        call("DELETE", f"/core/users/{user('Alerts')['pk']}/")
        apply()

      with subtest("what firn ships: firn_admin, the superuser, with fixed values"):
        a = user("firn_admin")
        assert a["attributes"]["upn"] == "4296200c-b0c5-4f88-8d7f-fae0cc437343" and number("firn_admin") == "29000", a
        assert groups("firn_admin") == ["authentik Admins"] and a["is_superuser"], a
        assert password_ok("firn_admin", "firn-admin-pw-1")
        patch("firn_admin", name="someone else")
        call("POST", f"/core/groups/{group('readers')['pk']}/add_user/", {"pk": a["pk"]})
        apply()
        assert groups("firn_admin") == ["authentik Admins"], groups("firn_admin")

      with subtest("names starting with firn are firn's alone"):
        add("Firnhaber")
        out = apply(ok=False)
        assert "user Firnhaber: names starting with firn" in out, out
        call("DELETE", f"/core/users/{user('Firnhaber')['pk']}/")
        call("POST", "/core/groups/", {"name": "firn-team"})
        out = apply(ok=False)
        assert "group firn-team: names starting with firn" in out, out
        call("DELETE", f"/core/groups/{group('firn-team')['pk']}/")
        apply()

      with subtest("roles given in Authentik are reported, once"):
        machine.succeed(
          "ak shell -c \"from authentik.rbac.models import Role; from authentik.core.models import User, Group;"
          " r = Role.objects.create(name='helpdesk'); User.objects.get(username='alice').roles.add(r);"
          " Group.objects.get(name='readers').roles.add(r);"
          " User.objects.get(username='bob').assign_perms_to_managed_role('authentik_core.view_user')\" >/dev/null 2>&1"
        )
        out = apply()
        assert 'NOTE user alice: role "helpdesk", in Authentik' in out, out
        assert 'NOTE group readers: role "helpdesk", in Authentik; its members have it' in out, out
        assert "NOTE user bob: permissions given directly, in Authentik" in out, out
        assert "NOTE" not in apply()
        listed = machine.succeed("firn-users list")
        assert "Given in Authentik, not by config:" in listed and "user bob: permissions given directly" in listed, listed
        machine.succeed("ak shell -c \"from authentik.rbac.models import Role; Role.objects.filter(name='helpdesk').delete()\" >/dev/null 2>&1")
        apply()
        listed = machine.succeed("firn-users list")
        assert "helpdesk" not in listed and "user bob: permissions given directly" in listed, listed

      with subtest("what config owns is put back, the password isn't touched"):
        call("POST", f"/core/users/{user('alice')['pk']}/set_password/", {"password": "alice-own-password-22"})
        call("POST", "/core/groups/", {"name": "extra"})
        patch("alice", email="other@example.com", name="Other")
        a = user("alice")
        patch("alice", username="ali")
        call("PATCH", f"/core/users/{a['pk']}/", {"attributes": {"upn": "x", "theirs": "kept"}})
        join("extra", "ali")
        call("POST", f"/core/groups/{group('readers')['pk']}/remove_user/", {"pk": a["pk"]})
        apply()
        a = user("alice")
        assert a and a["email"] == "alice@example.com" and a["name"] == "Alice", a
        assert a["attributes"]["upn"] == ids["alice"] and a["attributes"]["theirs"] == "kept", a
        assert groups("alice") == ["ops", "readers"], groups("alice")
        assert password_ok("alice", "alice-own-password-22") and not password_ok("alice", "alice-initial-pw-1")
        # Config doesn't set bob's address or display name: theirs.
        patch("bob", email="bob@example.com", name="Robert")
        apply()
        assert user("bob")["email"] == "bob@example.com" and user("bob")["name"] == "Robert"

      with subtest("people can't change what config owns, and can change the rest"):
        assert password_ok("alice", "alice-own-password-22")
        for field in ({"username": "ally"}, {"name": "Ally"}, {"email": "ally@example.com"}):
          out = settings(**field)
          assert "response_errors" in out, out
        a = user("alice")
        assert (a["username"], a["name"], a["email"]) == ("alice", "Alice", "alice@example.com"), a
        call("POST", f"/core/users/{user('bob')['pk']}/set_password/", {"password": "bob-own-password-22"})
        assert password_ok("bob", "bob-own-password-22")
        out = settings(name="Bobby")
        assert user("bob")["name"] == "Bobby", out
        out = settings(username="bobby")
        assert user("bob") and not user("bobby"), out

      with subtest("removing someone ends their sessions"):
        assert session("/core/users/me/") == "200"
        switch("no-bob")
        assert session("/core/users/me/") == "403"
        assert not password_ok("bob", "bob-own-password-22")
        switch()
        assert password_ok("bob", "bob-own-password-22")

      with subtest("firn-users waits for the timer's run, then runs itself"):
        machine.succeed("systemctl start --no-block firn-users-recheck.service")
        machine.wait_until_succeeds("systemctl show -P SubState firn-users-recheck | grep -x start")
        machine.succeed("systemctl kill -s STOP firn-users-recheck.service")
        before = machine.succeed("systemctl show -P InvocationID firn-users")
        machine.succeed("systemctl start --no-block firn-users.service")
        machine.sleep(3)
        assert machine.succeed("systemctl show -P ActiveState firn-users").strip() == "inactive"
        machine.succeed("systemctl kill -s CONT firn-users-recheck.service")
        machine.succeed("systemctl start firn-users.service")
        assert machine.succeed("systemctl show -P InvocationID firn-users") != before
        assert machine.succeed("systemctl show -P Result firn-users-recheck").strip() == "success"

      with subtest("a switch applies its own config, whenever the timer fires"):
        # The timer firing while the switch is stopping units: the recheck
        # would be the old unit, and what it wanted (as firn-users.timer once
        # did) would be started old too, with the switch's start joining it.
        machine.succeed("systemd-run --on-active=3 --timer-property=AccuracySec=100ms systemctl start --no-block firn-users-recheck.service")
        out = switch("no-bob-slow")
        # It fired before systemd read the new units, and was skipped.
        fired = machine.succeed("journalctl -b -o cat --no-pager | grep -E '^(Reloading\\.\\.\\.|firn-users-recheck.service: Skipped due to)' | tail -n 2")
        assert fired.index("Skipped") < fired.index("Reloading"), fired
        assert "user bob: no longer declared, disabled" in out, out
        assert not user("bob")["is_active"]
        switch()
        assert user("bob")["is_active"]

      with subtest("a lock is never undone, except by root"):
        patch("alice", is_active=False)
        apply()
        switch("no-bob")
        switch()
        assert not user("alice")["is_active"]
        assert user("bob")["is_active"]
        assert "alice\tconfig\tdisabled" in machine.succeed("firn-users list")
        machine.succeed("firn-users unlock alice")
        assert user("alice")["is_active"]
        assert machine.execute("firn-users unlock alice")[0] != 0
        assert machine.execute("firn-users unlock nobody")[0] != 0

      with subtest("groups keep their name, admin rights and existence"):
        add("eve", email="eve@example.com")
        join("readers", "eve")
        call("PATCH", f"/core/groups/{group('readers')['pk']}/", {"name": "lookers", "is_superuser": True})
        call("PATCH", f"/core/groups/{group('lookers')['pk']}/", {"parents": [group("ops")["pk"]]})
        out = apply()
        assert "taken out of ops" in out, out
        assert not group("readers")["is_superuser"] and not group("lookers")
        assert groups("eve") == ["readers"] and not user("eve")["is_superuser"]
        call("DELETE", f"/core/groups/{group('readers')['pk']}/")
        out = apply()
        assert "group readers: was deleted, recreated" in out, out
        assert groups("bob") == ["firn_members", "readers"] and groups("eve") == []

      with subtest("an ID can't be given to a second person"):
        assert call("PATCH", f"/core/users/{user('eve')['pk']}/", {"attributes": {"upn": ids["bob"]}}, code=True) == "400"
        out = machine.succeed(f"""sudo -u postgres psql -At authentik -c "update authentik_core_user set attributes = '{{\\"upn\\": \\"{ids['bob']}\\"}}' where username = 'eve'" """)
        out = apply(ok=False)
        assert "eve has the ID" in out, out
        call("PATCH", f"/core/users/{user('eve')['pk']}/", {"attributes": {"nixos-firn-managed": True}})
        assert "marker removed" in apply()
        # Bob's ID taken back, and a new one of her own.
        eve = user("eve")["attributes"]
        assert sorted(eve) == ["uidNumber", "upn"] and eve["upn"] != ids["bob"], eve

      with subtest("a taken address is reported, the rest still applies"):
        machine.succeed("""sudo -u postgres psql -At authentik -c "update authentik_core_user set email = 'ALICE@example.com' where username = 'eve'" """)
        patch("alice", email="elsewhere@example.com")
        join("extra", "alice")
        out = apply(ok=False)
        assert "the email address alice@example.com is eve" in out, out
        assert groups("alice") == ["ops", "readers"]
        patch("eve", email="eve@example.com")
        apply()
        assert user("alice")["email"] == "alice@example.com"

      with subtest("deleting what config declares is refused in the UI"):
        ui = "http://auth.example.com/api/v3"
        assert call("DELETE", f"/core/users/{user('bob')['pk']}/", base=ui, code=True) == "403"
        assert "NixOS configuration" in machine.succeed("cat /tmp/out")
        assert call("DELETE", f"/core/groups/{group('readers')['pk']}/", base=ui, code=True) == "403"
        assert call("DELETE", f"/core/groups/{group('extra')['pk']}/", base=ui, code=True) == "204"
        assert call("PATCH", f"/core/users/{user('eve')['pk']}/", {"name": "Eve"}, base=ui, code=True) == "200"
        assert call("DELETE", f"/core/users/{user('eve')['pk']}/", base=ui, code=True) == "204"
        assert user("bob") and group("readers")

      with subtest("deleted another way: recreated, same ID, no password, lock kept"):
        patch("bob", is_active=False)
        apply()
        call("DELETE", f"/core/users/{user('bob')['pk']}/")
        out = apply()
        assert "recreated with the same ID and no password" in out, out
        b = user("bob")
        assert b["attributes"]["upn"] == ids["bob"] and groups("bob") == ["firn_members", "readers"], b
        assert b["attributes"]["uidNumber"] == str(uids["bob"]), b
        assert not b["is_active"]
        machine.succeed("firn-users unlock bob")
        assert not password_ok("bob", "bob-initial-pw-1")

      with subtest("someone who exists is taken over only when everything matches"):
        add("carol", email="carol@example.com")
        # His uidNumber set by an admin, as config will have it.
        add("dave", email="dave@example.com", attributes={"upn": ids["dave"], "uidNumber": str(uids["dave"])})
        patch("dave", name="Dave")
        out = switch("adopt", ok=False)
        assert "user carol: not created: the username is carol" in out, out
        assert "user dave: not taken over" in out and "the groups are none" in out, out
        assert "nixos-firn-managed" not in user("carol")["attributes"]
        # She has an ID of her own by now, so she can be declared with it.
        shown = machine.succeed("firn-users show carol")
        assert f'id = "{user("carol")["attributes"]["upn"]}";' in shown and ids["carol"] not in shown, shown
        join("readers", "dave")
        out = apply(ok=False)
        assert "user dave: existed and matches, now declared" in out and "carol" in out, out
        assert user("dave")["attributes"]["nixos-firn-managed"] is True
        shown = machine.succeed("firn-users show dave")
        assert f'id = "{ids["dave"]}";' in shown and 'groups = [ "readers" ];' in shown, shown

      with subtest("removed: disabled, nothing else changes; declared again: back"):
        out = switch()
        assert "user dave: no longer declared, disabled; still in: readers" in out, out
        d = user("dave")
        assert not d["is_active"] and groups("dave") == ["readers"], d
        assert d["attributes"]["nixos-firn-managed"].startswith("removed "), d
        assert d["attributes"]["upn"] == ids["dave"] and d["email"] == "dave@example.com", d
        switch("adopt", ok=False)
        assert user("dave")["is_active"] and user("dave")["attributes"]["nixos-firn-managed"] is True

      with subtest("removed, then enabled by an admin: theirs, as they were"):
        switch()
        patch("dave", is_active=True)
        out = apply()
        assert "managed there now" in out, out
        d = user("dave")
        assert d["is_active"] and groups("dave") == ["readers"], d
        assert d["attributes"] == {"upn": ids["dave"], "uidNumber": str(uids["dave"])}, d
        apply()
        assert user("dave")["is_active"]
        out = switch("adopt", ok=False)
        assert "user dave: existed and matches" in out, out

      with subtest("someone removed can be deleted in the UI"):
        switch()
        assert call("DELETE", f"/core/users/{user('dave')['pk']}/", base=ui, code=True) == "204"
        apply()
        assert not user("dave")

      with subtest("too many removals at once: nobody is disabled"):
        out = switch("nobody-limited", ok=False)
        assert "more than maxUserRemovals (1)" in out, out
        assert user("alice")["is_active"] and user("bob")["is_active"]

      with subtest("a changed ID is refused and locks nobody out"):
        out = switch("new-id", ok=False)
        assert "the ID in config changed" in out, out
        assert user("bob")["is_active"] and user("bob")["attributes"]["upn"] == ids["bob"]

      with subtest("renames are recognized by ID, also into a name that gets free"):
        apk, bpk = user("alice")["pk"], user("bob")["pk"]
        switch("renamed")
        assert user("alicia")["pk"] == apk and user("alice")["pk"] == bpk and not user("bob")
        assert user("alice")["attributes"]["upn"] == ids["bob"]

      with subtest("an existing group with strangers isn't made an admin group"):
        add("mallory")
        call("POST", "/core/groups/", {"name": "team"})
        join("team", "mallory")
        out = switch("admin-team", ok=False)
        assert "would make admins of people" in out and "mallory" in out, out
        assert not group("team")["is_superuser"] and not user("mallory")["is_superuser"]
        # The same inside a group within it, and for a group declared before.
        call("POST", f"/core/groups/{group('team')['pk']}/remove_user/", {"pk": user("mallory")["pk"]})
        call("POST", "/core/groups/", {"name": "inner", "parents": [group("team")["pk"]]})
        join("inner", "mallory")
        out = apply(ok=False)
        assert "would make admins of people" in out, out
        call("DELETE", f"/core/groups/{group('inner')['pk']}/")
        # Made in the UI, it was given a number; config says another.
        assert "group team: not taken over, its gidNumber is 3" in out, out
        call("PATCH", f"/core/groups/{group('team')['pk']}/", {"attributes": {"gidNumber": "20102"}})
        assert "existed, now declared" in apply() and group("team")["is_superuser"]
        join("readers", "mallory")
        out = switch("admin-readers", ok=False)
        assert "would make admins of people" in out and not group("readers")["is_superuser"], out
        assert groups("alice") == ["ops", "readers"]
        call("POST", f"/core/groups/{group('readers')['pk']}/remove_user/", {"pk": user("mallory")["pk"]})
        apply()
        assert group("readers")["is_superuser"]
        # An admin group's other members are the admins' business.
        join("readers", "mallory")
        call("PATCH", f"/core/groups/{group('readers')['pk']}/", {"is_superuser": False})
        apply()
        assert group("readers")["is_superuser"] and user("mallory")["is_superuser"]
        assert user("bob")

      with subtest("the last person removed from config is disabled too"):
        out = switch("nobody")
        assert not user("alice")["is_active"] and not user("bob")["is_active"]
        switch()
        assert user("alice")["is_active"] and user("bob")["is_active"]
        assert user("mallory")["is_active"] and user("akadmin")["is_active"]

      with subtest("root gets in with a recovery link, MFA enforced"):
        assert password_ok("akadmin", "akadmin-password-1")
        switch("mfa")
        machine.wait_until_succeeds(f"curl -sf {auth} '{api}/managed/blueprints/?name=firn-mfa' | jq -e '.results[0].status == \"successful\"'", timeout=300)
        assert not password_ok("akadmin", "akadmin-password-1"), "MFA isn't enforced"
        link = machine.succeed("ak create_recovery_key 10 akadmin 2>/dev/null | grep -o '/recovery/use-token/[^ ]*'").strip()
        machine.succeed(f"rm -f /tmp/jar; curl -s -o /dev/null -c /tmp/jar -b /tmp/jar 'http://127.0.0.1:9000{link}'")
        assert session("/core/users/me/") == "200" and session("/core/users/") == "200"

      with subtest("no password in the store, on a command line or in the journal"):
        machine.fail("grep -rlE 'alice-initial|bob-initial|monitor-pw' /etc/systemd/system/ ${nodes.machine.system.build.toplevel}/etc 2>/dev/null")
        machine.fail("journalctl | grep -E 'alice-initial-pw|bob-initial-pw|monitor-pw' | grep -v test-secrets")
    '';
}
