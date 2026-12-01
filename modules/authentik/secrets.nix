# Server and bootstrap secrets: assembled from runtime files into the env
# files the units read.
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
  inherit (import ../../lib/types.nix { inherit lib; }) secretPath;
  inherit (import ./common.nix { inherit config lib options pkgs; })
    effectiveSecrets
    hasServerSecrets
    outpostTokens
    secretsEnvFile
    outpostEnvFile
    ;

  hasOutpostTokens = outpostTokens != { };

  needsAssembly = hasServerSecrets || hasOutpostTokens;

  # Units that must wait for the assembly oneshot: the three server units when
  # there are server secrets, plus each enabled outpost with a token key.
  assemblyDependents =
    (if hasServerSecrets then [
      "authentik.service"
      "authentik-worker.service"
      "authentik-migrate.service"
    ] else [ ])
    ++ optional (outpostTokens ? proxy) "authentik-proxy.service"
    ++ optional (outpostTokens ? ldap) "authentik-ldap.service";
in
{
  options.services.firn.authentik = {
    secrets = mkOption {
      type = types.attrsOf secretPath;
      default = { };
      example = literalExpression ''
        {
          AUTHENTIK_SECRET_KEY = config.age.secrets.authentik-secret-key.path;
          AUTHENTIK_EMAIL__PASSWORD = "/run/secrets/authentik-email";
        }
      '';
      description = ''
        Secrets injected as environment variables at runtime. Each attribute
        maps an env var name (as authentik expects it, e.g.
        AUTHENTIK_SECRET_KEY, AUTHENTIK_EMAIL__PASSWORD) to the runtime path
        of a file holding the raw value, from any secrets tool (agenix,
        sops-nix, ...). The module assembles them into a single root-only
        environment file consumed by services.authentik.environmentFile, so
        the values never reach the Nix store.

        AUTHENTIK_SECRET_KEY is mandatory (authentik won't start without it);
        generate one with `openssl rand -base64 60`.
      '';
    };

    environmentFile = mkOption {
      type = types.nullOr secretPath;
      default = null;
      description = ''
        Path to a pre-existing environment file (systemd EnvironmentFile format)
        — the escape hatch for another secrets backend. Used only when
        services.firn.authentik.secrets is empty (otherwise the module's assembled env file
        is used). Provide AUTHENTIK_SECRET_KEY (and any other required vars) in it.
      '';
    };

    bootstrap = mkOption {
      type = types.submodule {
        options = {
          email = mkOption {
            type = types.nullOr types.str;
            default = null;
            description = ''
              Email for the akadmin user, seeded on first start (while no admin
              exists). Non-secret — stored in the Nix store. Set together with a
              password to skip the /setup flow and pre-create the admin.
            '';
          };
          passwordFile = mkOption {
            type = types.nullOr secretPath;
            default = null;
            description = ''
              Runtime path to a file containing the plaintext akadmin password
              (mapped to AUTHENTIK_BOOTSTRAP_PASSWORD, read only on first
              start). Mutually exclusive with passwordHashFile. The value is
              assembled into the root-only env file at runtime — never the
              Nix store.
            '';
          };
          passwordHashFile = mkOption {
            type = types.nullOr secretPath;
            default = null;
            description = ''
              Runtime path to a file containing a pre-hashed akadmin password (the
              value of AUTHENTIK_BOOTSTRAP_PASSWORD_HASH). Preferred over
              passwordFile. Generate the hash with the upstream `ak` helper
              (e.g. `ak hash_password`). Mutually exclusive with passwordFile.
            '';
          };
          tokenFile = mkOption {
            type = types.nullOr secretPath;
            default = null;
            description = ''
              Runtime path to a file containing an API token for akadmin
              (AUTHENTIK_BOOTSTRAP_TOKEN), seeded on first start. Lets you drive
              authentik via API/Terraform after bootstrap without a GUI login.
            '';
          };
        };
      };
      default = { };
      description = ''
        One-time bootstrap of the akadmin user (skips the /setup flow). Read by
        authentik only on the first startup while no admin exists; afterwards
        ignored (manage the admin via the UI/API/blueprints). For ongoing
        declarative config (apps, providers, flows, outposts), use
        services.firn.authentik.blueprints.
      '';
    };
  };

  config = mkIf cfg.enable (mkMerge [
    {
      assertions = [
        {
          assertion = cfg.environmentFile != null || cfg.secrets ? AUTHENTIK_SECRET_KEY;
          message = "services.firn.authentik needs AUTHENTIK_SECRET_KEY — set services.firn.authentik.secrets.AUTHENTIK_SECRET_KEY (a runtime file holding `openssl rand -base64 60` output) or services.firn.authentik.environmentFile.";
        }
        {
          assertion = !(cfg.bootstrap.passwordFile != null && cfg.bootstrap.passwordHashFile != null);
          message = "services.firn.authentik.bootstrap: set passwordFile OR passwordHashFile, not both (authentik errors if AUTHENTIK_BOOTSTRAP_PASSWORD and AUTHENTIK_BOOTSTRAP_PASSWORD_HASH are both set).";
        }
      ];
    }

    # ── Secrets: assemble env files ─────────────────────────────────────────
    # One convention everywhere: every secret file holds the RAW value. The oneshot
    # assembles `KEY=value` into a server env file (for `secrets` + bootstrap)
    # and a per-outpost env file (AUTHENTIK_TOKEN=<value>) for each outpost in
    # `outpostTokens`. systemd loads these as root before each service's
    # ExecStart; non-secret env rides on systemd Environment instead.
    (mkIf needsAssembly {
      systemd.services.authentik-secrets = {
        description = "Assemble authentik environment files from secret files";
        before = assemblyDependents;
        requiredBy = assemblyDependents;
        serviceConfig = {
          Type = "oneshot";
          RemainAfterExit = true;
          RuntimeDirectory = "authentik-secrets";
          RuntimeDirectoryMode = "0750";
        };
        script = ''
          umask 077
          ${optionalString hasServerSecrets ''
            {
              ${concatStringsSep "\n" (
                # The \" here is inside the inner double-quoted Nix string (the
                # mapAttrsToList lambda arg), where \" escapes to a literal " —
                # so the produced shell line is printf '%s=%s\n' 'KEY' "$(cat ...)".
                mapAttrsToList (k: path:
                  "printf '%s=%s\n' '${k}' \"$(cat ${path})\""
                ) effectiveSecrets
              )}
            } > ${secretsEnvFile}
          ''}
          ${concatStringsSep "\n" (
            mapAttrsToList (name: path:
              "printf 'AUTHENTIK_TOKEN=%s\n' \"$(cat ${path})\" > ${outpostEnvFile name}"
            ) outpostTokens
          )}
        '';
      };
    })
  ]);
}
