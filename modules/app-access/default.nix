# Who may use an app, applied to the app's own accounts.
#
# For each services.firn.appAccess.<name>, firn-app-access-<name>.service
# runs scripts/app-access.py (the policy) against the app's adapter (the
# primitives): blocks the accounts of people who may no longer use the app,
# lifts its own blocks when they may again, and publishes the names the app
# holds so joining refuses them. It runs every `interval` and whenever a
# members file changes.
#
# Who may: the members of the app's groups, as listed in membersDir (by
# default Authentik's lists, services.firn.authentik.memberLists, which
# leave out disabled people), and Authentik admins.
#
# firn knows no app: an adapter is a command speaking a small JSON protocol
# (see scripts/app-access.py), or the built-in SQL adapter with the app's
# queries in config. The run and the adapter share one unit, so the app's
# credentials stay there (serviceConfig.LoadCredential) and firn holds none.
#
# Held names: the run writes the list into its own state directory and a
# root ExecStopPost moves it in, whole, only when it changed. ExecStopPost
# runs even when the run failed, so a tripped guard doesn't stop names being
# published.
{
  config,
  lib,
  pkgs,
  options,
  ...
}:
with lib;
let
  cfg = config.services.firn.appAccess;
  python = "${pkgs.python3}/bin/python3 -I";
  state = import ../../lib/state.nix { inherit lib pkgs; };
  firnState = config.services.firn.stateDir;

  hasAuthentik = options.services ? firn.authentik && config.services.firn.authentik.enable;
  ak = config.services.firn.authentik;
  hasDirectory = options.services ? firn.directory && config.services.firn.directory.enable;
  directory = config.services.firn.directory;
  # Where joining looks for held names: Authentik's own people only.
  joiningHeldNames = hasAuthentik && !ak.directorySource.enable;

  # Groups an app may name: declared ones, wherever this host declares them.
  knownGroups =
    optionals hasAuthentik (attrNames ak.groups) ++ optionals hasDirectory (attrNames directory.groups);
  checkGroups = hasAuthentik || hasDirectory;

  stateDir = name: "/var/lib/firn-app-access/${name}";
  oldStateDir = name: "/var/lib/firn-accounts/${name}";

  statements = types.coercedTo types.str singleton (types.listOf types.str);

  sqlType = types.submodule {
    options = {
      identity = mkOption {
        type = types.enum [
          "subject"
          "name"
        ];
        description = ''
          What the subjects in `queries.list` are: IDs (the OIDC `sub`, for
          apps that find people by it) or usernames (for apps that find
          people by name, such as those behind forward auth).
        '';
      };

      database = {
        type = mkOption {
          type = types.enum [
            "sqlite3"
            "postgres"
          ];
          description = "Database engine.";
        };
        path = mkOption {
          type = types.nullOr types.str;
          default = null;
          description = "sqlite3: the database file. Give the unit write access with `serviceConfig.ReadWritePaths`.";
        };
        host = mkOption {
          type = types.str;
          default = "/run/postgresql";
          description = "postgres: socket directory (or host).";
        };
        port = mkOption {
          type = types.port;
          default = 5432;
          description = "postgres: port.";
        };
        user = mkOption {
          type = types.nullOr types.str;
          default = null;
          description = "postgres: role, usually the unit's user (peer authentication, no password).";
        };
        name = mkOption {
          type = types.nullOr types.str;
          default = null;
          description = "postgres: database name.";
        };
        psql = mkOption {
          type = types.str;
          default = "${config.services.postgresql.package}/bin/psql";
          defaultText = literalExpression ''"''${config.services.postgresql.package}/bin/psql"'';
          description = "postgres: the psql binary.";
        };
      };

      queries = {
        list = mkOption {
          type = types.str;
          description = ''
            Rows of (id, name, subject, blocked), one per subject the app's
            sign-in finds the account by. An account without any has one
            row with subject NULL: it was made inside the app, and is never
            blocked.
          '';
        };
        names = mkOption {
          type = types.str;
          description = "Rows of (name): every name someone joining must not take (users, organizations, aliases).";
        };
        block = mkOption {
          type = statements;
          default = [ ];
          description = ''
            Statements that block the account `:id`, reversibly, closing every
            way in that doesn't pass through the identity provider (tokens,
            keys, app passwords). Never a delete. Empty: the app can't block.
          '';
        };
        unblock = mkOption {
          type = statements;
          default = [ ];
          description = "Statements that undo `block` for `:id`.";
        };
        revoke = mkOption {
          type = statements;
          default = [ ];
          description = "Statements that end `:id`'s sessions and tokens. Run after every block.";
        };
      };
    };
  };

  appType = types.submodule (
    { name, config, ... }:
    {
      options = {
        groups = mkOption {
          type = types.listOf types.str;
          default = [ ];
          example = [ "git-users" ];
          description = ''
            Groups whose members may use the app: being in any one of them
            is enough. The accounts of anyone else, and of anyone disabled,
            are blocked (never deleted), and unblocked when they may use it
            again. Each group must be declared. Empty: nobody's account is
            checked; the app only publishes the names it holds.
          '';
        };

        admins = mkOption {
          type = types.bool;
          default = true;
          description = ''
            Whether Authentik admins may use the app without being in
            `groups`. A disabled admin is blocked like anyone else.
          '';
        };

        membersDir = mkOption {
          type = types.nullOr types.str;
          default = if hasAuthentik then ak.memberLists.dir else null;
          defaultText = literalExpression "config.services.firn.authentik.memberLists.dir, when Authentik runs on this host";
          description = ''
            Directory with a file per group, one person per line: "<ID>
            <username>". Defaults to Authentik's lists on this host. A file
            that isn't there yet means nothing to compare with: nobody is
            blocked or unblocked until it is.
          '';
        };

        adminsFile = mkOption {
          type = types.nullOr types.str;
          default = if config.admins && hasAuthentik then ak.memberLists.adminsFile else null;
          defaultText = literalExpression "config.services.firn.authentik.memberLists.adminsFile, when `admins` is set and Authentik runs on this host";
          description = ''
            File of the admins who may use the app, in the same form as the
            group files. null: admins need to be in `groups` like anyone.
          '';
        };

        heldNamesFile = mkOption {
          type = types.nullOr types.str;
          default =
            if joiningHeldNames then
              "${ak.joining.heldNamesDir}/${name}"
            else if hasDirectory then
              "${directory.enrollment.heldNamesDir}/${name}"
            else
              null;
          defaultText = literalExpression ''"''${config.services.firn.authentik.joining.heldNamesDir}/<name>"'';
          description = ''
            Where the names the app holds are published, for someone joining
            to be refused them. Replaced whole, only when it changed. null:
            not published.
          '';
        };

        adapter = {
          command = mkOption {
            type = types.nullOr (types.coercedTo types.str singleton (types.listOf types.str));
            default = null;
            example = literalExpression ''[ "''${myAdapter}/bin/my-adapter" "--config" "/etc/my-adapter.json" ]'';
            description = ''
              The adapter: a command (and its first arguments) answering
              `<op> [args...]` with one JSON object on stdout. See "Writing
              an adapter" in the app access guide.
            '';
          };
          sql = mkOption {
            type = types.nullOr sqlType;
            default = null;
            description = "Use the built-in SQL adapter instead of a command.";
          };
        };

        serviceConfig = mkOption {
          type = types.attrs;
          default = { };
          example = literalExpression ''{ User = "wiki"; Group = "wiki"; }'';
          description = ''
            Settings for the unit the run and the adapter share: the user
            that can reach the app, credentials (`LoadCredential`), writable
            paths. Defaults to the firn-app-access system user and a
            hardened sandbox.
          '';
        };

        after = mkOption {
          type = types.listOf types.str;
          default = [ ];
          example = [ "wiki.service" ];
          description = "Units the app needs to be up first.";
        };

        interval = mkOption {
          type = types.str;
          default = "10min";
          description = "How often to check, besides whenever a members file changes.";
        };

        maxBlocksPerRun = mkOption {
          type = types.ints.positive;
          default = 5;
          description = ''
            Most accounts one run may block. A run that would block more
            blocks none and fails: a group that suddenly lost most of its
            members is more likely a mistake.
          '';
        };

        dryRun = mkOption {
          type = types.bool;
          default = true;
          description = ''
            Log what would be blocked or unblocked, and change nothing in the
            app. On by default: read the unit's journal once, then turn it
            off. Held names are published either way.
          '';
        };
      };
    }
  );

  sqlConfig =
    name: s:
    pkgs.writeText "firn-app-access-${name}-sql.json" (
      builtins.toJSON {
        inherit (s) identity queries;
        database =
          if s.database.type == "sqlite3" then
            {
              type = "sqlite3";
              inherit (s.database) path;
            }
          else
            {
              type = "postgres";
              inherit (s.database)
                host
                port
                user
                name
                psql
                ;
            };
      }
    );

  adapterArgv =
    name: app:
    if app.adapter.sql != null then
      [
        "${pkgs.python3}/bin/python3"
        "-I"
        "${./scripts/sql-adapter.py}"
        "${sqlConfig name app.adapter.sql}"
      ]
    else
      app.adapter.command;

  runConfig =
    name: app:
    pkgs.writeText "firn-app-access-${name}.json" (
      builtins.toJSON {
        inherit name;
        inherit (app)
          groups
          membersDir
          adminsFile
          maxBlocksPerRun
          dryRun
          ;
        adapter = adapterArgv name app;
        stateFile = "${stateDir name}/state.json";
        namesOut = if app.heldNamesFile != null then "${stateDir name}/names" else null;
      }
    );

  # The record of which blocks are firn's, from before the rename
  # (services.firn.accounts), so they're still lifted when people are back.
  carryOver =
    name:
    pkgs.writeShellScript "firn-app-access-${name}-carry-over" ''
      new=${stateDir name}
      old=${oldStateDir name}/state.json
      if [ ! -e "$new/state.json" ] && [ -f "$old" ]; then
        ${pkgs.coreutils}/bin/cp "$old" "$new/state.json"
        ${pkgs.coreutils}/bin/chown --reference="$new" "$new/state.json"
        echo "${name}: carried over which blocks are firn's from $old"
      fi
    '';

  publishNames =
    name: app:
    pkgs.writeShellScript "firn-app-access-${name}-publish" ''
      src=${stateDir name}/names
      dest=${escapeShellArg app.heldNamesFile}
      dir="$(dirname "$dest")"
      tmp="$dir/.$(basename "$dest").tmp"
      [ -f "$src" ] || exit 0
      [ -d "$dir" ] || ${pkgs.coreutils}/bin/install -d -m 0755 "$dir"
      if ! ${pkgs.diffutils}/bin/cmp -s "$src" "$dest"; then
        ${pkgs.coreutils}/bin/install -m 0644 "$src" "$tmp"
        ${pkgs.coreutils}/bin/mv -f "$tmp" "$dest"
      fi
    '';

  watched =
    app:
    optionals (app.groups != [ ] && app.membersDir != null) (
      map (g: "${app.membersDir}/${g}") app.groups ++ optional (app.adminsFile != null) app.adminsFile
    );

  appUnits =
    name: app:
    {
      services."firn-app-access-${name}" = {
        description = "Apply who may use ${name} to its accounts";
        wantedBy = [ "multi-user.target" ];
        after = app.after ++ optional hasAuthentik "firn-member-lists.service";
        wants = app.after;
        # Path and timer triggers can come in bursts; every run is short
        # and idempotent.
        unitConfig = {
          StartLimitIntervalSec = 0;
          RequiresMountsFor = [ "/var/lib/firn-app-access" ];
        };
        serviceConfig = mkMerge [
          {
            Type = "oneshot";
            ExecStartPre = "+${carryOver name}";
            ExecStart = "${python} ${./scripts/app-access.py} ${runConfig name app}";
            StateDirectory = "firn-app-access/${name}";
            StateDirectoryMode = "0700";
            # A static user, not DynamicUser: the state can then sit on
            # services.firn.stateDir's bind mount.
            User = mkDefault "firn-app-access";
            Group = mkDefault "firn-app-access";
            PrivateTmp = mkDefault true;
            ProtectSystem = mkDefault "strict";
            ProtectHome = mkDefault true;
            NoNewPrivileges = mkDefault true;
            PrivateDevices = mkDefault true;
            ProtectKernelTunables = mkDefault true;
            ProtectControlGroups = mkDefault true;
            RestrictSUIDSGID = mkDefault true;
            UMask = mkDefault "0077";
          }
          (mkIf (app.heldNamesFile != null) {
            ExecStopPost = "+${publishNames name app}";
          })
          app.serviceConfig
        ];
      };
      timers."firn-app-access-${name}" = {
        wantedBy = [ "timers.target" ];
        timerConfig = {
          OnBootSec = app.interval;
          OnUnitInactiveSec = app.interval;
        };
      };
    }
    // optionalAttrs (watched app != [ ]) {
      paths."firn-app-access-${name}" = {
        wantedBy = [ "paths.target" ];
        pathConfig.PathChanged = watched app;
      };
    };
in
{
  imports = [ ../../lib/state-option.nix ];

  options.services.firn.appAccess = mkOption {
    type = types.attrsOf appType;
    default = { };
    description = ''
      Apps whose own accounts follow who may use them: the accounts of
      people outside the app's groups, or disabled, are blocked (never
      deleted) and unblocked when they're back, and the names the app holds
      can't be taken by someone joining. One unit per app,
      firn-app-access-<name>.
    '';
  };

  config = mkIf (cfg != { }) (mkMerge [
    (mkIf (firnState != null) (
      state.relocate {
        name = "firn-app-access";
        source = "${firnState}/app-access";
        target = "/var/lib/firn-app-access";
        # Each app's unit owns its own directory (StateDirectory=). Oldest
        # first: a later copy wins. What was services.firn.accounts' state,
        # under DynamicUser, then a static user, then on stateDir; then
        # this module's own, from before stateDir.
        oldPaths = [
          "/var/lib/private/firn-accounts"
          "/var/lib/firn-accounts"
          "${firnState}/accounts"
          "/var/lib/firn-app-access"
        ];
      }
    ))
    (optionalAttrs (options.services ? firn.authentik) {
      services.firn.authentik.memberLists.groups = unique (concatMap (app: app.groups) (attrValues cfg));
    })
    {
      users.users.firn-app-access = {
        isSystemUser = true;
        group = "firn-app-access";
      };
      users.groups.firn-app-access = { };

      assertions = concatLists (
        mapAttrsToList (name: app: [
          {
            assertion = builtins.match "[A-Za-z0-9_-]+" name != null;
            message = "services.firn.appAccess.${name}: names may use letters, digits, '_' and '-' (each becomes a unit and a file name).";
          }
          {
            assertion = (app.adapter.command != null) != (app.adapter.sql != null);
            message = "services.firn.appAccess.${name}: set exactly one of adapter.command and adapter.sql.";
          }
          {
            assertion = app.groups == [ ] || app.membersDir != null;
            message = "services.firn.appAccess.${name}: groups needs membersDir, which defaults to Authentik's lists only when services.firn.authentik is enabled on this host.";
          }
          {
            assertion = !checkGroups || all (g: elem g knownGroups) app.groups;
            message = "services.firn.appAccess.${name}: ${
              concatStringsSep ", " (filter (g: !(elem g knownGroups)) app.groups)
            } not declared in services.firn.authentik.groups.";
          }
          {
            assertion =
              app.adapter.sql == null
              || (
                if app.adapter.sql.database.type == "sqlite3" then
                  app.adapter.sql.database.path != null
                else
                  app.adapter.sql.database.user != null && app.adapter.sql.database.name != null
              );
            message = "services.firn.appAccess.${name}: adapter.sql.database needs path (sqlite3), or user and name (postgres).";
          }
        ]) cfg
      );

      warnings = concatLists (
        mapAttrsToList (
          name: app:
          optional (app.groups != [ ] && app.dryRun)
            "services.firn.appAccess.${name} is in dryRun: it logs what it would block and changes nothing. Check `journalctl -u firn-app-access-${name}`, then set dryRun = false."
        ) cfg
      );

      systemd = mkMerge (mapAttrsToList appUnits cfg);
    }
  ]);
}
