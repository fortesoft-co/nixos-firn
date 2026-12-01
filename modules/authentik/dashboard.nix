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
  inherit (import ./common.nix { inherit config lib options pkgs; })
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
  adminVhost = {
    host = "127.0.0.1";
    port = 9000;
    scheme = "http";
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
              server_name for the authentik admin UI nginx vhost. When null
              and firn dns (services.firn.dns) is enabled, this defaults to
              "auth" under the internal zone (auth.<internalDomain>) — so a
              homelab running firn dns only needs services.firn.authentik.enable, no
              explicit domain. Set explicitly to override the auto-derived
              subdomain. Requires firn web on the host (the admin UI
              is fronted by nginx on the shared port 80, not by upstream's
              services.authentik.nginx, which this module leaves off). nginx
              proxies to authentik's HTTP listener (loopback:9000) so the
              external scheme is driven by X-Forwarded-Proto (http on port 80,
              https if the vhost is later TLS-fronted) — see the adminVhost
              comment in firn authentik.nix for why :9000 not :9443.
            '';
          };

          tls = mkOption {
            type = types.bool;
            default = false;
            description = ''
              Serve the local admin UI vhost (dashboard.domain) over TLS
              with an ACME certificate (services.firn.web.vhosts.<domain>.tls).
              Recommended: it carries logins and OIDC traffic. The derived
              services.firn.authentik.url follows the vhost's scheme.
            '';
          };

          publicDomain = mkOption {
            type = types.nullOr types.str;
            default = null;
            example = "auth.example.com";
            description = ''
              Public name for Authentik's login, the same inside and out
              (split horizon), e.g. auth.example.com:

              - a TLS vhost for it on firn web (ACME, DNS-01);
              - with firn dns on this host, a local record pointing it here,
                so LAN clients never leave the LAN;
              - a cloudflared ingress reaching that vhost over HTTPS;
              - the local dashboard.domain redirects to it, so passkeys,
                which are bound to one hostname, work everywhere;
              - services.firn.authentik.url defaults to https://<it>.

              Requests that arrive through the tunnel (they carry
              Cloudflare's CF-Connecting-IP header, which clients cannot
              set) can't load the admin interface (/if/admin/); login, user
              settings and app sign-ins work from anywhere. nginx takes the
              client address from that header for Authentik's logs and
              reputation checks. Pair it with services.firn.authentik.mfa.
            '';
          };
        };
      };
      default = { };
      description = ''
        Authentik's own admin web UI. Local access is automatic when
        firn web + firn dns are on the host (an "auth" subdomain is
        registered on port 80). nginx proxies to authentik's HTTP listener
        (loopback:9000); the external scheme follows X-Forwarded-Proto. Public
        access is via dashboard.publicDomain (cloudflared) — authentik's own
        login gates the admin UI.
      '';
    };

    url = mkOption {
      type = types.nullOr types.str;
      default = null;
      example = "https://auth.lan.example.com";
      description = ''
        Base URL browsers and OIDC clients reach Authentik at, without a
        trailing slash. Issuer and discovery URLs of oidcClients are built
        from it: <url>/application/o/<slug>/. Defaults to
        http(s)://<dashboard.domain> when the admin UI has a local domain,
        https when that vhost has TLS.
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
