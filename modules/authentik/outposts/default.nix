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
            enable = mkEnableOption "the authentik proxy outpost";
            # The proxy outpost serves nginx auth_request forward auth for apps
            # registered in services.firn.authentik.apps (the forward-auth wiring lands in
            # a follow-up; enabling the outpost now makes it available).
            listenHTTP = mkOption {
              type = types.str;
              default = "127.0.0.1:9005";
              description = ''
                Listen address for the proxy outpost HTTP server. nginx
                auth_request subrequests hit this. The default binds IPv4
                loopback — nginx (on the same host) reaches it; the browser
                reaches it via the /outpost.goauthentik.io/ location on the
                app vhost.
              '';
            };
            tokenKeyFile = mkOption {
              type = types.nullOr secretPath;
              default = null;
              description = ''
                Runtime path to a file containing the raw outpost token key. The
                module auto-provisions the outpost + token in authentik's
                database on every boot via an `ak shell` oneshot, setting the
                token key to this value — no admin UI step needed and
                reprovision-safe (the key comes from the file, not
                auto-generated). Generate with e.g. `openssl rand -hex 32`
                and keep it in your secrets tool. Required when
                outposts.proxy.enable is true.
              '';
            };
          };
          ldap = {
            enable = mkEnableOption "the authentik LDAP outpost";
            listen = mkOption {
              type = types.str;
              default = "0.0.0.0:3389";
              description = ''
                Listen address for the LDAP outpost. Apps that sign people
                in over LDAP bind here. The default 0.0.0.0:3389
                exposes it on the LAN — gate it via firewall or bind loopback +
                a tunnel for apps that don't run on this host. Port 3389 avoids
                the privileged 389.
              '';
            };
            tokenKeyFile = mkOption {
              type = types.nullOr secretPath;
              default = null;
              description = ''
                Runtime path to a file containing the raw outpost token key. Same
                convention as outposts.proxy.tokenKeyFile. Required when
                outposts.ldap.enable is true.
              '';
            };
          };
        };
      };
      default = { };
      description = ''
        Authentik outposts. The proxy outpost serves nginx forward auth
        (auth_request) for web apps; the LDAP outpost serves apps that
        authenticate via LDAP. Each enabled outpost needs a token key —
        declare it via outposts.<name>.tokenKeyFile (a runtime file holding
        the raw key). The module auto-provisions the outpost + token in
        authentik's database on every boot via an `ak shell` oneshot, so no
        admin UI step is needed and the setup is reprovision-safe.
      '';
    };

    openFirewall = mkOption {
      type = types.bool;
      default = true;
      description = ''
        Open the firewall for the LDAP outpost (3389) when it is enabled and
        LAN-bound. The authentik server (9000/9443) binds loopback and is
        fronted by firn web on port 80 (opened there), so no extra
        firewall hole is needed for the admin UI. Disable if you tunnel
        everything.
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
