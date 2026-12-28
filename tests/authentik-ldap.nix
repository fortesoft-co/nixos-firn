# services.firn.authentik.ldap: people and groups over LDAP from Authentik.
# The search account sees everyone, with their uid and gid numbers; people
# in the LDAP groups bind as themselves (with their code, MFA being
# enforced), others don't: outside the groups, outside members, disabled.
# Only the search accounts may search everyone. sssd on the host shows
# people and groups and lets nobody log in. It listens on this host only,
# and no password is in the store or on a command line. The build refusals
# (evaluation).
{ pkgs, self }:
let
  inherit (pkgs) lib;
  ids = {
    alice = "aaaaaaaa-0000-4000-8000-00000000000a";
    bob = "bbbbbbbb-0000-4000-8000-00000000000b";
    carol = "cccccccc-0000-4000-8000-00000000000c";
    dave = "dddddddd-0000-4000-8000-00000000000d";
    search = "eeeeeeee-0000-4000-8000-00000000000e";
  };
  base = "dc=example,dc=com";
  # alice's authenticator, hex as Authentik keeps it.
  totpKey = "3132333435363738393031323334353637383930";

  # What the build refuses.
  evalLdap =
    ldap: users:
    (import "${pkgs.path}/nixos/lib/eval-config.nix" {
      system = pkgs.stdenv.hostPlatform.system;
      modules = [
        self.nixosModules.authentik
        {
          system.stateVersion = "26.05";
          services.firn.authentik = {
            enable = true;
            secrets.AUTHENTIK_SECRET_KEY = "/run/secrets/key";
            groups.files.gidNumber = 20100;
            inherit users;
            ldap = {
              enable = true;
              baseDn = base;
              tokenKeyFile = "/run/secrets/ldap";
            }
            // ldap;
          };
        }
      ];
    }).config;
  mentions =
    s: ldap: users:
    lib.any (lib.hasInfix s) (
      map (a: a.message) (lib.filter (a: !a.assertion) (evalLdap ldap users).assertions)
    );
  person = {
    id = ids.alice;
    uidNumber = 20001;
  };
in
assert mentions "isn't this host only" {
  listen = "0.0.0.0:3389";
  groups = [ "files" ];
} { };
assert mentions "nobody could bind" { } { };
assert mentions "alice needs to be a built-in account with a passwordFile" {
  searchAccounts = [ "alice" ];
} { alice = person; };
assert mentions "staff not declared" { groups = [ "staff" ]; } { };
assert !(mentions "services.firn.authentik.ldap" { groups = [ "files" ]; } { });
pkgs.testers.runNixOSTest {
  name = "firn-authentik-ldap";

  nodes.machine =
    { pkgs, ... }:
    {
      imports = [ self.nixosModules.authentik ];

      virtualisation.memorySize = 4096;
      virtualisation.cores = 4;
      virtualisation.diskSize = 4096;

      environment.systemPackages = [
        pkgs.curl
        pkgs.jq
        pkgs.openldap
        pkgs.oath-toolkit
        pkgs.iproute2
        pkgs.pamtester
      ];
      users.users.local = {
        isNormalUser = true;
        uid = 1500;
      };

      systemd.services.test-secrets = {
        wantedBy = [ "multi-user.target" ];
        before = [
          "firn-authentik-secrets.service"
          "firn-users.service"
          "sssd.service"
        ];
        serviceConfig.Type = "oneshot";
        serviceConfig.RemainAfterExit = true;
        script = ''
          install -d -m 0700 /run/test-secrets
          umask 077
          echo 'test-secret-key-0123456789abcdef0123456789abcdef' > /run/test-secrets/ak-secret
          echo 'akadmin-password-1' > /run/test-secrets/ak-admin
          echo 'test-api-token-0123456789' > /run/test-secrets/ak-token
          echo 'ldap-outpost-token-0123456789abcdef' > /run/test-secrets/ldap-token
          echo 'search-pw-0123456789' > /run/test-secrets/search
          echo 'SSSD_BIND_PW=search-pw-0123456789' > /run/test-secrets/sssd.env
          for p in alice bob carol dave; do echo "$p-pw-0123456789" > /run/test-secrets/$p; done
        '';
      };
      systemd.services.firn-authentik-secrets.requires = [ "test-secrets.service" ];
      systemd.services.sssd.requires = [ "test-secrets.service" ];

      services.firn.authentik = {
        enable = true;
        url = "http://127.0.0.1:9000";
        secrets.AUTHENTIK_SECRET_KEY = "/run/test-secrets/ak-secret";
        bootstrap = {
          email = "admin@example.com";
          passwordFile = "/run/test-secrets/ak-admin";
          tokenFile = "/run/test-secrets/ak-token";
        };
        mfa = {
          enforce = true;
          methods = [ "totp" ];
        };
        groups.files.gidNumber = 20100;
        users = {
          # In the LDAP group and a member: binds, with her code.
          alice = {
            id = ids.alice;
            uidNumber = 20001;
            groups = [
              "firn_members"
              "files"
            ];
            initialPasswordFile = "/run/test-secrets/alice";
          };
          # A member, not in the LDAP group.
          bob = {
            id = ids.bob;
            uidNumber = 20002;
            groups = [ "firn_members" ];
            initialPasswordFile = "/run/test-secrets/bob";
          };
          # In the LDAP group, not a member.
          carol = {
            id = ids.carol;
            uidNumber = 20003;
            groups = [ "files" ];
            initialPasswordFile = "/run/test-secrets/carol";
          };
          # Like alice; disabled later.
          dave = {
            id = ids.dave;
            uidNumber = 20004;
            groups = [
              "firn_members"
              "files"
            ];
            initialPasswordFile = "/run/test-secrets/dave";
          };
          ldap-search = {
            id = ids.search;
            uidNumber = 20005;
            builtIn = true;
            passwordFile = "/run/test-secrets/search";
            usedBy = [ "sssd" ];
          };
        };
        ldap = {
          enable = true;
          baseDn = base;
          tokenKeyFile = "/run/test-secrets/ldap-token";
          groups = [ "files" ];
          searchAccounts = [ "ldap-search" ];
        };
      };

      # The host reads people and groups as stratus will: names and owners,
      # no logins. sssd's "deny" only counts where a service makes it.
      security.pam.services.su.sssdStrictAccess = true;
      services.sssd = {
        enable = true;
        environmentFile = "/run/test-secrets/sssd.env";
        config = ''
          [sssd]
          domains = firn
          services = nss, pam

          [domain/firn]
          # firn's range only. Lookups of local and dynamic users (Authentik's
          # own, which Postgres checks on every connection) must never wait on
          # sssd, or a bind that needs Authentik's database can't happen.
          min_id = 20000
          max_id = 59999
          id_provider = ldap
          auth_provider = none
          access_provider = deny
          ldap_uri = ldap://127.0.0.1:3389
          ldap_schema = rfc2307bis
          ldap_search_base = ${base}
          ldap_user_search_base = ou=users,${base}
          # Not ou=groups: each person's own group is under
          # ou=virtual-groups, and sssd rejects members outside its bases.
          ldap_group_search_base = ${base}
          ldap_user_object_class = user
          ldap_user_name = cn
          ldap_group_object_class = group
          ldap_group_name = cn
          # Authentik's outpost answers no (|(objectClass=user)(objectClass=group))
          # on an entry, which nested lookups ask for each member.
          ldap_group_nesting_level = 0
          ldap_default_bind_dn = cn=ldap-search,ou=users,${base}
          ldap_default_authtok = $SSSD_BIND_PW
          ldap_id_use_start_tls = false
          default_shell = /run/current-system/sw/bin/sh
          cache_credentials = false
          entry_cache_timeout = 5
          debug_level = 6
        '';
      };
    };

  testScript =
    { nodes, ... }:
    ''
      import json

      base = "${base}"
      api = "http://127.0.0.1:9000/api/v3"
      auth = "-H 'Authorization: Bearer test-api-token-0123456789' -H 'Content-Type: application/json'"

      def call(method, path, body=None):
        data = f"-d '{json.dumps(body)}'" if body is not None else ""
        return machine.succeed(f"curl -sf -X {method} {auth} {data} '{api}{path}'")

      def user(name):
        return json.loads(call("GET", f"/core/users/?username={name}"))["results"][0]

      def search(who, password, query, attrs=""):
        status, out = machine.execute(
          f"ldapsearch -LLL -x -H ldap://127.0.0.1:3389 -D 'cn={who},ou=users,{base}' -w '{password}'"
          f" -b '{base}' '{query}' {attrs} 2>&1"
        )
        return status, out

      def binds(who, password):
        # The outpost has no WhoAmI: bind, then read one's own entry.
        status, out = machine.execute(
          f"ldapsearch -LLL -x -H ldap://127.0.0.1:3389 -D 'cn={who},ou=users,{base}' -w '{password}'"
          f" -s base -b 'cn={who},ou=users,{base}' '(objectClass=*)' cn 2>&1"
        )
        return status == 0

      def code():
        return machine.succeed("oathtool --totp ${totpKey}").strip()

      def ak(python):
        return machine.succeed(f"ak shell -c {json.dumps(python)} 2>/dev/null")

      def journal(unit):
        return machine.succeed(f"journalctl _SYSTEMD_INVOCATION_ID=$(systemctl show -P InvocationID {unit}) -o cat | grep -v '^{{' || true")

      machine.wait_for_unit("authentik.service")
      machine.wait_for_open_port(9000, timeout=600)
      machine.wait_until_succeeds("systemctl show -P Result firn-users | grep -x success && journalctl -u firn-users -o cat | grep 'user alice: created'", timeout=600)
      machine.wait_until_succeeds(f"curl -sf {auth} {api}/core/users/me/", timeout=300)
      machine.wait_until_succeeds("journalctl -u firn-ldap -o cat | grep -q 'user ldap-search: may search over LDAP'", timeout=600)
      machine.wait_until_succeeds(
        f"ldapsearch -x -H ldap://127.0.0.1:3389 -D 'cn=ldap-search,ou=users,{base}' -w search-pw-0123456789"
        f" -b '{base}' '(cn=alice)' cn | grep -q 'cn: alice'",
        timeout=600,
      )
      # Someone made in Authentik's UI, numbered by firn-users.
      call("POST", "/core/users/", {"username": "erin", "name": "Erin", "is_active": True})
      machine.succeed("systemctl start firn-users.service")
      # Authenticators for all four, so each refusal below has one reason.
      ak(
        "from authentik.core.models import User;"
        "from authentik.stages.authenticator_totp.models import TOTPDevice;"
        "[TOTPDevice.objects.create(user=User.objects.get(username=n), name='phone',"
        " key='${totpKey}', confirmed=True) for n in ('alice', 'bob', 'carol', 'dave')]"
      )

      with subtest("the search account sees everyone, with their numbers"):
        status, out = search("ldap-search", "search-pw-0123456789", "(objectClass=user)", "cn uidNumber gidNumber")
        assert status == 0, out
        for name, number in (("alice", "20001"), ("bob", "20002"), ("carol", "20003"), ("dave", "20004")):
          assert f"cn: {name}\n" in out and f"uidNumber: {number}" in out, out
        erin = user("erin")["attributes"]["uidNumber"]
        assert int(erin) >= 30000 and f"uidNumber: {erin}" in out, out
        status, out = search("ldap-search", "search-pw-0123456789", "(cn=files)", "gidNumber member")
        assert status == 0 and "gidNumber: 20100" in out and "cn=alice," in out, out

      with subtest("someone in the groups binds with password and code, and sees only themselves"):
        assert not binds("alice", "alice-pw-0123456789"), "bound without a code"
        assert binds("alice", f"alice-pw-0123456789;{code()}")
        # A new code for the search (each works once).
        machine.sleep(31)
        status, out = search("alice", f"alice-pw-0123456789;{code()}", "(objectClass=user)", "cn")
        assert status == 0 and "cn: alice" in out and "cn: bob" not in out, out

      with subtest("outside the groups, outside members, or disabled: no bind"):
        # bob signs in fine, but the application refuses him.
        machine.fail("journalctl -u authentik-ldap -o cat | grep -q 'Access denied for user'")
        assert not binds("bob", f"bob-pw-0123456789;{code()}")
        machine.succeed("journalctl -u authentik-ldap -o cat | grep -q 'Access denied for user'")
        # carol is stopped by the sign-in itself, after her password.
        assert not binds("carol", f"carol-pw-0123456789;{code()}")
        # dave could, until disabled.
        call("PATCH", f"/core/users/{user('dave')['pk']}/", {"is_active": False})
        assert not binds("dave", f"dave-pw-0123456789;{code()}")

      with subtest("only the search accounts may search everyone"):
        out = ak(
          "from authentik.rbac.models import Role; from authentik.core.models import User, Group;"
          "r = Role.objects.get(name='firn-ldap-search');"
          "User.objects.get(username='bob').roles.add(r);"
          "Group.objects.get(name='files').roles.add(r);"
          "r.assign_perms('authentik_core.view_user');"
          "print('given')"
        )
        assert "given" in out, out
        machine.succeed("systemctl start firn-ldap.service")
        out = journal("firn-ldap")
        assert "user bob: role firn-ldap-search taken away" in out, out
        assert "group files: role firn-ldap-search taken away" in out, out
        assert "role firn-ldap-search: removed authentik_core.view_user" in out, out
        out = ak(
          "from authentik.rbac.models import Role; r = Role.objects.get(name='firn-ldap-search');"
          "print(sorted(u.username for u in r.users.all()), list(r.groups.all()))"
        )
        assert "['ldap-search'] []" in out, out

      with subtest("sssd: people and groups on the host, and nobody logs in"):
        # It went offline at boot, before the outpost answered (stratus
        # orders it after the outpost).
        machine.succeed("systemctl restart sssd.service")
        machine.wait_until_succeeds("getent passwd alice", timeout=120)
        assert machine.succeed("id -u alice").strip() == "20001"
        assert machine.succeed("getent group files").split(":")[2] == "20100"
        assert machine.succeed("id -u erin").strip() == user("erin")["attributes"]["uidNumber"]
        assert "files" in machine.succeed("id -nG alice")
        # The account check every login passes through (su from root skips
        # it): alice is refused, a local user isn't.
        status, out = machine.execute("pamtester su alice acct_mgmt 2>&1")
        assert status != 0 and "Permission denied" in out, out
        machine.succeed("pamtester su local acct_mgmt")

      with subtest("it listens on this host only"):
        listening = machine.succeed("ss -Hltn | awk '{print $4}'")
        for port in (":3389", ":6636"):
          found = [l for l in listening.split() if l.endswith(port)]
          assert found and all(l.startswith("127.0.0.1:") for l in found), listening

      with subtest("no password in the store or on a command line"):
        machine.fail("grep -rlE 'search-pw|ldap-outpost-token' ${nodes.machine.system.build.toplevel}/etc /etc/systemd/system/ 2>/dev/null")
        machine.fail("ps -eo args | grep -E 'search-pw|ldap-outpost-token' | grep -v grep")
    '';
}
