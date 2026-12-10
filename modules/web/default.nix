# Local web — shared nginx backbone + the subdomain port + vhost registry.
#
# Every vhost's name gets a local record from firn dns. Public vhosts
# (public = true) also get an ingress entry on the host's Cloudflare tunnel,
# into nginx over HTTPS;
# realIp takes the client address from the tunnel's header, believed from
# loopback only. rateLimit slows each client address down (limit_req) at a
# named level per vhost or path; the LAN and loopback aren't counted.
#
# Centralizes nginx enable + recommended settings + ACME, and provides
# services.firn.web.vhosts — a server_name → { host, port, scheme?, extraLocations?,
# extraConfig?, basicAuthFile? } map (the nginx analog of cloudflared's ingress)
# so service modules register a subdomain + backend in one entry and this module
# emits the listen/proxyPass/auth/firewall plumbing. Opens port 80 so vhosts are
# reachable on the LAN by name.
#
# The escape hatches (scheme, extraLocations, extraConfig) keep this module
# context-generic: an app that needs an HTTPS upstream (authentik on :9443),
# static assets (/static/), or websockets (/ws/) supplies those via the registry
# entry — web doesn't need to know about authentik. Composes with
# firn dns (dnsmasq resolves *.<internalDomain> → this host) and cloudflared
# (public domain ingress). A vhost with a basicAuthFile is password-gated by an
# htpasswd file the host provides at runtime.
{
  config,
  options,
  lib,
  pkgs,
  ...
}:
with lib;
let
  cfg = config.services.firn.web;

  # Vhosts terminating TLS (server_name → tls bool true), and the ACME cert
  # attrkey for a vhost (dots → dashes, so cert names stay valid unit-name
  # components).
  tlsVhosts = filterAttrs (_: v: v.tls) cfg.vhosts;
  haveTlsVhosts = tlsVhosts != { };
  certName = name: builtins.replaceStrings [ "." ] [ "-" ] name;

  # Public vhosts: added to the Cloudflare tunnel's ingress when this host
  # runs one. The other
  # modules are optional: their options are only defined when they're
  # imported, hence the guards (on options, never config, so no recursion).
  publicVhosts = filterAttrs (_: v: v.public) cfg.vhosts;
  dnsDeclared = options.services ? firn.dns;
  # Vhosts whose name can be a DNS record: not "_", a wildcard, an address.
  namedVhosts = filterAttrs (
    name: _: builtins.match "([A-Za-z0-9_-]+\\.)+[A-Za-z][A-Za-z0-9-]*" name != null
  ) cfg.vhosts;
  hasTunnel = options.services ? cloudflared && config.services.cloudflared.enable;
  # nixos-cloudflared names the tunnel; without it, the host's name.
  tunnelName =
    if options.services ? cloudflared-tunnel && config.services.cloudflared-tunnel.enable then
      config.services.cloudflared-tunnel.name
    else
      config.networking.hostName;

  # Root "/" location for a vhost: proxyPass to the backend, recommended proxy
  # headers, and proxy_ssl_verify off when the upstream speaks HTTPS (self-signed
  # / internal certs — e.g. authentik on :9443). The root location is owned by
  # this module; app-specific extra locations go in `extraLocations`, and
  # directives for the root location itself in `rootExtraConfig`.
  rootLocation = v:
    let
      parts =
        (optional (v.scheme == "https") "proxy_ssl_verify off;")
        ++ (optional (v.rootExtraConfig != "") v.rootExtraConfig)
        ++ (optional (v.proxyHostHeader != null) ''
          proxy_set_header Host ${v.proxyHostHeader};
          proxy_set_header Origin http://${v.proxyHostHeader};
        '');
    in
    {
      proxyPass = "${v.scheme}://${v.host}:${toString v.port}";
      recommendedProxySettings = true;
    }
    // optionalAttrs (v.proxyWebsockets) {
      proxyWebsockets = true;
    }
    // optionalAttrs (parts != [ ]) {
      extraConfig = concatStringsSep "\n" parts;
    };

  # Rate limits: one limit_req zone per level, keyed on the client's
  # address (after realIp), or on nothing for exempt addresses, which nginx
  # then doesn't count. Over a limit is 429; a burst is served at once.
  rl = cfg.rateLimit;
  limitReq =
    level:
    "limit_req zone=firn_${level} burst=${toString rl.levels.${level}.burst} nodelay;";
  withLimit =
    level: loc:
    loc
    // {
      extraConfig = concatStringsSep "\n" (
        filter (x: x != "") [
          (loc.extraConfig or "")
          (limitReq level)
        ]
      );
    };
  rateLimitHttpConfig = ''
    geo $firn_rate_limit_exempt {
      default 0;
    ${concatMapStrings (a: "  ${a} 1;\n") rl.exempt}}
    map $firn_rate_limit_exempt $firn_rate_limit_key {
      1 "";
      default $binary_remote_addr;
    }
    ${concatStrings (
      mapAttrsToList (
        name: l: "limit_req_zone $firn_rate_limit_key zone=firn_${name}:10m rate=${l.rate};\n"
      ) rl.levels
    )}limit_conn_zone $firn_rate_limit_key zone=firn_connections:10m;
  '';
  # In the server block: what its locations inherit unless they set their
  # own limit_req (a path's level).
  rateLimitServerConfig =
    v:
    optionalString rl.enable (
      "limit_req_status 429;\nlimit_conn_status 429;\n"
      + optionalString (v.rateLimit.level != null) "${limitReq v.rateLimit.level}\n"
      + optionalString (rl.connections != null) "limit_conn firn_connections ${toString rl.connections};\n"
    );
  # Every level a vhost or path names, for the assertion.
  usedLevels = concatMap (
    v: optional (v.rateLimit.level != null) v.rateLimit.level ++ attrValues v.rateLimit.paths
  ) (attrValues cfg.vhosts);

in
{
  imports = [
    ./options.nix
    ../tunnel
  ];

  config = mkIf cfg.enable (mkMerge [
    {
      services.nginx = {
        enable = true;
        recommendedGzipSettings = true;
        recommendedOptimisation = true;
        recommendedProxySettings = true;
        recommendedTlsSettings = true;
        # The client's address from the tunnel's header, believed only from
        # the tunnel's side (loopback by default): a LAN client sending the
        # header keeps its own address. $remote_addr then carries it, so
        # logs and the X-Real-IP / X-Forwarded-For sent to backends do too,
        # and the rate limits count it.
        appendHttpConfig =
          optionalString (cfg.realIp.header != null) (
            concatMapStrings (p: "set_real_ip_from ${p};\n") cfg.realIp.trustedProxies
            + "real_ip_header ${cfg.realIp.header};\n"
          )
          + optionalString rl.enable rateLimitHttpConfig;
      };

      # Added to whatever the host lists.
      services.firn.web.rateLimit.exempt = [
        "127.0.0.0/8"
        "::1"
        "10.0.0.0/8"
        "172.16.0.0/12"
        "192.168.0.0/16"
        "fc00::/7"
        "169.254.0.0/16"
        "fe80::/10"
      ];
      services.firn.web.rateLimit.levels = {
        default = {
          rate = mkDefault "20r/s";
          burst = mkDefault 200;
        };
        strict = {
          rate = mkDefault "30r/m";
          burst = mkDefault 20;
        };
      };

            # One virtualHost per registered vhost on the shared subdomain port 80
      # (server_name routing). basicAuthFile, when set, is the host's runtime
      # htpasswd file, read by the nginx worker.
      # scheme/extraLocations/extraConfig are passed through verbatim — this
      # module stays generic, app-specific nginx lives in the registering module.
      services.nginx.virtualHosts = mapAttrs (name: v:
        let
          # TLS vhosts: nginx terminates :443 with the ACME cert while the
          # backend keeps receiving plain http — X-Forwarded-Proto
          # (recommendedProxySettings emits $scheme) then reads https
          # downstream, which app's with prod-mode forced-Secure cookies
          # (outline) require. :80 forceSSLs so plain-http navigations land
          # on TLS; DNS-01 renewal never needs :80, so the redirect can't
          # break ACME either.
          listen = if v.tls then [
            { addr = "0.0.0.0"; port = 80; }
            { addr = "0.0.0.0"; port = 443; ssl = true; }
          ] else [ { addr = "0.0.0.0"; port = 80; } ];
          locations = { "/" = rootLocation v; } // v.extraLocations;
          # A path's own level: its own location, or the limit added to
          # the extraLocations entry of the same key.
          limitedPaths = optionalAttrs rl.enable (
            mapAttrs (path: level: withLimit level (locations.${path} or (rootLocation v))) v.rateLimit.paths
          );
          extraConfig = rateLimitServerConfig v + v.extraConfig;
        in
        ({
          inherit listen;
          locations = locations // limitedPaths;
        }
        // optionalAttrs v.tls {
          useACMEHost = certName name;
          forceSSL = true;
        }
        // optionalAttrs (extraConfig != "") { inherit extraConfig; }
        // optionalAttrs (v.basicAuthFile != null) {
          inherit (v) basicAuthFile;
        })
      ) cfg.vhosts;

      # Shared subdomain port — every vhost is reachable by name once open.
      networking.firewall.allowedTCPPorts = optionals cfg.openFirewall (
        [ 80 ] ++ optional (any (v: v.tls) (attrValues cfg.vhosts)) 443
      );
    }

    # ACME DNS-01 certificates for TLS vhosts. DNS-01 only writes TXT records
    # in the DNS zone — the origin keeps plain http, so these certs never
    # interact with Cloudflare-tunnelled public origins (no double-TLS, no
    # origin-vs-edge mismatch). Credential wiring goes through systemd's
    # credential indirection (this channel's security.acme renamed
    # credentialsFile → credentialFiles, whose keys must be <VAR>_FILE/
    # <VAR>_PATH): each dnsCredentials entry maps the env var name lego's DNS
    # provider expects (e.g. CLOUDFLARE_API_KEY) to a runtime file, bound as
    # <VAR>_FILE for the acme units — the acme service resolves the file
    # content into <VAR> itself.
    (mkIf haveTlsVhosts {
      security.acme.certs = mapAttrs' (name: v:
        nameValuePair (certName name) {
          domain = name;
          dnsProvider = cfg.acme.dnsProvider;
          credentialFiles = mapAttrs' (envVar: path:
            nameValuePair "${envVar}_FILE" path
          ) cfg.acme.dnsCredentials;
          group = "nginx";
          reloadServices = [ "nginx" ];
        }) tlsVhosts;

      networking.firewall.allowedTCPPorts = [ 443 ];
    })

    # Every vhost: the local answer, so a name is the same on the LAN
    # whether it's public or not. Set with dns off too: the list to give
    # another DNS server.
    (optionalAttrs dnsDeclared {
      services.firn.dns.extraRecords = mapAttrs (
        _: _: mkDefault config.services.firn.dns.address
      ) namedVhosts;
    })
    # Public vhosts: the tunnel's way in.
    (mkIf (hasTunnel && publicVhosts != { }) {
      # Into nginx over HTTPS, with the vhost's name for SNI and the
      # certificate check, so the tunnel takes the same path as the LAN.
      services.cloudflared.tunnels.${tunnelName}.ingress = mapAttrs (name: _: {
        service = "https://127.0.0.1:443";
        originRequest.originServerName = name;
      }) publicVhosts;
    })

    {
      warnings = optional (publicVhosts != { } && !hasTunnel)
        "services.firn.web: ${concatStringsSep ", " (attrNames publicVhosts)} ${
          if length (attrNames publicVhosts) == 1 then "is" else "are"
        } public, but this host runs no Cloudflare tunnel (services.cloudflared), so no ingress is created: expose ${
          if length (attrNames publicVhosts) == 1 then "it" else "them"
        } yourself.";

      assertions = [
        {
          assertion = all (v: v.tls) (attrValues publicVhosts);
          message = "services.firn.web: public vhosts need tls (the tunnel reaches them over HTTPS): ${
            concatStringsSep ", " (attrNames (filterAttrs (_: v: !v.tls) publicVhosts))
          }.";
        }
        {
          assertion = all (l: rl.levels ? ${l}) usedLevels;
          message = "services.firn.web: vhosts name rate limit levels that services.firn.web.rateLimit.levels doesn't have: ${
            concatStringsSep ", " (unique (filter (l: !(rl.levels ? ${l})) usedLevels))
          }.";
        }
        {
          assertion = all (n: builtins.match "[A-Za-z0-9_]+" n != null) (attrNames rl.levels);
          message = "services.firn.web.rateLimit.levels: names take letters, digits and _ (they name nginx zones).";
        }
        {
          assertion = !haveTlsVhosts || cfg.acme.dnsCredentials != { };
          message = "services.firn.web.vhosts.*.tls requires DNS credentials for the certificates: services.firn.tunnelConfig.cloudflare.dnsTokenFile, or services.firn.web.acme for another DNS provider.";
        }
      ];
    }
  ]);
}