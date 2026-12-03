# services.firn.stateDir on a running host. A service with a DynamicUser
# state directory (as Authentik's is, upstream) and app access state start
# in /var/lib; switching to a config with stateDir copies them once into it
# and bind-mounts them back. The originals stay; a later start copies
# nothing.
{ pkgs, self }:
let
  adapter = pkgs.writeShellScript "demo-adapter" ''
    case "$1" in
      describe) echo '{"protocol": 1, "identity": "subject", "ops": []}' ;;
      list) echo '{"accounts": []}' ;;
      names) echo '{"names": ["demo-name"]}' ;;
      *) exit 1 ;;
    esac
  '';
  # Stands in for Authentik: keeps a file in its StateDirectory, made once.
  keeper = {
    wantedBy = [ "multi-user.target" ];
    serviceConfig = {
      Type = "oneshot";
      RemainAfterExit = true;
      DynamicUser = true;
      StateDirectory = "keeper";
    };
    script = ''
      [ -e /var/lib/keeper/data ] || echo "$RANDOM$RANDOM" > /var/lib/keeper/data
    '';
  };
in
pkgs.testers.runNixOSTest {
  name = "firn-state";

  nodes.machine =
    { pkgs, ... }:
    {
      imports = [ self.nixosModules.appAccess ];

      systemd.services.keeper = keeper;
      services.firn.appAccess.demo = {
        adapter.command = "${adapter}";
        heldNamesFile = "/run/test-held/demo";
      };

      specialisation.persist.configuration =
        { config, lib, ... }:
        let
          state = import ../lib/state.nix { inherit lib pkgs; };
          keeperState = state.relocate {
            name = "keeper";
            source = "/persist/firn/keeper";
            target = "/var/lib/keeper";
            owner = "keeper:keeper";
            oldPaths = [
              "/var/lib/keeper"
              "/var/lib/private/keeper"
            ];
          };
        in
        {
          services.firn.stateDir = "/persist/firn";
          imports = [ { inherit (keeperState) fileSystems system; } ];
          systemd.services =
            keeperState.systemd.services
            // {
              keeper = {
                serviceConfig.DynamicUser = lib.mkForce false;
                serviceConfig.User = "keeper";
                unitConfig.RequiresMountsFor = [ "/var/lib/keeper" ];
              };
            };
          users.users.keeper = {
            isSystemUser = true;
            group = "keeper";
          };
          users.groups.keeper = { };
          # Test VMs replace fileSystems with their own disks; hand them the
          # bind mounts (the same helper builds both).
          virtualisation.fileSystems =
            let
              mount =
                name: source: target:
                (state.relocate { inherit name source target; }).fileSystems;
            in
            mount "keeper" "/persist/firn/keeper" "/var/lib/keeper"
            // mount "firn-app-access" "/persist/firn/app-access" "/var/lib/firn-app-access";
        };
    };

  testScript = ''
    machine.wait_for_unit("keeper.service")
    machine.wait_until_succeeds("grep -qx demo-name /run/test-held/demo", timeout=60)
    machine.succeed("test -L /var/lib/keeper && test -f /var/lib/private/keeper/data")
    before = machine.succeed("cat /var/lib/keeper/data").strip()
    machine.succeed("echo kept > /var/lib/firn-app-access/demo/marker")

    with subtest("switching to stateDir copies the state once and mounts it back"):
        machine.succeed("/run/current-system/specialisation/persist/bin/switch-to-configuration test >&2")
        machine.succeed("systemctl restart keeper.service")
        machine.succeed("findmnt -no SOURCE /var/lib/keeper | grep -q /persist/firn/keeper")
        machine.succeed("findmnt -no SOURCE /var/lib/firn-app-access | grep -q /persist/firn/app-access")
        assert machine.succeed("stat -c %U /persist/firn/keeper/data").strip() == "keeper"
        assert machine.succeed("cat /persist/firn/app-access/demo/marker").strip() == "kept"
        machine.fail("test -e /persist/firn/keeper.partial")

    with subtest("the service keeps its data"):
        assert machine.succeed("cat /var/lib/keeper/data").strip() == before

    with subtest("the originals stay"):
        machine.succeed("test -f /var/lib/private/keeper/data")

    with subtest("a later start copies nothing and changes nothing"):
        machine.succeed("echo changed > /persist/firn/app-access/demo/marker")
        machine.succeed("systemctl stop keeper.service && systemctl restart keeper-state-dir.service var-lib-keeper.mount")
        machine.succeed("systemctl stop firn-app-access-demo.service && systemctl restart firn-app-access-state-dir.service 'var-lib-firn\\x2dapp\\x2daccess.mount'")
        machine.succeed("systemctl start keeper.service firn-app-access-demo.service")
        out = machine.succeed("journalctl -u keeper-state-dir -u firn-app-access-state-dir -o cat")
        assert out.count("copying /var/lib/private/keeper") == 1, out
        assert out.count("copying /var/lib/firn-app-access") == 1, out
        assert machine.succeed("cat /persist/firn/app-access/demo/marker").strip() == "changed"
        assert machine.succeed("cat /var/lib/keeper/data").strip() == before

    with subtest("the app's unit runs on the relocated state"):
        machine.succeed("rm /run/test-held/demo && systemctl start firn-app-access-demo.service")
        machine.succeed("grep -qx demo-name /run/test-held/demo")
  '';
}
