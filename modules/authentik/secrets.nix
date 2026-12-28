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
  inherit (import ./lib.nix { inherit config lib options pkgs; })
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
        Secret environment variables for Authentik, keyed by variable name: a file
        each, holding the bare value, read at runtime. They're put together in a
        file only root can read, never in the Nix store. `AUTHENTIK_SECRET_KEY` is
        required (`openssl rand -base64 60` makes one).
      '';
    };

    environmentFile = mkOption {
      type = types.nullOr secretPath;
      default = null;
      description = ''
        Your own environment file instead, for example from another secrets
        tool. Used only when `secrets` is empty; it needs `AUTHENTIK_SECRET_KEY`.
      '';
    };

    bootstrap = mkOption {
      type = types.submodule {
        options = {
          email = mkOption {
            type = types.nullOr types.str;
            default = null;
            description = ''
              akadmin's email address. Not secret: it's in the Nix store.
            '';
          };
          passwordFile = mkOption {
            type = types.nullOr secretPath;
            default = null;
            description = ''
              File with akadmin's password, read at the first start. Not together with
              `passwordHashFile`.
            '';
          };
          passwordHashFile = mkOption {
            type = types.nullOr secretPath;
            default = null;
            description = ''
              File with a hash of akadmin's password, instead of the password
              (`ak hash_password` makes one). Not together with `passwordFile`.
            '';
          };
          tokenFile = mkOption {
            type = types.nullOr secretPath;
            default = null;
            description = ''
              File with an API token for akadmin, created at the first start, so
              scripts can use the API without signing in first.
            '';
          };
        };
      };
      default = { };
      description = ''
        The first admin, `akadmin`, created at the first start while there's no
        admin. Ignored after that: change the admin in Authentik.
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
      systemd.services.firn-authentik-secrets = {
        description = "Assemble authentik environment files from secret files";
        before = assemblyDependents;
        requiredBy = assemblyDependents;
        serviceConfig = {
          Type = "oneshot";
          RemainAfterExit = true;
          RuntimeDirectory = "firn-authentik-secrets";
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
