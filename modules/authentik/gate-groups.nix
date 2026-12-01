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
  inherit (import ./common.nix { inherit config lib options pkgs; })
    hasDirectory
    akOptions
    managePy
    ;

  ds = cfg.directorySource;

  # Declared groups that apps are limited to. The blueprints bind them by
  # name and fail whole when one is missing, and a group just declared only
  # arrives with firn-users, or the next directory sync;
  # authentik-gate-groups applies them again then, rather than at Authentik's
  # hourly look. (Creating the groups ahead of the sync doesn't work: the
  # LDAP source won't take over a group it didn't make.)
  gateGroups =
    filter
      (
        g:
        if ds.enable then hasDirectory && config.services.firn.directory.groups ? ${g} else cfg.groups ? ${g}
      )
      (
        unique (
          concatMap (c: c.groups) (attrValues cfg.oidcClients)
          ++ concatMap (a: a.groups) (attrValues cfg.apps)
        )
      );

  groupsUnit = if ds.enable then "authentik-directory-source-setup.service" else "firn-users.service";

  gateBlueprints =
    optional (any (c: c.groups != [ ]) (attrValues cfg.oidcClients)) "firn-oidc-clients.yaml"
    ++ optional (any (a: a.groups != [ ]) (attrValues cfg.apps)) "firn-proxy-apps.yaml";

  mkGateGroups = ''
    ${config.systemd.package}/bin/systemd-run --wait --pipe --collect \
      ${concatStringsSep " \\\n      " akOptions} \
      --setenv ${escapeShellArg "GATE=${builtins.toJSON { groups = gateGroups; blueprints = gateBlueprints; }}"} \
      --working-directory /var/lib/authentik \
      -- ${managePy} shell -c '
import json
import os
import time
from hashlib import sha512
from authentik.blueprints.models import BlueprintInstance
from authentik.blueprints.v1.tasks import apply_blueprint
from authentik.core.models import Group

gate = json.loads(os.environ["GATE"])


def pending():
    out = []
    for path in gate["blueprints"]:
        b = BlueprintInstance.objects.filter(path=path).first()
        if b is None:
            out.append((path, None))
        elif b.status != "successful" or b.last_applied_hash != sha512(b.retrieve().encode()).hexdigest():
            out.append((path, b))
    return out


left = []
for i in range(120):
    have = set(Group.objects.filter(name__in=gate["groups"]).values_list("name", flat=True))
    left = sorted(set(gate["groups"]) - have)
    if not left:
        waiting = pending()
        if not waiting:
            break
        left = [path for path, _ in waiting]
        # Give a run already queued time to finish before asking again.
        if i % 5 == 0:
            for path, b in waiting:
                if b is not None:
                    print(f"{path}: applying again, its groups are here", flush=True)
                    apply_blueprint.send(b.pk)
    time.sleep(2)
else:
    raise SystemExit("still waiting after 240s for: " + ", ".join(left))
'
  '';
in
{
  config = mkIf cfg.enable (mkMerge [
    # ── Groups apps are limited to ──────────────────────────────────────────
    (mkIf (gateGroups != [ ]) {
      systemd.services.authentik-gate-groups = {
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
        script = mkGateGroups;
      };
    })
  ]);
}
