# People and groups declared in the configuration.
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
  inherit (import ../common.nix { inherit config lib options pkgs; })
    hasDeclared
    akOptions
    akServiceProperties
    akPython
    ;

  ds = cfg.directorySource;

  # People and groups: users.py applies them to Authentik, on every deploy
  # and every few minutes. Always on (also with nothing declared, so that
  # removing the last person disables them), except when the directory owns
  # the people.
  declaredPeople = !ds.enable;

  usersConfig = pkgs.writeText "firn-users.json" (
    builtins.toJSON {
      users = mapAttrs (_: u: {
        inherit (u) id email displayName;
        groups = unique u.groups;
        initialPassword = u.initialPasswordFile != null;
      }) cfg.users;
      groups = mapAttrs (_: g: { inherit (g) admin; }) cfg.groups;
      maxRemovals = cfg.maxUserRemovals;
    }
  );

  duplicates = l: attrNames (filterAttrs (_: v: length v > 1) (groupBy id l));

  userValues = f: filter (v: v != null) (map f (attrValues cfg.users));

  usersCommand = pkgs.writeShellScriptBin "firn-users" ''
    set -euo pipefail
    usage() {
      cat >&2 <<'EOF'
    usage: firn-users list             people: who owns them, and whether they're active
           firn-users show <user>      print someone as a services.firn.authentik.users entry
           firn-users unlock <user>    undo a deactivation, whoever did it
    EOF
      exit 2
    }
    action=''${1:-}
    case "$action" in
      list) [ $# -eq 1 ] || usage ;;
      show|unlock) [ $# -eq 2 ] || usage ;;
      *) usage ;;
    esac
    [ "$(${pkgs.coreutils}/bin/id -u)" -eq 0 ] || { echo "run as root" >&2; exit 1; }
    ${config.systemd.package}/bin/systemd-run --wait --pipe --collect --quiet \
      ${concatStringsSep " \\\n      " akOptions} \
      --setenv FIRN_ACTION="$action" \
      --setenv FIRN_USER="''${2:-}" \
      --working-directory /var/lib/authentik \
      -- ${akPython ./users-cli.py} 2>/dev/null | ${pkgs.gnused}/bin/sed -n 's/^FIRN //p'
  '';
in
{
  imports = [ ./options.nix ];

  config = mkIf cfg.enable (mkMerge [
    # ── People and groups ───────────────────────────────────────────────────
    {
      assertions =
        [
          {
            assertion = !(ds.enable && hasDeclared);
            message = "services.firn.authentik.users and .groups can't be used with directorySource.enable: declare people and groups in one place.";
          }
          {
            assertion = duplicates (userValues (u: u.id)) == [ ];
            message = "services.firn.authentik.users: the same id is declared twice: ${concatStringsSep ", " (duplicates (userValues (u: u.id)))}. Every person needs their own (make one with `uuidgen`).";
          }
          {
            assertion = duplicates (userValues (u: mapNullable toLower u.email)) == [ ];
            message = "services.firn.authentik.users: the same email is declared twice: ${concatStringsSep ", " (duplicates (userValues (u: mapNullable toLower u.email)))}.";
          }
          {
            assertion = duplicates (map toLower (attrNames cfg.users)) == [ ];
            message = "services.firn.authentik.users: usernames that differ only in case: ${concatStringsSep ", " (duplicates (map toLower (attrNames cfg.users)))}.";
          }
          {
            assertion = !(cfg.groups ? "authentik Admins");
            message = "services.firn.authentik.groups: \"authentik Admins\" is Authentik's own group; people can be put in it without declaring it.";
          }
        ]
        ++ flatten (
          mapAttrsToList (name: u: [
            {
              assertion = u.id != null;
              message = "services.firn.authentik.users.${name}.id is missing. Make one with `uuidgen` and keep it forever; for someone who already exists, `firn-users show ${name}` on the server prints theirs.";
            }
            {
              assertion = builtins.match "[A-Za-z0-9][A-Za-z0-9._-]{0,149}" name != null;
              message = "services.firn.authentik.users: ${name} isn't a usable username (letters, digits, dots, dashes and underscores, starting with a letter or digit).";
            }
            {
              assertion = !(elem (toLower name) [ "akadmin" "authentik" ]) && !(hasPrefix "ak-" (toLower name));
              message = "services.firn.authentik.users: ${name} is reserved for Authentik's own accounts.";
            }
            {
              assertion = all (g: cfg.groups ? ${g} || g == "authentik Admins") u.groups;
              message = "services.firn.authentik.users.${name}.groups: ${
                concatStringsSep ", " (filter (g: !(cfg.groups ? ${g} || g == "authentik Admins")) u.groups)
              } not declared in services.firn.authentik.groups.";
            }
          ]) cfg.users
        );
    }
    (mkIf declaredPeople {
      environment.systemPackages = [ usersCommand ];
      systemd.services.firn-users = {
        description = "Apply the declared people and groups to Authentik";
        after = [ "authentik-migrate.service" ];
        wants = [ "authentik-migrate.service" ];
        # Not RemainAfterExit: the timer starts it too, and every switch does
        # through multi-user.target.
        wantedBy = [ "multi-user.target" ];
        environment.FIRN_USERS = usersConfig;
        serviceConfig = akServiceProperties // {
          Type = "oneshot";
          ExecStart = akPython ./users.py;
          WorkingDirectory = "/var/lib/authentik";
          TimeoutStartSec = 300;
          LoadCredential = toList (akServiceProperties.LoadCredential or [ ]) ++ mapAttrsToList (
            name: u: "user-${name}:${u.initialPasswordFile}"
          ) (filterAttrs (_: u: u.initialPasswordFile != null) cfg.users);
        };
      };
      systemd.timers.firn-users = mkIf hasDeclared {
        wantedBy = [ "timers.target" ];
        timerConfig = {
          OnBootSec = "5min";
          OnUnitInactiveSec = "5min";
        };
      };
    })
  ]);
}
