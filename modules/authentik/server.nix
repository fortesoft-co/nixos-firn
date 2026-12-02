# The Authentik server itself: settings, database, environment, where its
# state lives.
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
  inherit (import ./lib.nix { inherit config lib options pkgs; })
    hasServerSecrets
    secretsEnvFile
    ;

  state = import ../../lib/state.nix { inherit lib pkgs; };

  # Non-secret env = caller env + the bootstrap email (AUTHENTIK_BOOTSTRAP_EMAIL),
  # applied to all three authentik units via systemd Environment.
  effectiveEnvironment = cfg.environment
    // optionalAttrs (cfg.bootstrap.email != null) { AUTHENTIK_BOOTSTRAP_EMAIL = cfg.bootstrap.email; };
in
{
  options.services.firn.authentik = {
    enable = mkEnableOption "Authentik: its server, worker and database";

    settings = mkOption {
      type = types.attrs;
      default = { };
      description = ''
        Authentik's settings, written to its `config.yml`, for anything the other
        options don't cover: see Authentik's
        [configuration reference](https://docs.goauthentik.io/install-config/configuration/).
        Wins over `email` and `database` where both set a value. In the Nix store,
        so no secrets: those go in `secrets`.
      '';
    };

    email = mkOption {
      type = types.submodule {
        freeformType = types.attrs;
        options = {
          host = mkOption {
            type = types.str;
            default = "localhost";
            description = ''
              SMTP server.
            '';
          };
          port = mkOption {
            type = types.port;
            default = 25;
            description = ''
              SMTP port.
            '';
          };
          username = mkOption {
            type = types.nullOr types.str;
            default = null;
            description = ''
              SMTP user name. The password goes in
              `secrets.AUTHENTIK_EMAIL__PASSWORD`.
            '';
          };
          use_tls = mkOption {
            type = types.bool;
            default = false;
            description = ''
              Switch to TLS after connecting (STARTTLS, usually port 587).
            '';
          };
          use_ssl = mkOption {
            type = types.bool;
            default = false;
            description = ''
              Connect with TLS from the start (usually port 465).
            '';
          };
          from = mkOption {
            type = types.str;
            default = "authentik@localhost";
            description = ''
              Sender address.
            '';
          };
        };
      };
      default = { };
      description = ''
        Sending email, as in Authentik's `email` settings; other keys are passed on
        as they are. The password goes in `secrets.AUTHENTIK_EMAIL__PASSWORD`.
      '';
    };

    database = mkOption {
      type = types.submodule {
        options = {
          create = mkOption {
            type = types.bool;
            default = true;
            description = ''
              Create a local PostgreSQL database and user. `false` = use your own, set
              in `settings.postgresql`. The local database lives in PostgreSQL's own data
              directory, not in `stateDir`.
            '';
          };
        };
      };
      default = { };
      description = ''
        Authentik's database.
      '';
    };

    environment = mkOption {
      type = types.attrsOf types.str;
      default = { };
      description = ''
        Environment variables for Authentik that aren't secret: they're in the
        Nix store. Secrets go in `secrets`.
      '';
    };

    stateDir = mkOption {
      type = types.str;
      default =
        if config.services.firn.stateDir != null then
          "${config.services.firn.stateDir}/authentik"
        else
          "/var/lib/authentik";
      defaultText = literalExpression ''"''${services.firn.stateDir}/authentik", or "/var/lib/authentik" when that is null'';
      description = ''
        Where Authentik keeps its files: uploaded media and certificates. Its
        database is separate (see `database`). Anything other than
        `/var/lib/authentik` is mounted there, and files already in the old place
        are copied over once. The parent directory must be mounted by the host.
      '';
    };
  };

  config = mkIf cfg.enable (mkMerge [
    # ── Upstream surface ────────────────────────────────────────────────────
    {
      services.authentik = {
        enable = true;
        createDatabase = cfg.database.create;

        # Freeform settings deep-merged with the email shorthand. The upstream
        # module sets settings.postgresql defaults itself when createDatabase,
        # so we don't duplicate that here.
        settings = mkMerge [
          cfg.settings
          { email = cfg.email; }
        ];

        # When there are server secrets, use the assembled env file; otherwise
        # fall through to a caller-supplied environmentFile (the escape hatch for
        # another secrets backend). Both null → upstream default (no env file).
        environmentFile = if hasServerSecrets then secretsEnvFile else cfg.environmentFile;
      };

      # Non-secret env applied to all three authentik units (server/worker/
      # migrate) via systemd Environment — NOT the env file (secrets only).
      # Includes the bootstrap email (AUTHENTIK_BOOTSTRAP_EMAIL).
      systemd.services.authentik.environment = effectiveEnvironment;
      systemd.services.authentik-worker.environment = effectiveEnvironment;
      systemd.services.authentik-migrate.environment = effectiveEnvironment;
    }

    # ── State relocation (bind mount) ──────────────────────────────────────
    # Upstream uses StateDirectory=authentik + DynamicUser=true, which can't
    # sit on a bind mount (systemd would move it to /var/lib/private), so a
    # relocated Authentik runs as a static authentik user. Slightly less
    # isolation than upstream's DynamicUser. Leaving stateDir at the default
    # keeps upstream's DynamicUser (media on the root fs).
    (mkIf (cfg.stateDir != "/var/lib/authentik") (mkMerge [
      (state.relocate {
        name = "authentik";
        source = cfg.stateDir;
        target = "/var/lib/authentik";
        owner = "authentik:authentik";
        oldPaths = [ "/var/lib/authentik" "/var/lib/private/authentik" ];
      })
      {
        users.users.authentik = {
          isSystemUser = true;
          group = "authentik";
        };
        users.groups.authentik = { };
        systemd.services = genAttrs [ "authentik" "authentik-worker" "authentik-migrate" ] (_: {
          serviceConfig.DynamicUser = mkForce false;
          unitConfig.RequiresMountsFor = [ "/var/lib/authentik" ];
        });
      }
    ]))
  ]);
}
