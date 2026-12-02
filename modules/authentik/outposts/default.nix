# The proxy and LDAP outposts: registered with their token, then run.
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
    hasServerSecrets
    outpostTokens
    outpostEnvFile
    effectiveDomain
    akRun
    ;

  hasOutpostTokens = outpostTokens != { };

  outpostSetup =
    type: outpostName:
    akRun {
      script = ./scripts/outpost-setup.py;
      secretFile = outpostTokens.${type};
      environment = {
        OUTPOST_NAME = outpostName;
        OUTPOST_TYPE = type;
        OUTPOST_HOST = "http://localhost:9000";
        OUTPOST_HOST_BROWSER = optionalString (effectiveDomain != null) "http://${effectiveDomain}";
      };
    };
in
{
  options.services.firn.authentik = {
    outposts = mkOption {
      type = types.submodule {
        options = {
          proxy = {
            enable = mkEnableOption "the proxy outpost, which checks sign-ins for `apps`";
            listenHTTP = mkOption {
              type = types.str;
              default = "127.0.0.1:9005";
              description = ''
                Address and port the proxy outpost listens on, for nginx on this host.
                Browsers reach it through each app's own name.
              '';
            };
            tokenKeyFile = mkOption {
              type = types.nullOr secretPath;
              default = null;
              description = ''
                File with the proxy outpost's token, read at runtime (`openssl rand -hex
                32` makes one). Required when the outpost is on. It's set as the outpost's
                token in Authentik on every start, so it survives a rebuilt database.
              '';
            };
          };
          ldap = {
            enable = mkEnableOption "the LDAP outpost, for apps that sign people in over LDAP";
            listen = mkOption {
              type = types.str;
              default = "0.0.0.0:3389";
              description = ''
                Address and port the LDAP outpost listens on. The default reaches the
                LAN (see `openFirewall`); `127.0.0.1:3389` keeps it to apps on this
                host.
              '';
            };
            tokenKeyFile = mkOption {
              type = types.nullOr secretPath;
              default = null;
              description = ''
                File with the LDAP outpost's token, read at runtime (`openssl rand -hex
                32` makes one). Required when the outpost is on. It's set as the outpost's
                token in Authentik on every start, so it survives a rebuilt database.
              '';
            };
          };
        };
      };
      default = { };
      description = ''
        Authentik's outposts. The proxy outpost checks sign-ins for `apps`; the
        LDAP outpost serves apps that can only sign people in over LDAP. Each is
        registered in Authentik with its token on every start, so nothing needs
        setting up in the admin interface.
      '';
    };

    openFirewall = mkOption {
      type = types.bool;
      default = true;
      description = ''
        Open TCP port 3389 in the firewall when the LDAP outpost is on.
      '';
    };
  };

  config = mkIf cfg.enable (mkMerge [
    {
      assertions = [
        {
          assertion = !(cfg.outposts.proxy.enable) || cfg.outposts.proxy.tokenKeyFile != null;
          message = "services.firn.authentik.outposts.proxy.enable requires outposts.proxy.tokenKeyFile (a runtime file containing the raw token key).";
        }
        {
          assertion = !(cfg.outposts.ldap.enable) || cfg.outposts.ldap.tokenKeyFile != null;
          message = "services.firn.authentik.outposts.ldap.enable requires outposts.ldap.tokenKeyFile (a runtime file containing the raw token key).";
        }
      ];
    }

    # ── Outpost auto-provision: create/update outpost + token in the DB ──────
    # An `ak shell` oneshot (runs as root, spawns a transient unit as the
    # authentik user via systemd-run) that creates/updates each enabled
    # outpost and sets its token key to the pre-defined value from the token
    # file. Idempotent (get_or_create + token.key = ...). Runs after
    # authentik-migrate (needs the DB schema) and authentik-secrets (needs
    # the server env file), before the outpost services (they need the
    # outpost + token to exist in the DB to authenticate).
    (mkIf hasOutpostTokens {
      systemd.services.authentik-outpost-setup = {
        description = "Provision authentik outposts + tokens from Nix configuration";
        after = [ "authentik-migrate.service" ]
          ++ optional hasServerSecrets "authentik-secrets.service";
        before = optional (outpostTokens ? proxy) "authentik-proxy.service"
          ++ optional (outpostTokens ? ldap) "authentik-ldap.service";
        requiredBy = optional (outpostTokens ? proxy) "authentik-proxy.service"
          ++ optional (outpostTokens ? ldap) "authentik-ldap.service";
        serviceConfig = {
          Type = "oneshot";
          RemainAfterExit = true;
          TimeoutStartSec = 120;
        };
        path = [ pkgs.coreutils ];
        script =
          optionalString (outpostTokens ? proxy) (outpostSetup "proxy" "authentik Embedded Proxy")
          + optionalString (outpostTokens ? ldap) (outpostSetup "ldap" "authentik Embedded LDAP");
      };
    })

    # ── Outposts: proxy (forward auth) + ldap ──────────────────────────────
    # AUTHENTIK_HOST is the URL the outpost uses to reach the authentik server
    # (API calls). For an embedded outpost on the same host, the direct HTTP
    # listener (localhost:9000) is most efficient — no nginx hop. The
    # AUTHENTIK_HOST_BROWSER override (the URL browsers use for auth redirects)
    # is set to the localweb-fronted domain when available, so end-user auth
    # flows redirect to the nginx URL, not localhost.
    (mkIf cfg.outposts.proxy.enable {
      services.authentik-proxy = {
        enable = true;
        listenHTTP = cfg.outposts.proxy.listenHTTP;
        environmentFile = outpostEnvFile "proxy";
      };
      systemd.services.authentik-proxy.environment = {
        AUTHENTIK_HOST = mkDefault "http://localhost:9000";
      }
      // optionalAttrs (effectiveDomain != null) {
        AUTHENTIK_HOST_BROWSER = mkDefault "http://${effectiveDomain}";
      };
    })

    (mkIf cfg.outposts.ldap.enable {
      services.authentik-ldap = {
        enable = true;
        environmentFile = outpostEnvFile "ldap";
      };
      # The upstream authentik-ldap module only exposes listenMetrics; the LDAP
      # listen address is the AUTHENTIK_LISTEN__LDAP env var.
      systemd.services.authentik-ldap.environment = {
        AUTHENTIK_LISTEN__LDAP = cfg.outposts.ldap.listen;
        AUTHENTIK_HOST = mkDefault "http://localhost:9000";
      }
      // optionalAttrs (effectiveDomain != null) {
        AUTHENTIK_HOST_BROWSER = mkDefault "http://${effectiveDomain}";
      };
    })

    # ── Firewall: LDAP outpost (LAN-bound by default) ──────────────────────
    (mkIf (cfg.openFirewall && cfg.outposts.ldap.enable) {
      networking.firewall.allowedTCPPorts = [ 3389 ];
    })
  ]);
}
