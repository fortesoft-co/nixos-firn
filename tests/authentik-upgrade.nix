# Upgrading Authentik keeps what firn records in its database: who config
# owns, who it removed, who an admin locked, and the uid/gid numbers. Starts
# on the previous Authentik (the flake's authentik-nix-previous) with the
# modules as they are, then switches to the current one; then the backup
# made before the upgrade is restored into the current one, which migrates
# it again.
{
  pkgs,
  self,
  previous,
}:
let
  inherit (pkgs) lib;
  ids = {
    alice = "aaaaaaaa-0000-4000-8000-00000000000a";
    bob = "bbbbbbbb-0000-4000-8000-00000000000b";
    monitor = "eeeeeeee-0000-4000-8000-00000000000e";
  };
  uids = {
    alice = 20001;
    bob = 20002;
    monitor = 20003;
  };
  people = {
    alice = {
      id = ids.alice;
      uidNumber = uids.alice;
      email = "alice@example.com";
      groups = [ "ops" ];
      initialPasswordFile = "/run/test-secrets/alice";
    };
    monitor = {
      id = ids.monitor;
      uidNumber = uids.monitor;
      builtIn = true;
      passwordFile = "/run/test-secrets/monitor";
      groups = [ "readers" ];
    };
  };
  machine =
    authentik:
    { ... }:
    {
      imports = [
        "${self}/modules/authentik"
        authentik.nixosModules.default
      ];
      networking.hostName = "ak";
      virtualisation.memorySize = 4096;
      virtualisation.cores = 4;
      virtualisation.diskSize = 4096;
      system.switch.enable = true;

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
          echo 'alice-initial-pw-1' > /run/test-secrets/alice
          echo 'bob-initial-pw-1' > /run/test-secrets/bob
          echo 'monitor-pw-1' > /run/test-secrets/monitor
        '';
      };
      systemd.services.firn-authentik-secrets.requires = [ "test-secrets.service" ];
      systemd.timers.firn-users-recheck.enable = false;

      services.firn.authentik = {
        enable = true;
        secrets.AUTHENTIK_SECRET_KEY = "/run/test-secrets/ak-secret";
        bootstrap.passwordFile = "/run/test-secrets/ak-admin";
        groups = {
          ops = {
            admin = true;
            gidNumber = 20100;
          };
          readers.gidNumber = 20101;
        };
        users = people;
      };
    };
in
pkgs.testers.runNixOSTest {
  name = "firn-authentik-upgrade";

  nodes.current = machine self.inputs.authentik-nix;

  nodes.machine =
    { nodes, ... }:
    {
      imports = [ (machine previous) ];
      # Bob, for the previous Authentik to remove.
      services.firn.authentik.users.bob = {
        id = ids.bob;
        uidNumber = uids.bob;
        groups = [ "readers" ];
        initialPasswordFile = "/run/test-secrets/bob";
      };
      specialisation.no-bob.configuration =
        { config, ... }:
        {
          # firn_admin, which firn ships, stays.
          services.firn.authentik.users = lib.mkForce (
            people
            // lib.mapAttrs (_: s: {
              inherit (s) id uidNumber groups;
              builtIn = true;
            }) config.services.firn.authentik.shipped.users
          );
        };
      virtualisation.additionalPaths = [ nodes.current.system.build.toplevel ];
    };

  testScript =
    { nodes, ... }:
    ''
      current = "${nodes.current.system.build.toplevel}"
      old = "${nodes.machine.system.build.toplevel}"

      def ready():
        machine.wait_until_succeeds("curl -sf http://127.0.0.1:9000/-/health/ready/", timeout=600)

      def apply():
        machine.succeed("systemctl start firn-users.service")
        return machine.succeed("journalctl _SYSTEMD_INVOCATION_ID=$(systemctl show -P InvocationID firn-users) -o cat | grep -v '^{' || true")

      def db(query):
        return machine.succeed(f"sudo -u postgres psql -At authentik -c \"{query}\"").strip()

      def state():
        return {
          "people": db("select username || ' ' || state || ' ' || active from firn.person order by 1"),
          "users": db("select username || ' ' || is_active || ' ' || (attributes->>'upn') || ' ' || (attributes->>'uidNumber') from authentik_core_user where username in ('alice', 'bob', 'monitor') order by 1"),
          "groups": db("select name || ' ' || admin from firn.declared_group order by 1"),
          # Config's numbers; Authentik's own new groups may be given more.
          "numbers": db("select number || ' ' || owner from firn.number where owner like 'person:%' or owner like 'declared-group:%' order by 1"),
        }

      def version():
        return machine.succeed("ak version 2>/dev/null || ak shell -c 'from authentik import __version__; print(__version__)' 2>/dev/null").strip()

      machine.start()
      machine.wait_for_unit("authentik.service")
      ready()
      machine.wait_until_succeeds("journalctl -u firn-users -o cat | grep 'user bob: created'", timeout=600)

      with subtest("on the previous Authentik: owned, removed and locked people"):
        before_version = version()
        db("update authentik_core_user set is_active = false where username = 'alice'")
        apply()
        machine.succeed(f"{old}/specialisation/no-bob/bin/switch-to-configuration test")
        ready()
        before = state()
        assert "bob removed" in before["people"] and "alice managed false" in before["people"], before
        machine.succeed("sudo -u postgres pg_dump -Fc authentik > /root/previous.dump")

      with subtest("upgraded: the same, and nothing to correct"):
        machine.succeed(f"{current}/bin/switch-to-configuration test")
        ready()
        out = apply()
        assert version() != before_version, before_version
        assert state() == before, (state(), before)
        assert "created" not in out and "PROBLEM" not in out and "taken over" not in out, out
        listed = machine.succeed("firn-users list")
        assert "alice\tconfig\tdisabled" in listed and "bob\tremoved from config\tdisabled" in listed, listed

      with subtest("the backup from before the upgrade, restored into the current one"):
        machine.succeed("systemctl stop authentik authentik-worker")
        machine.succeed("sudo -u postgres dropdb --force authentik && sudo -u postgres createdb -O authentik authentik")
        machine.succeed("cp /root/previous.dump /tmp/r.dump && chmod 644 /tmp/r.dump && sudo -u postgres pg_restore -d authentik /tmp/r.dump")
        machine.succeed("systemctl restart authentik-migrate authentik authentik-worker")
        ready()
        out = apply()
        assert state() == before, (state(), before)
        assert "created" not in out and "PROBLEM" not in out, out
    '';
}
