# Where Authentik is reached: the admin interface on the local domain, the
# public login, and the base URL apps use.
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
    webDeclared
    hasLocalweb
    hasCloudflared
    publicDomain
    effectiveDomain
    localTls
    ;

  # The admin UI vhost: nginx fronts authentik's HTTP listener (:9000), NOT the
  # HTTPS one (:9443). This is the standard authentik reverse-proxy pattern: the
  # connection to authentik is HTTP so Django's is_secure() is false, and the
  # external scheme is driven by X-Forwarded-Proto (set by localweb's
  # recommendedProxySettings = $scheme). With an http:80 front, X-Forwarded-Proto
  # is http → authentik generates http URLs + non-Secure cookies → works. With a
  # future TLS front, X-Forwarded-Proto is https → authentik uses https. Proxying
  # to :9443 instead would force scheme=https always (SECURE_PROXY_SSL_HEADER
  # only upgrades, never downgrades) and break the http front with Secure cookies
  # + https URLs that have no listener. /static/ is served by nginx from the
  # upstream frontend package (no proxy); /ws/ is a websocket proxy to :9000.
  #
  # Every sign-in step (password, MFA, recovery, joining, consent) goes
  # through the flow executor, and apps trade codes and secrets at the
  # token endpoint: both get firn web's strict rate limit, on top of
  # Authentik's own reputation checks. A sign-in is a handful of requests,
  # well inside the burst.
  adminVhost = {
    host = "127.0.0.1";
    port = 9000;
    scheme = "http";
    rateLimit.paths = {
      "/api/v3/flows/executor/" = mkDefault "strict";
      "/application/o/token/" = mkDefault "strict";
    };
    extraLocations = {
      "/ws/" = {
        proxyPass = "http://127.0.0.1:9000";
        proxyWebsockets = true;
        recommendedProxySettings = true;
      };
      "/static/" = {
        alias = "${config.services.authentik.authentikComponents.frontend}/";
        extraConfig = "expires max; access_log off;";
      };
    };
  };

  # The public login vhost: the admin vhost made public on firn web (TLS,
  # local record, tunnel ingress, client address from the tunnel's header),
  # with the admin interface refused to tunnel requests (the tunnel's
  # provider sets its client address header and overwrites any
  # client-supplied one; LAN requests never carry it).
  tunnelHeader = toLower (
    replaceStrings [ "-" ] [ "_" ] config.services.firn.tunnelConfig.clientAddressHeader
  );
  publicVhost = adminVhost // {
    public = true;
    extraLocations = adminVhost.extraLocations // {
      "/if/admin/" = {
        proxyPass = "http://127.0.0.1:9000";
        recommendedProxySettings = true;
        extraConfig = ''
          if ($http_${tunnelHeader}) {
            return 403;
          }
        '';
      };
    };
  };
in
{
  options.services.firn.authentik = {
    dashboard = mkOption {
      type = types.submodule {
        options = {
          domain = mkOption {
            type = types.nullOr types.str;
            default = null;
            description = ''
              Local name for Authentik. `null` = `auth.<internalDomain>` when firn dns
              runs on this host; otherwise there's no local name. With `publicDomain`
              set to a different name, this one redirects there.
            '';
          };

          tls = mkOption {
            type = types.bool;
            default = false;
            description = ''
              Serve the local name (`domain`) over HTTPS, with a certificate from ACME.
              Recommended: passwords and sign-ins to apps pass through it. `url` follows.
            '';
          };

          publicDomain = mkOption {
            type = types.nullOr types.str;
            default = null;
            example = "auth.example.com";
            description = ''
              Public name for Authentik, for example `auth.example.com`: reachable from
              the internet through the tunnel, and directly from the LAN. Setting it:

              - serves it with a certificate, and answers it locally when firn dns runs
                on this host;
              - adds the tunnel's route and its public DNS record;
              - redirects `domain` to it, because passkeys only work on the name they
                were made on;
              - makes it the default `url`.

              The admin interface is refused to anyone coming through the tunnel. Signing
              in, people's own settings and signing in to apps work from anywhere. Pair it
              with `mfa.enforce`.
            '';
          };
        };
      };
      default = { };
      description = ''
        Where Authentik is reached: the login, people's own settings and the admin
        interface, all on one name, served by firn web.
      '';
    };

    url = mkOption {
      type = types.nullOr types.str;
      default = null;
      example = "https://auth.lan.example.com";
      description = ''
        The address browsers and apps reach Authentik at, without a trailing
        slash. Apps' OIDC addresses are built from it:
        `<url>/application/o/<slug>/`. Defaults to `https://<publicDomain>` when
        that's set, otherwise to the local `domain` (`https` with `tls`). Needed
        for `oidcClients` when neither is set.
      '';
    };
  };

  config = mkIf cfg.enable (mkMerge [
    {
      warnings = optional (publicDomain != null && !hasCloudflared)
        "services.firn.authentik.dashboard.publicDomain is set without cloudflared on this host: no tunnel ingress is created, so expose ${publicDomain} yourself (and requests can't be told apart from LAN ones, so the admin interface stays reachable).";

      assertions = [
        {
          assertion = cfg.dashboard.publicDomain == null || hasLocalweb;
          message = "services.firn.authentik.dashboard.publicDomain requires firn web (services.firn.web) on the host — the admin UI is fronted by nginx, not exposed directly.";
        }
      ];
    }

    # ── Base URL for OIDC clients ───────────────────────────────────────────
    (mkIf (publicDomain != null || effectiveDomain != null) {
      services.firn.authentik.url = mkDefault (
        if publicDomain != null then
          "https://${publicDomain}"
        else
          "${if localTls then "https" else "http"}://${effectiveDomain}"
      );
    })

    # ── Admin UI: local subdomain vhost via firn web ───────────────
    (optionalAttrs webDeclared (mkIf (hasLocalweb && effectiveDomain != null) {
      services.firn.web.vhosts.${effectiveDomain} =
        if publicDomain != null && publicDomain != effectiveDomain then
          {
            # One login hostname: passkeys are bound to the name they were
            # registered on.
            host = "127.0.0.1";
            port = 9000;
            tls = mkDefault cfg.dashboard.tls;
            rootExtraConfig = "return 301 https://${publicDomain}$request_uri;";
          }
        else
          adminVhost // { tls = mkDefault cfg.dashboard.tls; };
    }))

    # ── Public login: a public vhost (firn web adds the record and ingress) ─
    (optionalAttrs webDeclared (mkIf (hasLocalweb && publicDomain != null) {
      services.firn.web.vhosts.${publicDomain} = publicVhost;
    }))
  ]);
}
