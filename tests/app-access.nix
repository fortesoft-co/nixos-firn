# services.firn.appAccess against made-up apps, with the members files
# written by the test, so neither a real app nor Authentik is needed:
# "notes" keeps accounts in SQLite and uses the built-in SQL adapter (found
# by ID, every op); "media" has a command adapter that finds people by
# username and can only revoke sessions. "drafts" is notes' twin left in
# the default dry run; "notespg" is notes on postgres.
#
# Covered: blocking people outside the groups and lifting only our own
# blocks; any one of several groups is enough; admins are allowed; an
# admin's block stays; accounts made inside the app are never touched, and
# reported once; which blocks are firn's carries over from
# services.firn.accounts; the per-run block limit; a missing members file
# changes nothing; a failed step doesn't stop held names; dry run changes
# nothing; the SQL adapter on sqlite3 and postgres.
# With Authentik writing the lists: tests/app-access-authentik.nix.
{ pkgs, self }:
let
  schema = pkgs.writeText "notes.sql" ''
    CREATE TABLE accounts (id INTEGER PRIMARY KEY, name TEXT, sso_id TEXT,
                           disabled INTEGER DEFAULT 0, sessions INTEGER DEFAULT 1);
    CREATE TABLE orgs (name TEXT);
    INSERT INTO accounts (id, name, sso_id) VALUES
      (1, 'alice', 'id-alice'), (2, 'bob', 'id-bob'), (3, 'carol', 'id-carol'),
      (4, 'admin', NULL), (7, 'boss', 'id-boss');
    INSERT INTO accounts (id, name, sso_id, disabled) VALUES
      (5, 'dave', 'id-dave', 1), (6, 'erin', 'id-erin', 1);
    INSERT INTO orgs VALUES ('acme');
  '';

  notesSql = database: {
    identity = "subject";
    inherit database;
    queries = {
      list = "SELECT id, name, sso_id, disabled FROM accounts";
      names = "SELECT name FROM accounts UNION SELECT name FROM orgs";
      block = "UPDATE accounts SET disabled = 1 WHERE id = :id";
      unblock = "UPDATE accounts SET disabled = 0 WHERE id = :id";
      revoke = "UPDATE accounts SET sessions = 0 WHERE id = :id";
    };
  };

  mediaAdapter = pkgs.writers.writePython3 "media-adapter" { flakeIgnore = [ "E501" ]; } ''
    import json
    import os
    import sys

    DB = "/var/lib/media/users.json"
    op = sys.argv[1]
    users = json.load(open(DB))


    def out(o):
        print(json.dumps(o))


    if op == "describe":
        out({"protocol": 1, "identity": "name", "ops": ["revoke"]})
    elif op == "list":
        if os.path.exists("/run/test/media-fail-list"):
            sys.exit("list: the app is down")
        out({"accounts": [{"id": u["id"], "name": u["name"],
                           "subjects": [u["name"]] if u["linked"] else []}
                          for u in users]})
    elif op == "names":
        out({"names": [u["name"] for u in users]})
    elif op == "revoke":
        for u in users:
            if u["id"] == sys.argv[2]:
                u["sessions"] = 0
        json.dump(users, open(DB, "w"))
        out({})
    else:
        sys.exit("unknown op")
  '';

  mediaUsers = pkgs.writeText "users.json" (
    builtins.toJSON [
      {
        id = "m1";
        name = "Alice";
        linked = true;
        sessions = 3;
      }
      {
        id = "m2";
        name = "carol";
        linked = true;
        sessions = 2;
      }
      {
        id = "m3";
        name = "guest";
        linked = false;
        sessions = 1;
      }
    ]
  );

  common = {
    groups = [
      "users"
      "editors"
    ];
    membersDir = "/run/test/members";
    after = [ "test-setup.service" ];
  };
in
pkgs.testers.runNixOSTest {
  name = "firn-app-access";

  nodes.machine =
    { config, pkgs, ... }:
    {
      imports = [ self.nixosModules.appAccess ];

      environment.systemPackages = [
        pkgs.sqlite
        pkgs.python3
      ];
      users.users.notes = {
        isSystemUser = true;
        group = "notes";
      };
      users.groups.notes = { };

      services.postgresql = {
        enable = true;
        ensureDatabases = [ "notes" ];
        ensureUsers = [
          {
            name = "notes";
            ensureDBOwnership = true;
          }
        ];
      };
      systemd.services.test-setup = {
        after = [ "postgresql-setup.service" ];
        requires = [ "postgresql-setup.service" ];
        wantedBy = [ "multi-user.target" ];
        serviceConfig = {
          Type = "oneshot";
          RemainAfterExit = true;
        };
        path = [
          pkgs.sqlite
          pkgs.util-linux
          config.services.postgresql.package
        ];
        script = ''
          install -d -m 0755 /run/test/members /run/held-names
          printf 'id-alice alice\nid-dave dave\nid-erin erin\n' > /run/test/members/users
          printf 'id-bob bob\n' > /run/test/members/editors
          printf 'id-boss boss\n' > /run/test/admins
          install -d -o notes -g notes /var/lib/notes /var/lib/drafts
          for db in notes drafts; do
            rm -f /var/lib/$db/$db.db
            sqlite3 /var/lib/$db/$db.db < ${schema}
            chown notes:notes /var/lib/$db/$db.db
          done
          runuser -u notes -- psql -q -v ON_ERROR_STOP=1 notes -c 'DROP TABLE IF EXISTS accounts, orgs' -f ${schema}
          install -d /var/lib/media
          install -m 0644 ${mediaUsers} /var/lib/media/users.json
          # Left by services.firn.accounts: erin's block is firn's.
          install -d -m 0700 /var/lib/firn-accounts/notes
          echo '{"blocked": ["6"]}' > /var/lib/firn-accounts/notes/state.json
        '';
      };

      services.firn.appAccess = {
        notes = common // {
          adminsFile = "/run/test/admins";
          heldNamesFile = "/run/held-names/notes";
          adapter.sql = notesSql {
            type = "sqlite3";
            path = "/var/lib/notes/notes.db";
          };
          serviceConfig = {
            User = "notes";
            Group = "notes";
            ReadWritePaths = [ "/var/lib/notes" ];
          };
          maxBlocksPerRun = 2;
          dryRun = false;
        };
        drafts = common // {
          heldNamesFile = null;
          adapter.sql = notesSql {
            type = "sqlite3";
            path = "/var/lib/drafts/drafts.db";
          };
          serviceConfig = {
            User = "notes";
            Group = "notes";
            ReadWritePaths = [ "/var/lib/drafts" ];
          };
        };
        # The same app on postgres: peer authentication over the socket, as
        # the unit's own user.
        notespg = common // {
          adminsFile = "/run/test/admins";
          heldNamesFile = "/run/held-names/notespg";
          adapter.sql = notesSql {
            type = "postgres";
            user = "notes";
            name = "notes";
          };
          serviceConfig = {
            User = "notes";
            Group = "notes";
          };
          after = [
            "test-setup.service"
            "postgresql-setup.service"
          ];
          dryRun = false;
        };
        media = common // {
          heldNamesFile = "/run/held-names/media";
          adapter.command = "${mediaAdapter}";
          # The adapter keeps its "database" as root's file.
          serviceConfig = {
            User = "root";
            Group = "root";
            ReadWritePaths = [ "/var/lib/media" ];
          };
          dryRun = false;
        };
      };
    };

  testScript = ''
    import json

    def notes(sql, db="notes"):
        return machine.succeed(f"sqlite3 /var/lib/{db}/{db}.db \"{sql}\"").strip()

    def disabled(name, db="notes"):
        return notes(f"SELECT disabled FROM accounts WHERE name = '{name}'", db) == "1"

    def media():
        return {u["name"]: u for u in json.loads(machine.succeed("cat /var/lib/media/users.json"))}

    def rerun(unit):
        # The first start joins a run a path unit may have begun; the
        # second is a fresh one. Its exit status is the run's.
        machine.execute(f"systemctl start {unit}")
        return machine.execute(f"systemctl start {unit}")[0]

    def journal(unit):
        return machine.succeed(f"journalctl -u {unit} -o cat")

    def state(app):
        return json.loads(machine.succeed(f"cat /var/lib/firn-app-access/{app}/state.json"))

    machine.wait_for_unit("multi-user.target")
    for app in ("notes", "drafts", "notespg", "media"):
        machine.wait_until_succeeds(f"journalctl -u firn-app-access-{app} -o cat | grep -E 'blocked|dry run|failed'", timeout=60)

    with subtest("people outside the groups are blocked and their sessions revoked"):
        assert disabled("carol")
        assert notes("SELECT sessions FROM accounts WHERE name = 'carol'") == "0"
        assert not disabled("alice")
        assert notes("SELECT sessions FROM accounts WHERE name = 'alice'") == "1"

    with subtest("any one of the groups is enough, and admins may"):
        assert not disabled("bob")
        assert not disabled("boss")

    with subtest("accounts made inside the app and an admin's block are left alone"):
        assert not disabled("admin")
        assert disabled("dave")
        out = journal("firn-app-access-notes")
        assert "accounts made inside the app, left alone: admin" in out, out
        rerun("firn-app-access-notes")
        assert journal("firn-app-access-notes").count("made inside the app") == 1

    with subtest("which blocks are firn's carries over from services.firn.accounts"):
        assert "carried over which blocks are firn's" in journal("firn-app-access-notes")
        assert not disabled("erin")
        assert state("notes")["blocked"] == ["3"], state("notes")

    with subtest("held names: every account and organization"):
        assert machine.succeed("cat /run/held-names/notes").split() == ["acme", "admin", "alice", "bob", "boss", "carol", "dave", "erin"]
        machine.succeed("test $(stat -c %a /run/held-names/notes) = 644")

    with subtest("the same on postgres"):
        def pg(sql):
            return machine.succeed(f"runuser -u notes -- psql -At notes -c \"{sql}\"").strip()
        assert pg("SELECT disabled FROM accounts WHERE name = 'carol'") == "1"
        assert pg("SELECT sessions FROM accounts WHERE name = 'carol'") == "0"
        assert pg("SELECT disabled FROM accounts WHERE name IN ('alice', 'admin', 'bob', 'boss') ORDER BY name") == "0\n0\n0\n0"
        assert machine.succeed("cat /run/held-names/notespg").split() == ["acme", "admin", "alice", "bob", "boss", "carol", "dave", "erin"]

    with subtest("dry run changes nothing"):
        assert not disabled("carol", "drafts")
        out = journal("firn-app-access-drafts")
        assert "carol: no longer allowed; would block (dry run)" in out, out
        # Without adminsFile, an admin needs a group like anyone.
        assert "boss: no longer allowed; would block (dry run)" in out, out
        assert "blocked" not in state("drafts"), state("drafts")

    with subtest("an app that can't block: sessions revoked once, matched by name"):
        m = media()
        assert m["carol"]["sessions"] == 0, m
        assert m["Alice"]["sessions"] == 3, m
        assert m["guest"]["sessions"] == 1, m
        machine.succeed("cat /run/held-names/media | grep -qx guest")
        machine.succeed("python3 -c 'import json; p=\"/var/lib/media/users.json\"; u=json.load(open(p)); u[1][\"sessions\"]=5; json.dump(u, open(p,\"w\"))'")
        assert rerun("firn-app-access-media") == 0
        assert media()["carol"]["sessions"] == 5, "revoked again"

    with subtest("back in a group: our block is lifted, the admin's stays"):
        machine.succeed("printf 'id-alice alice\\nid-carol carol\\nid-dave dave\\nid-erin erin\\n' > /run/test/members/users")
        machine.wait_until_succeeds("sqlite3 /var/lib/notes/notes.db \"SELECT disabled FROM accounts WHERE name = 'carol'\" | grep -qx 0", timeout=60)
        assert disabled("dave")

    with subtest("more blocks than the limit: none applied, held names still published"):
        notes("INSERT INTO orgs VALUES ('newco')")
        machine.succeed("printf 'id-dave dave\\n' > /run/test/members/users")
        machine.wait_until_succeeds("journalctl -u firn-app-access-notes -o cat | grep -q 'more than the limit of 2 per run; blocking none'", timeout=60)
        assert rerun("firn-app-access-notes") != 0
        for name in ("alice", "carol", "erin"):
            assert not disabled(name), name
        machine.succeed("grep -qx newco /run/held-names/notes")

    with subtest("a members file that isn't there: nothing changes"):
        machine.succeed("rm /run/test/members/users")
        assert rerun("firn-app-access-notes") == 0
        assert "/run/test/members/users: not there yet; nothing to compare with" in journal("firn-app-access-notes")
        for name in ("alice", "bob", "carol", "erin"):
            assert not disabled(name), name

    with subtest("a failed list changes nothing, names are still published"):
        machine.succeed("printf 'id-alice alice\\nid-bob bob\\n' > /run/test/members/users")
        rerun("firn-app-access-media")
        before = media()
        for u in before.values():
            u["sessions"] = 7
        machine.succeed(f"echo '{json.dumps(list(before.values()))}' > /var/lib/media/users.json")
        machine.succeed("touch /run/test/media-fail-list")
        machine.succeed("python3 -c 'import json; p=\"/var/lib/media/users.json\"; u=json.load(open(p)); u.append({\"id\":\"m4\",\"name\":\"zed\",\"linked\":False,\"sessions\":1}); json.dump(u, open(p,\"w\"))'")
        assert rerun("firn-app-access-media") != 0
        after = media()
        assert all(after[n]["sessions"] == 7 for n in before), after
        machine.succeed("grep -qx zed /run/held-names/media")
  '';
}
