# Apps without their own login, behind the proxy outpost: their blueprint,
# and the check nginx makes on their vhosts.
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
    mkBlueprint
    ;

  # nginx forward auth against the proxy outpost, expressed through firn
  # web's generic vhost hooks (see the Forward-auth block below).
  outpostUrl = "http://${cfg.outposts.proxy.listenHTTP}";

  forwardAuthVhost = {
    rootExtraConfig = "auth_request /outpost.goauthentik.io/auth;";
    extraConfig = "error_page 401 = @authentik_login;";
    extraLocations = {
      "= /outpost.goauthentik.io/auth" = {
        recommendedProxySettings = false;
        extraConfig = ''
          internal;
          proxy_pass ${outpostUrl}/outpost.goauthentik.io/auth/nginx;
          proxy_set_header Host $host;
          # The host only, never the path: the outpost lets paths it takes for
          # its own through, and resolves them differently from nginx, so a
          # crafted one would pass for anybody (GHSA-55mc-jpww-xm3p). Its own
          # paths have their own location and never ask here. $host, the name
          # nginx chose the vhost by, so a different Host header can't have
          # another app's rules applied.
          proxy_set_header X-Original-URL $scheme://$host/;
          proxy_set_header X-Original-URI "";
          proxy_set_header X-Forwarded-Uri "";
          proxy_set_header X-Forwarded-Host $host;
          proxy_set_header X-Forwarded-Proto $scheme;
          proxy_set_header Cookie $http_cookie;
        '';
      };
      "/outpost.goauthentik.io/" = {
        recommendedProxySettings = false;
        extraConfig = ''
          proxy_pass ${outpostUrl};
          proxy_set_header Host $host;
          proxy_set_header X-Forwarded-Host $http_host;
          proxy_set_header X-Forwarded-Proto $scheme;
        '';
      };
      "@authentik_login" = {
        extraConfig = ''
          return 302 $scheme://$http_host/outpost.goauthentik.io/start?rd=$request_uri;
        '';
      };
    };
  };

  # Auto-generated blueprint for proxy forward-auth apps. Creates a
  # ProxyProvider + Application per app and assigns all to the proxy outpost.
  # Uses raw YAML (pkgs.writeText) instead of settingsFormat because !KeyOf
  # tags (cross-entry PK references) can't be produced by the Nix→YAML generator.
  hasProxyApps = cfg.apps != { } && cfg.outposts.proxy.enable;

  proxyAppsBlueprint = mkBlueprint "firn-proxy-apps" (
    [
      # Reference existing system flows (find by slug, don't change)
      "  - model: authentik_flows.flow"
      "    id: auth-flow"
      "    identifiers:"
      "      slug: default-provider-authorization-implicit-consent"
      "    state: present"
      "    attrs: {}"
      "  - model: authentik_flows.flow"
      "    id: inv-flow"
      "    identifiers:"
      "      slug: default-provider-invalidation-flow"
      "    state: present"
      "    attrs: {}"
    ]
    ++ flatten (mapAttrsToList (name: app: [
      "  - model: authentik_providers_proxy.proxyprovider"
      "    id: provider-${name}"
      "    identifiers:"
      "      name: \"${name}\""
      "    state: present"
      "    attrs:"
      "      name: \"${name}\""
      "      authorization_flow: !KeyOf auth-flow"
      "      invalidation_flow: !KeyOf inv-flow"
      "      external_host: \"${app.host}\""
      "      internal_host: \"${if app.internalHost != null then app.internalHost else ""}\""
      "      mode: ${app.mode}"
      "  - model: authentik_core.application"
      "    id: app-${name}"
      "    identifiers:"
      "      slug: \"${name}\""
      "    state: present"
      "    attrs:"
      "      name: \"${name}\""
      "      provider: !KeyOf provider-${name}"
      "      meta_launch_url: \"${if app.metaLaunchUrl != null then app.metaLaunchUrl else app.host}\""
      "      policy_engine_mode: any"
    ]
    # One binding per allowed group: members of any of them pass.
    ++ concatLists (imap0 (i: g: [
      "  - model: authentik_policies.policybinding"
      "    identifiers:"
      "      target: !KeyOf app-${name}"
      "      group: !Find [authentik_core.group, [name, ${builtins.toJSON g}]]"
      "    state: present"
      "    attrs:"
      "      order: ${toString i}"
    ]) app.groups)
    ) cfg.apps)
    ++ [
      "  - model: authentik_outposts.outpost"
      "    identifiers:"
      "      name: \"authentik Embedded Proxy\""
      "    state: present"
      "    attrs:"
      "      providers:"
    ]
    ++ map (name: "        - !KeyOf provider-${name}") (attrNames cfg.apps)
  );
in
{
  options.services.firn.authentik = {
    apps = mkOption {
      type = types.attrsOf (types.submodule {
        options = {
          host = mkOption {
            type = types.str;
            description = ''
              The address people open, for example `https://dashboard.lan.example.com`.
              The firn web vhost with that name gets the sign-in check.
            '';
          };
          internalHost = mkOption {
            type = types.nullOr types.str;
            default = null;
            description = ''
              Where the app listens, for `mode = "proxy"` only: for example
              `http://127.0.0.1:8080`.
            '';
          };
          mode = mkOption {
            type = types.enum [ "forward_single" "forward_domain" "proxy" ];
            default = "forward_single";
            description = ''
              `forward_single`: nginx serves the app and asks the outpost about each
              request, one name per app. `forward_domain`: the same, for every name
              under a domain. `proxy`: the outpost serves the app itself, from
              `internalHost`.
            '';
          };
          metaLaunchUrl = mkOption {
            type = types.nullOr types.str;
            default = null;
            description = ''
              What the app launcher opens. `null` = `host`.
            '';
          };
          groups = mkOption {
            type = types.listOf types.str;
            default = [ ];
            example = [ "admins" ];
            description = ''
              Groups allowed in: a member of any of them passes, anyone else gets
              Authentik's access-denied page. Empty = everyone who can sign in. Groups
              firn declares are waited for until they exist; any other must already
              exist in Authentik.
            '';
          };
        };
      });
      default = { };
      description = ''
        Apps without a login of their own, keyed by name: Authentik signs people in
        before nginx lets them through. Each gets a proxy provider and an
        application in Authentik, kept as declared here. Needs `outposts.proxy`.
      '';
    };
  };

  config = mkIf cfg.enable (mkMerge [
    {
      assertions = [
        {
          assertion = cfg.apps == { } || cfg.outposts.proxy.enable;
          message = "services.firn.authentik.apps requires outposts.proxy.enable + outposts.proxy.tokenKeyFile — apps are auto-assigned to the proxy outpost via blueprint.";
        }
      ];
    }

    (mkIf hasProxyApps {
      services.firn.authentik.generatedBlueprints."firn-proxy-apps.yaml" = proxyAppsBlueprint;
    })

    # ── Forward-auth: gate app vhosts with the proxy outpost ────────────────
    # For each app in cfg.apps, the vhost matching app.host's hostname gets
    # nginx auth_request wiring through firn web's generic hooks: the
    # subrequest on the root location (rootExtraConfig), the outpost
    # locations (extraLocations) and the login redirect on 401
    # (extraConfig). Several modules can contribute to the same vhost — the
    # app's own module sets host+port, this one adds the gate.
    (optionalAttrs webDeclared (mkIf (cfg.apps != { } && cfg.outposts.proxy.enable && hasLocalweb) {
      services.firn.web.vhosts = genAttrs (mapAttrsToList (_: app:
        # Extract hostname from app.host URL (e.g. "http://hermes.lan.io" → "hermes.lan.io")
        builtins.head (builtins.match "https?://([^:/]+).*" app.host)
      ) cfg.apps) (_: forwardAuthVhost);
    }))
  ]);
}
