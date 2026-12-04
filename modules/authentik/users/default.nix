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
  inherit (import ../../../lib/types.nix { inherit lib; }) secretPath;
  inherit (import ../lib.nix { inherit config lib options pkgs; })
    hasDeclared
    akServiceProperties
    akPython
    akRun
    ;

  # People and groups: users.py applies them to Authentik, on every deploy
  # and every few minutes. Always on, also with nothing declared, so that
  # removing the last person disables them.

  usersConfig = pkgs.writeText "firn-users.json" (
    builtins.toJSON {
      users = mapAttrs (_: u: {
        inherit (u) id uidNumber email displayName;
        groups = unique u.groups;
        initialPassword = u.initialPasswordFile != null;
        inherit (u) builtIn;
      }) cfg.users;
      reserved = cfg.reservedUsernames;
      reservedPrefixes = map toLower cfg.reservedPrefixes;
      inherit (cfg) ownRoles;
      groups = mapAttrs (_: g: { inherit (g) admin gidNumber; }) cfg.groups;
      maxRemovals = cfg.maxUserRemovals;
    }
  );

  duplicates = l: attrNames (filterAttrs (_: v: length v > 1) (groupBy id l));

  userValues = f: filter (v: v != null) (map f (attrValues cfg.users));

  # uid and gid numbers: config pins from 20000-28999, what firn and stratus
  # ship has 29000-29999, firn gives 30000 and up. One range for people and
  # groups, since a person's own group has their number.
  pinned = userValues (u: u.uidNumber) ++ filter (n: n != null) (mapAttrsToList (_: g: g.gidNumber) cfg.groups);
  nextFree = findFirst (n: !elem n pinned) null (range 20000 28999);
  numberType = types.nullOr (types.ints.between 20000 59999);
  isShippedNumber = n: n != null && n >= 29000 && n <= 29999;

  # Names starting with a reserved prefix belong to firn and stratus: only
  # what they ship may have one, so a new release never collides with
  # anyone's account or group.
  isReserved = name: any (p: hasPrefix (toLower p) (toLower name)) cfg.reservedPrefixes;
  prefixList = concatMapStringsSep ", " (p: "`${p}`") cfg.reservedPrefixes;
  shipped = cfg.shipped;
  strangers = what: names: filter (n: isReserved n && !(shipped.${what} ? ${n})) names;

  # What differs from what was shipped, per field.
  userDrift =
    name: s:
    let
      u = cfg.users.${name};
    in
    if !(cfg.users ? ${name}) then
      [ "the account itself (removed)" ]
    else
      optional (u.id != s.id) "id"
    ++ optional (u.uidNumber != s.uidNumber) "uidNumber"
    ++ optional (sort lessThan (unique u.groups) != sort lessThan (unique s.groups)) "groups"
    ++ optional (!u.builtIn) "builtIn"
    ++ optional (u.initialPasswordFile != null) "initialPasswordFile";
  groupDrift =
    name: s:
    let
      g = cfg.groups.${name};
    in
    if !(cfg.groups ? ${name}) then
      [ "the group itself (removed)" ]
    else
      optional (g.gidNumber != s.gidNumber) "gidNumber" ++ optional (g.admin != s.admin) "admin";

  usersCommand = pkgs.writeShellScriptBin "firn-users" ''
    export PATH=${makeBinPath [ pkgs.coreutils pkgs.gnused ]}:$PATH
    export FIRN_USERS_RUN=${
      pkgs.writeShellScript "firn-users-run" (akRun {
        script = ./scripts/users-cli.py;
        passEnvironment = [ "FIRN_ACTION" "FIRN_USER" ];
      })
    }
    exec ${pkgs.runtimeShell} ${./scripts/firn-users.sh} "$@"
  '';
in
{
  options.services.firn.authentik = {
    users = mkOption {
      type = types.attrsOf (
        types.submodule {
          options = {
            id = mkOption {
              type = types.nullOr (
                types.strMatching "[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}"
              );
              default = null;
              example = "6f1c2b0a-4d1e-4c55-9a53-0b7c1f3f2d11";
              description = ''
                Permanent ID, a lowercase UUID; required (`uuidgen` makes
                one). Apps know the person by it, so it survives renames and
                a rebuilt database. Never change it: that would be a
                different person, and applying it fails.
              '';
            };
            uidNumber = mkOption {
              type = numberType;
              default = null;
              example = 20001;
              description = ''
                The person's uid number, also their own group's gid: who owns
                their files, on shares and wherever Authentik's LDAP is read.
                Required, unique among people and groups, from 20000-28999
                (the build error names the next free one). Someone taken over
                keeps the number they were given (30000 and up), as
                `firn-users show` prints it. Never change it once files carry
                it, and never reuse one: firn refuses a number it gave
                before.
              '';
            };
            email = mkOption {
              type = types.nullOr types.str;
              default = null;
              description = "Email address. null = not owned by config.";
            };
            displayName = mkOption {
              type = types.nullOr types.str;
              default = null;
              description = "Display name. null = not owned by config (the username at first).";
            };
            groups = mkOption {
              type = types.listOf types.str;
              default = [ ];
              description = ''
                Every group the person is in: names from
                services.firn.authentik.groups, or "authentik Admins".
                Memberships added elsewhere are removed.
              '';
            };
            initialPasswordFile = mkOption {
              type = types.nullOr secretPath;
              default = null;
              description = ''
                File with the person's first password, read at runtime. Used
                only when they're first created; after that the password is
                theirs. `null` = no password: an admin sends them a reset
                link. Not for built-in accounts: they have `passwordFile`.
              '';
            };
            builtIn = mkOption {
              type = types.bool;
              default = false;
              description = ''
                An account the system itself relies on, such as an admin
                account or one a service signs in with, rather than a person.
                It's made on the first deploy even with no password, so its
                name and ID can't be taken first, and an existing account is
                never taken over in its place: the deploy fails instead. Its
                password is always `passwordFile`'s.
              '';
            };
            passwordFile = mkOption {
              type = types.nullOr secretPath;
              default = null;
              description = ''
                Built-in accounts only: file with the password, read at
                runtime. A password changed in Authentik is set back to it
                within minutes. `null` = no password works, so nobody can sign
                in as it.
              '';
            };
            usedBy = mkOption {
              type = types.listOf types.str;
              default = [ ];
              example = [ "netdata" ];
              description = ''
                Built-in accounts only: what signs in as it. While this isn't
                empty, the build fails until `passwordFile` is set.
              '';
            };
          };
        }
      );
      default = { };
      description = ''
        People config owns, keyed by username. Everyone else is managed in
        Authentik and left alone. Someone removed from here is disabled, not
        deleted.
      '';
    };

    groups = mkOption {
      type = types.attrsOf (
        types.submodule {
          options.admin = mkOption {
            type = types.bool;
            default = false;
            description = "Whether members are Authentik admins.";
          };
          options.gidNumber = mkOption {
            type = numberType;
            default = null;
            example = 20100;
            description = ''
              The group's gid number: which group owns files. Required,
              unique among people and groups, from 20000-28999 (the build
              error names the next free one); a group taken over keeps the
              one it was given, as `firn-users show-group` prints it.
            '';
          };
        }
      );
      default = { };
      example = literalExpression "{ family = { }; operators.admin = true; }";
      description = ''
        Groups to create, keyed by name. Members who aren't declared people
        are managed in Authentik. A group removed from here is left as it
        is.
      '';
    };

    reservedUsernames = mkOption {
      type = types.listOf types.str;
      default = [ ];
      example = [ "alerts" ];
      description = ''
        Usernames held for accounts that don't exist in Authentik yet. Firn
        reports any account outside config that has one, and they can't be
        declared in `users`.
      '';
    };

    reservedPrefixes = mkOption {
      type = types.listOf types.str;
      default = [ ];
      internal = true;
      description = ''
        Name prefixes only what firn and stratus ship may use, for people
        and groups alike, compared without case: `firn`, plus `stratus`
        with stratus.
      '';
    };

    # Accounts and groups firn and stratus ship: put into users and groups,
    # and checked at build to have exactly these values. Operators set only
    # the rest (passwordFile, email, displayName).
    shipped = {
      users = mkOption {
        internal = true;
        default = { };
        type = types.attrsOf (
          types.submodule {
            options = {
              id = mkOption { type = types.str; };
              uidNumber = mkOption { type = types.int; };
              groups = mkOption {
                type = types.listOf types.str;
                default = [ ];
              };
            };
          }
        );
      };
      groups = mkOption {
        internal = true;
        default = { };
        type = types.attrsOf (
          types.submodule {
            options = {
              gidNumber = mkOption { type = types.int; };
              admin = mkOption {
                type = types.bool;
                default = false;
              };
            };
          }
        );
      };
    };

    # Roles firn gives (joining's inviters), not reported as given in
    # Authentik.
    ownRoles = mkOption {
      type = types.listOf types.str;
      default = [ ];
      internal = true;
    };

    maxUserRemovals = mkOption {
      type = types.ints.unsigned;
      default = 5;
      description = ''
        Most people that removing them from users may disable at once. When
        more are gone none is disabled and firn-users.service fails, so a
        broken config can't lock everybody out.
      '';
    };
  };

  config = mkIf cfg.enable (mkMerge [
    # ── What firn and stratus ship ──────────────────────────────────────────
    {
      services.firn.authentik.reservedPrefixes = [ "firn" ];

      # The superuser. Dormant until it has a passwordFile; akadmin, from
      # bootstrap, is separate.
      services.firn.authentik.shipped.users.firn_admin = {
        id = "4296200c-b0c5-4f88-8d7f-fae0cc437343";
        uidNumber = 29000;
        groups = [ "authentik Admins" ];
      };

      services.firn.authentik.users = mapAttrs (_: s: {
        inherit (s) id uidNumber groups;
        builtIn = true;
      }) shipped.users;
      services.firn.authentik.groups = mapAttrs (_: s: { inherit (s) gidNumber admin; }) shipped.groups;

      assertions =
        [
          {
            assertion = strangers "users" (attrNames cfg.users) == [ ];
            message = "services.firn.authentik.users: ${concatStringsSep ", " (strangers "users" (attrNames cfg.users))} starts with ${prefixList}, which only accounts firn and stratus ship may use. Pick another username.";
          }
          {
            assertion = strangers "groups" (attrNames cfg.groups) == [ ];
            message = "services.firn.authentik.groups: ${concatStringsSep ", " (strangers "groups" (attrNames cfg.groups))} starts with ${prefixList}, which only groups firn and stratus ship may use. Pick another name.";
          }
          {
            assertion = all (u: !isShippedNumber u.uidNumber) (attrValues (removeAttrs cfg.users (attrNames shipped.users)))
              && all (g: !isShippedNumber g.gidNumber) (attrValues (removeAttrs cfg.groups (attrNames shipped.groups)));
            message = "services.firn.authentik: uid/gid numbers 29000-29999 are for accounts and groups firn and stratus ship; ${
              concatStringsSep ", " (
                attrNames (filterAttrs (_: u: isShippedNumber u.uidNumber) (removeAttrs cfg.users (attrNames shipped.users)))
                ++ attrNames (filterAttrs (_: g: isShippedNumber g.gidNumber) (removeAttrs cfg.groups (attrNames shipped.groups)))
              )
            } uses one. The next free number is ${toString nextFree}.";
          }
        ]
        ++ mapAttrsToList (name: s: {
          assertion = userDrift name s == [ ];
          message = "services.firn.authentik.users.${name}: ${concatStringsSep ", " (userDrift name s)} changed, but ${name} is shipped with fixed values. Only passwordFile, usedBy, email and displayName are yours to set.";
        }) shipped.users
        ++ mapAttrsToList (name: s: {
          assertion = groupDrift name s == [ ];
          message = "services.firn.authentik.groups.${name}: ${concatStringsSep ", " (groupDrift name s)} changed, but ${name} is shipped with fixed values.";
        }) shipped.groups
        # Names every app takes: lowercase, a letter first, exactly one `_`
        # (Pixelfed allows one separator, Gitea none doubled, WriteFreely
        # aside). Groups may have more.
        ++ mapAttrsToList (name: s: {
          assertion = builtins.match "[a-z][a-z0-9]*_[a-z0-9]+" name != null && isReserved name && isShippedNumber s.uidNumber;
          message = "shipped account ${name}: needs a reserved prefix, one `_`, lowercase letters and digits, and a number from 29000-29999.";
        }) shipped.users
        ++ mapAttrsToList (name: s: {
          assertion = builtins.match "[a-z][a-z0-9]*(_[a-z0-9]+)+" name != null && isReserved name && isShippedNumber s.gidNumber;
          message = "shipped group ${name}: needs a reserved prefix, lowercase letters, digits and single `_`, and a number from 29000-29999.";
        }) shipped.groups;
    }
    # ── People and groups ───────────────────────────────────────────────────
    {
      assertions =
        [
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
            assertion = duplicates (map toString pinned) == [ ];
            message = "services.firn.authentik: uid/gid numbers declared twice: ${concatStringsSep ", " (duplicates (map toString pinned))}. People and groups share one range, since a person's own group has their number.";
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
              assertion = u.uidNumber != null;
              message = "services.firn.authentik.users.${name}.uidNumber is missing: the number their files are owned by. The next free one is ${toString nextFree}; for someone who already exists, `firn-users show ${name}` on the server prints theirs.";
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
              assertion = !(u.builtIn && u.initialPasswordFile != null);
              message = "services.firn.authentik.users.${name}: a built-in account's password is always its passwordFile's; initialPasswordFile is for people.";
            }
            {
              assertion = u.builtIn || (u.passwordFile == null && u.usedBy == [ ]);
              message = "services.firn.authentik.users.${name}: passwordFile and usedBy are for built-in accounts (builtIn = true). For a person, initialPasswordFile sets the first password.";
            }
            {
              assertion = u.usedBy == [ ] || u.passwordFile != null;
              message = "services.firn.authentik.users.${name}.passwordFile isn't set, but ${concatStringsSep ", " u.usedBy} signs in as ${name}.";
            }
            {
              assertion = !(elem (toLower name) (map toLower cfg.reservedUsernames));
              message = "services.firn.authentik.users: ${name} is in reservedUsernames.";
            }
            {
              assertion = all (g: cfg.groups ? ${g} || g == "authentik Admins") u.groups;
              message = "services.firn.authentik.users.${name}.groups: ${
                concatStringsSep ", " (filter (g: !(cfg.groups ? ${g} || g == "authentik Admins")) u.groups)
              } not declared in services.firn.authentik.groups.";
            }
          ]) cfg.users
        )
        ++ mapAttrsToList (name: g: {
          assertion = g.gidNumber != null;
          message = "services.firn.authentik.groups.${name}.gidNumber is missing: the number its files are owned by. The next free one is ${toString nextFree}; for a group that already exists, `firn-users show-group ${name}` on the server prints its.";
        }) cfg.groups;
    }
    {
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
          ExecStart = akPython ./scripts/users.py;
          WorkingDirectory = "/var/lib/authentik";
          TimeoutStartSec = 300;
          LoadCredential =
            toList (akServiceProperties.LoadCredential or [ ])
            ++ mapAttrsToList (name: u: "user-${name}:${u.initialPasswordFile}") (
              filterAttrs (_: u: u.initialPasswordFile != null) cfg.users
            )
            ++ mapAttrsToList (name: u: "password-${name}:${u.passwordFile}") (
              filterAttrs (_: u: u.passwordFile != null) cfg.users
            );
        };
      };
      # Also when apps read member lists: everyone listed needs an ID.
      systemd.timers.firn-users = mkIf (
        hasDeclared || cfg.reservedUsernames != [ ] || cfg.memberLists.groups != [ ]
      ) {
        wantedBy = [ "timers.target" ];
        timerConfig = {
          OnBootSec = "5min";
          OnUnitInactiveSec = "5min";
        };
      };
    }
  ]);
}
