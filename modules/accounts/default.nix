# App accounts that follow the directory.
#
# For each services.firn.accounts.<name>, firn-accounts-<name>.service runs
# reconcile.py (the policy) against the app's adapter (the primitives):
# blocks accounts of people outside accessGroup and lifts its own blocks
# when they're back, links accounts known by an old ID to the new one, and
# publishes the names the app holds so sign-up refuses them. It runs every
# `interval` and whenever the members file or the subject map changes.
#
# firn knows no app: an adapter is a command speaking a small JSON protocol
# (see reconcile.py), or the built-in SQL adapter with the app's queries in
# config. The run and the adapter share one unit, so the app's credentials
# stay there (serviceConfig.LoadCredential) and firn holds none.
#
# Held names: the directory's held-names directory is root's, so the run
# writes the list into its own state directory and a root ExecStopPost
# moves it in, whole, only when it changed. ExecStopPost runs even when
# the run failed, so a link conflict or a tripped guard doesn't stop names
# being published.
{
  config,
  lib,
  pkgs,
  options,
  ...
}:
with lib;
let
  cfg = config.services.firn.accounts;
  hasDirectory = options.services ? firn.directory && config.services.firn.directory.enable;
  python = "${pkgs.python3}/bin/python3 -I";
  state = import ../../lib/state.nix { inherit lib pkgs; };
  firnState = config.services.firn.stateDir;

  stateDir = name: "/var/lib/firn-accounts/${name}";

  sqlConfig =
    name: s:
    pkgs.writeText "firn-accounts-${name}-sql.json" (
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
        "${./sql-adapter.py}"
        "${sqlConfig name app.adapter.sql}"
      ]
    else
      app.adapter.command;

  runConfig =
    name: app:
    pkgs.writeText "firn-accounts-${name}.json" (
      builtins.toJSON {
        inherit name;
        inherit (app)
          membersFile
          subjectMap
          maxBlocksPerRun
          dryRun
          ;
        adapter = adapterArgv name app;
        stateFile = "${stateDir name}/state.json";
        namesOut = if app.heldNamesFile != null then "${stateDir name}/names" else null;
      }
    );

  publishNames =
    name: app:
    pkgs.writeShellScript "firn-accounts-${name}-publish" ''
      src=${stateDir name}/names
      dest=${escapeShellArg app.heldNamesFile}
      tmp="$(dirname "$dest")/.$(basename "$dest").tmp"
      [ -f "$src" ] || exit 0
      if ! ${pkgs.diffutils}/bin/cmp -s "$src" "$dest"; then
        ${pkgs.coreutils}/bin/install -m 0644 "$src" "$tmp"
        ${pkgs.coreutils}/bin/mv -f "$tmp" "$dest"
      fi
    '';

  watched =
    app:
    filter (p: p != null) [
      app.membersFile
      app.subjectMap
    ];

  appUnits =
    name: app:
    {
      services."firn-accounts-${name}" = {
        description = "Keep ${name}'s accounts in line with the directory";
        wantedBy = [ "multi-user.target" ];
        inherit (app) after;
        wants = app.after;
        # Path and timer triggers can come in bursts; every run is short
        # and idempotent.
        unitConfig = {
          StartLimitIntervalSec = 0;
          RequiresMountsFor = [ "/var/lib/firn-accounts" ];
        };
        serviceConfig = mkMerge [
          {
            Type = "oneshot";
            ExecStart = "${python} ${./reconcile.py} ${runConfig name app}";
            StateDirectory = "firn-accounts/${name}";
            StateDirectoryMode = "0700";
            # A static user, not DynamicUser: the state can then sit on
            # services.firn.stateDir's bind mount.
            User = mkDefault "firn-accounts";
            Group = mkDefault "firn-accounts";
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
      timers."firn-accounts-${name}" = {
        wantedBy = [ "timers.target" ];
        timerConfig = {
          OnBootSec = app.interval;
          OnUnitInactiveSec = app.interval;
        };
      };
    }
    // optionalAttrs (watched app != [ ]) {
      paths."firn-accounts-${name}" = {
        wantedBy = [ "paths.target" ];
        pathConfig.PathChanged = watched app;
      };
    };
in
{
  imports = [
    ./options.nix
    ../../lib/state-option.nix
  ];

  config = mkIf (cfg != { }) (mkMerge [
    (mkIf (firnState != null) (
      state.relocate {
        name = "firn-accounts";
        source = "${firnState}/accounts";
        target = "/var/lib/firn-accounts";
        # Each app's unit owns its own directory (StateDirectory=).
        oldPaths = [
          "/var/lib/firn-accounts"
          "/var/lib/private/firn-accounts"
        ];
      }
    ))
    {
      users.users.firn-accounts = {
        isSystemUser = true;
        group = "firn-accounts";
      };
      users.groups.firn-accounts = { };

      assertions = concatLists (
        mapAttrsToList (name: app: [
          {
            assertion = builtins.match "[A-Za-z0-9_-]+" name != null;
            message = "services.firn.accounts.${name}: names may use letters, digits, '_' and '-' (each becomes a unit and a file name).";
          }
          {
            assertion = (app.adapter.command != null) != (app.adapter.sql != null);
            message = "services.firn.accounts.${name}: set exactly one of adapter.command and adapter.sql.";
          }
          {
            assertion = app.accessGroup == null || app.membersFile != null;
            message = "services.firn.accounts.${name}: accessGroup needs membersFile, which defaults to the directory's file only when services.firn.directory is enabled on this host.";
          }
          {
            assertion =
              app.accessGroup == null
              || !hasDirectory
              || config.services.firn.directory.groups ? ${app.accessGroup};
            message = "services.firn.accounts.${name}: accessGroup ${toString app.accessGroup} is not declared in services.firn.directory.groups.";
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
            message = "services.firn.accounts.${name}: adapter.sql.database needs path (sqlite3), or user and name (postgres).";
          }
        ]) cfg
      );

      warnings = concatLists (
        mapAttrsToList (
          name: app:
          optional (app.accessGroup != null && app.dryRun)
            "services.firn.accounts.${name} is in dryRun: it logs what it would block and changes nothing. Check `journalctl -u firn-accounts-${name}`, then set dryRun = false."
        ) cfg
      );

      systemd = mkMerge (mapAttrsToList appUnits cfg);
    }
  ]);
}
