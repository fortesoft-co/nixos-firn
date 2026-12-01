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
  inherit (import ./common.nix { inherit config lib options pkgs; })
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
    enable = mkEnableOption "Authentik identity provider";

    settings = mkOption {
      type = types.attrs;
      default = { };
      description = ''
        Freeform authentik config, rendered to /etc/authentik/config.yml and
        deep-merged with the typed shorthands below (email, database). This is
        the full escape hatch — any key from authentik's config reference can
        be set here and never lags upstream. Typed shorthands are merged
        underneath, so keys here win on leaf conflicts. Never put secrets here
        (the Nix store is world-readable) — use services.firn.authentik.secrets.
      '';
    };

    email = mkOption {
      type = types.submodule {
        freeformType = types.attrs;
        options = {
          host = mkOption {
            type = types.str;
            default = "localhost";
            description = "SMTP host.";
          };
          port = mkOption {
            type = types.port;
            default = 25;
            description = "SMTP port.";
          };
          username = mkOption {
            type = types.nullOr types.str;
            default = null;
            description = ''
              SMTP username. The password is NOT set here — declare it via
              services.firn.authentik.secrets.AUTHENTIK_EMAIL__PASSWORD.
            '';
          };
          use_tls = mkOption {
            type = types.bool;
            default = false;
            description = "Use STARTTLS for SMTP.";
          };
          use_ssl = mkOption {
            type = types.bool;
            default = false;
            description = "Use implicit TLS (SMTPS) for SMTP.";
          };
          from = mkOption {
            type = types.str;
            default = "authentik@localhost";
            description = "From address for authentik email.";
          };
        };
      };
      default = { };
      description = ''
        Email shorthand → settings.email. The SMTP password is a secret —
        declare it via services.firn.authentik.secrets.AUTHENTIK_EMAIL__PASSWORD (the env
        var authentik reads for the password).
      '';
    };

    database = mkOption {
      type = types.submodule {
        options = {
          create = mkOption {
            type = types.bool;
            default = true;
            description = ''
              Let this module provision a local postgresql database + user via
              services.authentik.createDatabase. Set false to use an external
              database (configure settings.postgresql yourself via
              services.firn.authentik.settings). The local postgres data lives at
              services.postgresql.dataDir (default /var/lib/postgresql) —
              relocate it separately if you need it on an external drive; this
              option does not manage the postgres data directory.
            '';
          };
        };
      };
      default = { };
      description = "Database configuration shorthand.";
    };

    environment = mkOption {
      type = types.attrsOf types.str;
      default = { };
      description = ''
        Non-secret environment variables for the authentik server/worker/migrate
        (written to the Nix store — do NOT put secrets here). Applied via systemd
        Environment, not the env file (which is secrets only). Bootstrap email
        (AUTHENTIK_BOOTSTRAP_EMAIL) is added here automatically.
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
        Where Authentik's files live (media, certificates; its database is
        separate, see services.firn.authentik.database). Anything but
        /var/lib/authentik is bind-mounted there, with a static authentik
        user instead of upstream's DynamicUser; data already in
        /var/lib/authentik (or /var/lib/private/authentik) is copied over
        once. The parent must be mounted by the host.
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
