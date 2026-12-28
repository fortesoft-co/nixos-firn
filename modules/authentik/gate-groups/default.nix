# Apps limited to groups.
{
  config,
  lib,
  options,
  pkgs,
  ...
}:
with lib;
let
  cfg = config.services.firn.authentik;
  inherit (import ../lib.nix { inherit config lib options pkgs; })
    akRun
    ;

  # Declared groups that apps are limited to. The blueprints bind them by
  # name and fail whole when one is missing, and a group just declared only
  # arrives with firn-users; firn-authentik-gate-groups applies them again then,
  # rather than at Authentik's hourly look.
  gateGroups =
    filter (g: cfg.groups ? ${g})
      (
        unique (
          concatMap (c: c.groups) (attrValues cfg.oidcClients)
          ++ concatMap (a: a.groups) (attrValues cfg.apps)
          ++ optionals cfg.ldap.enable cfg.ldap.groups
        )
      );

  groupsUnit = "firn-users.service";

  gateBlueprints =
    optional (any (c: c.groups != [ ]) (attrValues cfg.oidcClients)) "firn-oidc-clients.yaml"
    ++ optional (any (a: a.groups != [ ]) (attrValues cfg.apps)) "firn-proxy-apps.yaml"
    # Also binds the search accounts, which firn-users makes.
    ++ optional cfg.ldap.enable "firn-ldap.yaml";
in
{
  config = mkIf cfg.enable (mkMerge [
    # ── Groups apps are limited to ──────────────────────────────────────────
    (mkIf (gateBlueprints != [ ]) {
      systemd.services.firn-authentik-gate-groups = {
        description = "Apply the apps limited to groups once the groups exist";
        after = [
          "authentik-migrate.service"
          "authentik-worker.service"
          groupsUnit
        ];
        # In the same start job, so a switch can't start this one first.
        wants = [
          "authentik-migrate.service"
          "authentik-worker.service"
          groupsUnit
        ];
        wantedBy = [ "multi-user.target" ];
        restartTriggers = [ config.services.authentik.settings.blueprints_dir ];
        serviceConfig = {
          Type = "oneshot";
          RemainAfterExit = true;
          TimeoutStartSec = 300;
        };
        script = akRun {
          script = ./scripts/gate-groups.py;
          environment.GATE = builtins.toJSON {
            groups = gateGroups;
            blueprints = gateBlueprints;
          };
        };
      };
    })
  ]);
}
