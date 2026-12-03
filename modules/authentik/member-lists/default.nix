# Lists of who is in which group, kept as files for what acts on
# membership on this host: app access (services.firn.appAccess) asks for the
# groups its apps use.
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
  ml = cfg.memberLists;
  inherit (import ../lib.nix { inherit config lib options pkgs; }) akServiceProperties;

  components = config.services.authentik.authentikComponents;
  runtime = "firn-authentik";

  settings = builtins.toJSON {
    inherit (ml) groups dir adminsFile;
  };

  # Authentik's user is a dynamic one, whose runtime directory is private:
  # the lists are written there, and published from there by root, each
  # replaced only when it changed.
  publish = pkgs.writeShellScript "firn-member-lists-publish" ''
    set -eu
    src="$RUNTIME_DIRECTORY"
    top=${escapeShellArg (dirOf ml.adminsFile)}
    dir=${escapeShellArg ml.dir}
    ${pkgs.coreutils}/bin/install -d -m 0755 "$top" "$dir"
    put() {
      if ! ${pkgs.diffutils}/bin/cmp -s "$1" "$2"; then
        ${pkgs.coreutils}/bin/install -m 0644 "$1" "$(dirname "$2")/.$(basename "$2").tmp"
        ${pkgs.coreutils}/bin/mv -f "$(dirname "$2")/.$(basename "$2").tmp" "$2"
        [ -z "$3" ] || echo "$3: $(${pkgs.coreutils}/bin/wc -l < "$2") listed"
      fi
    }
    for f in "$src"/members/*; do
      [ -e "$f" ] || continue
      g="$(basename "$f")"
      put "$f" "$dir/$g" "group $g"
    done
    put "$src/admins" ${escapeShellArg ml.adminsFile} admins
    put "$src/.no-id" "$top/.no-id" ""
  '';
in
{
  options.services.firn.authentik.memberLists = {
    groups = mkOption {
      type = types.listOf types.str;
      default = [ ];
      example = [ "git-users" ];
      description = ''
        Groups to list in `dir`. services.firn.appAccess adds the groups its
        apps use; add others for scripts of your own. Empty: no lists, and
        no unit.
      '';
    };

    dir = mkOption {
      type = types.str;
      default = "/run/${runtime}/members";
      readOnly = true;
      description = ''
        Directory with a file per group in `groups`, one person per line:
        "<ID> <username>", the ID being the one apps get. Disabled people
        are left out; someone in a group inside another counts as in both.
        Updated every minute, each file replaced only when it changed. A
        group Authentik doesn't have gets no file. Mode 0644: IDs and
        usernames only.
      '';
    };

    adminsFile = mkOption {
      type = types.str;
      default = "/run/${runtime}/admins";
      readOnly = true;
      description = "The Authentik admins who are enabled, in the same form as the group files.";
    };
  };

  config = mkIf (cfg.enable && ml.groups != [ ]) {
    systemd.services.firn-member-lists = {
      description = "List who is in which Authentik group";
      after = [
        "authentik-migrate.service"
        "postgresql.service"
        "firn-users.service"
      ];
      wants = [ "authentik-migrate.service" ];
      wantedBy = [ "multi-user.target" ];
      environment.FIRN_MEMBER_LISTS = settings;
      # Runs every minute: nothing to restart for.
      unitConfig.StartLimitIntervalSec = 0;
      serviceConfig = akServiceProperties // {
        Type = "oneshot";
        ExecStart = "${components.pythonEnv}/bin/python -I ${./scripts/member-lists.py} ${components.staticWorkdirDeps}";
        ExecStartPost = "+${publish}";
        WorkingDirectory = "/var/lib/authentik";
        RuntimeDirectory = "firn-member-lists";
        TimeoutStartSec = 60;
      };
    };
    systemd.timers.firn-member-lists = {
      wantedBy = [ "timers.target" ];
      timerConfig = {
        OnBootSec = "1min";
        OnUnitInactiveSec = "1min";
        AccuracySec = "5s";
      };
    };
    # Right after people and groups are applied, not a minute later.
    systemd.services.firn-users = mkIf (!cfg.directorySource.enable) {
      wants = [ "firn-member-lists.service" ];
    };
  };
}
