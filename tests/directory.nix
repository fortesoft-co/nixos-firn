# services.firn.directory: provisioning, initial-only passwords, and secrets
# that only the consuming unit can read.
{ pkgs, self }:
pkgs.testers.runNixOSTest {
  name = "firn-directory";

  nodes.machine =
    { pkgs, ... }:
    {
      imports = [ self.nixosModules.directory ];

      environment.systemPackages = [
        pkgs.openldap
        pkgs.curl
        pkgs.sqlite
      ];
      users.users.mallory.isNormalUser = true;

      # Root-only secret files, as agenix or sops-nix would leave them
      # (trailing newline included, as an editor writes it).
      systemd.services.test-secrets = {
        wantedBy = [ "multi-user.target" ];
        before = [
          "lldap.service"
          "firn-directory-provision.service"
        ];
        serviceConfig.Type = "oneshot";
        script = ''
          # Not again when lldap restarts: the test changes these.
          [ -e /run/test-secrets/alice ] && exit 0
          install -d -m 0700 /run/test-secrets
          umask 077
          echo 'admin-password-1' > /run/test-secrets/admin
          echo 'alice-initial-pw' > /run/test-secrets/alice
        '';
      };
      systemd.services.lldap.requires = [ "test-secrets.service" ];

      services.firn.directory = {
        enable = true;
        baseDn = "dc=example,dc=com";
        adminPasswordFile = "/run/test-secrets/admin";
        groups.family = { };
        users.alice = {
          email = "alice@example.com";
          displayName = "Alice";
          groups = [ "family" ];
          initialPasswordFile = "/run/test-secrets/alice";
        };
        users.bob.email = "bob@example.com";
        # lldap's built-in admin: a real address and a group, its password
        # still adminPasswordFile's.
        groups.admins = { };
        # Another directory admin, who can do anything to the built-in one.
        users.second = {
          email = "second@example.com";
          groups = [ "lldap_admin" ];
          initialPasswordFile = "/run/test-secrets/alice";
        };
        users.admin = {
          email = "root@example.com";
          groups = [ "admins" ];
        };
      };
    };

  testScript = ''
    import json
    import shlex

    ldap = "-x -H ldap://127.0.0.1:3890"
    alice = "uid=alice,ou=people,dc=example,dc=com"
    admin = "-D uid=admin,ou=people,dc=example,dc=com -w admin-password-1"

    machine.wait_for_unit("firn-directory-provision.service")

    with subtest("users, groups and the initial password are provisioned"):
        machine.succeed(f"ldapwhoami {ldap} -D {alice} -w alice-initial-pw")
        machine.succeed(
            f"ldapsearch {ldap} {admin} -b ou=groups,dc=example,dc=com '(cn=family)' member"
            f" | grep -F 'member: {alice}'"
        )
        machine.succeed(
            f"ldapsearch {ldap} {admin} -b ou=people,dc=example,dc=com '(uid=bob)' mail"
            " | grep -F 'mail: bob@example.com'"
        )

    with subtest("the built-in admin takes its declared email and groups"):
        machine.succeed(
            f"ldapsearch {ldap} {admin} -b ou=people,dc=example,dc=com '(uid=admin)' mail"
            " | grep -F 'mail: root@example.com'"
        )
        machine.succeed(
            f"ldapsearch {ldap} {admin} -b ou=groups,dc=example,dc=com '(cn=admins)' member"
            " | grep -F 'member: uid=admin,ou=people,dc=example,dc=com'"
        )

    with subtest("secrets are readable only by the unit that needs them"):
        machine.fail("su mallory -c 'cat /run/test-secrets/alice'")
        machine.fail("su mallory -c 'cat /run/credentials/lldap.service/admin-password'")
        machine.fail("su mallory -c 'ls /run/credentials/firn-directory-provision.service'")
        machine.fail("ps -eo args | grep -F -e admin-password-1 -e alice-initial-pw | grep -v grep")

    with subtest("a password the user changed survives re-provisioning"):
        machine.succeed(f"ldappasswd {ldap} -D {alice} -w alice-initial-pw -s alice-chosen-pw {alice}")
        machine.succeed("systemctl restart firn-directory-provision.service")
        machine.succeed(f"ldapwhoami {ldap} -D {alice} -w alice-chosen-pw")
        machine.fail(f"ldapwhoami {ldap} -D {alice} -w alice-initial-pw")

    with subtest("provisioning is idempotent"):
        out = machine.succeed("systemctl restart firn-directory-provision.service && journalctl -u firn-directory-provision -n 20 -o cat")
        assert "created" not in out.split("Starting")[-1], out

    with subtest("group members are published by directory ID, one file per group"):
        machine.succeed("systemctl start firn-directory-groups.service")
        uuid = machine.succeed(
            f"ldapsearch {ldap} {admin} -b ou=people,dc=example,dc=com -LLL '(uid=alice)' entryUUID"
            " | sed -n 's/^entryUUID: //Ip'"
        ).strip()
        assert uuid, "no entryUUID for alice"
        published = machine.succeed("cat /run/firn-directory/groups/family").strip()
        assert published == f"{uuid} alice", f"published {published!r}, LDAP says {uuid!r}"
        assert machine.succeed("stat -c %a /run/firn-directory/groups/family").strip() == "644"
        assert machine.succeed("ls -A /run/firn-directory/groups").split() == ["admins", "family"]
        machine.fail("su mallory -c 'touch /run/firn-directory/groups/family'")

    admin_dn = "uid=admin,ou=people,dc=example,dc=com"

    def gql(query, expect):
        login = json.dumps({"username": "second", "password": "alice-initial-pw"})
        token = json.loads(machine.succeed(
            f"curl -sf -H 'Content-Type: application/json' -d {shlex.quote(login)}"
            " http://127.0.0.1:17170/auth/simple/login"
        ))["token"]
        out = machine.succeed(
            f"curl -sf -H 'Authorization: Bearer {token}' -H 'Content-Type: application/json'"
            f" -d {shlex.quote(json.dumps({'query': query}))} http://127.0.0.1:17170/api/graphql"
        )
        assert expect in out, out

    def delete_admin():
        gql('mutation { deleteUser(userId: "admin") { ok } }', '"ok":true')

    def recreate_admin():
        gql('mutation { createUser(user: {id: "admin", email: "imposter@example.com"}) { id } }', '"id":"admin"')
        machine.succeed(f"ldappasswd {ldap} -D uid=second,ou=people,dc=example,dc=com -w alice-initial-pw -s imposter-pw {admin_dn}")

    def admin_id():
        return machine.succeed(
            f"ldapsearch {ldap} {admin} -b ou=people,dc=example,dc=com -LLL '(uid=admin)' entryUUID"
            " | sed -n 's/^entryUUID: //Ip'"
        ).strip()

    def intact(uuid):
        # The same account, its password, admin rights, email and groups.
        machine.wait_until_succeeds(f"ldapwhoami {ldap} {admin}", timeout=60)
        machine.wait_until_succeeds("systemctl is-active firn-directory-provision.service", timeout=60)
        assert admin_id() == uuid, f"{admin_id()} is not {uuid}"
        entry = machine.succeed(f"ldapsearch {ldap} {admin} -b ou=people,dc=example,dc=com -LLL '(uid=admin)' mail memberOf")
        for want in ["mail: root@example.com", "cn=lldap_admin,", "cn=admins,"]:
            assert want in entry, entry
        machine.fail(f"ldapwhoami {ldap} -D {admin_dn} -w imposter-pw")

    def guard_repairs(reason):
        # The guard fails (which is what starts the repair), naming the reason.
        machine.succeed("systemctl reset-failed")
        last = "systemctl show -p InvocationID --value firn-directory-repair.service"
        before = machine.succeed(last).strip()
        machine.fail("systemctl start firn-directory-guard.service")
        out = machine.succeed("journalctl -u firn-directory-guard -o cat -n 30")
        assert reason in out, out
        machine.wait_until_succeeds(f"[ \"$({last})\" != '{before}' ]", timeout=60)
        machine.wait_until_succeeds(
            "systemctl show -p ActiveState --value firn-directory-repair.service | grep -qx inactive", timeout=60
        )

    uuid = admin_id()

    with subtest("the guard leaves a healthy admin alone"):
        started = machine.succeed("systemctl show -p ActiveEnterTimestampMonotonic lldap.service")
        machine.succeed("systemctl start firn-directory-guard.service")
        assert started == machine.succeed("systemctl show -p ActiveEnterTimestampMonotonic lldap.service")

    with subtest("deleted by another admin, the built-in admin is back with its ID"):
        delete_admin()
        guard_repairs("can't sign in")
        intact(uuid)

    with subtest("deleted and recreated by hand, it is the same account again"):
        delete_admin()
        recreate_admin()
        guard_repairs("can't sign in")
        intact(uuid)

    with subtest("recreated with the right password, it is still noticed"):
        delete_admin()
        recreate_admin()
        machine.succeed(f"ldappasswd {ldap} -D uid=second,ou=people,dc=example,dc=com -w alice-initial-pw -s admin-password-1 {admin_dn}")
        gql('mutation { addUserToGroup(userId: "admin", groupId: 1) { ok } }', '"ok":true')
        guard_repairs("was deleted and recreated")
        intact(uuid)

    with subtest("demoted by another admin, it is an admin again"):
        gql('mutation { removeUserFromGroup(userId: "admin", groupId: 1) { ok } }', '"ok":true')
        guard_repairs("no longer in lldap_admin")
        intact(uuid)

    with subtest("its password changed by another admin, the configured one is back"):
        machine.succeed(f"ldappasswd {ldap} -D uid=second,ou=people,dc=example,dc=com -w alice-initial-pw -s imposter-pw {admin_dn}")
        guard_repairs("can't sign in")
        intact(uuid)

    with subtest("deleted while nothing watched, a plain restart puts it back"):
        delete_admin()
        machine.succeed("systemctl reset-failed; systemctl restart lldap.service")
        machine.succeed("systemctl reset-failed; systemctl restart firn-directory-provision.service")
        intact(uuid)

    with subtest("its email taken by someone else doesn't stop it from coming back"):
        delete_admin()
        gql('mutation { createUser(user: {id: "squatter", email: "root@example.com"}) { id } }', '"id":"squatter"')
        machine.succeed("systemctl reset-failed; systemctl restart lldap.service")
        machine.wait_until_succeeds(f"ldapwhoami {ldap} {admin}", timeout=60)
        assert admin_id() == uuid

    with subtest("the database is sound after the repairs"):
        machine.succeed("systemctl stop lldap.service")
        assert machine.succeed("sqlite3 /var/lib/lldap/users.db 'PRAGMA integrity_check; PRAGMA foreign_key_check;'").strip() == "ok"
        assert machine.succeed("stat -L -c %U /var/lib/lldap/firn-admin-identity.json").strip() != "root"
  '';
}
