# Refuses deleting what config owns, in the admin interface and the API.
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
  inherit (import ../lib.nix { inherit config lib options pkgs; })
    webDeclared
    hasLocalweb
    publicDomain
    effectiveDomain
    hasDeclared
    managePy
    akServiceProperties
    ;

  ds = cfg.directorySource;

  # The vhost with the interfaces: the public login, where there is one.
  loginDomain = if publicDomain != null then publicDomain else effectiveDomain;

  # Delete guard: a DELETE of a user or group config owns (with the directory
  # source on: of a user that came from the directory) is refused with a
  # message the admin UI shows. nginx asks firn-authentik-delete-check first;
  # other methods on the path pass at once. Not a security boundary: the API
  # port and `ak shell` on the host skip nginx. It catches the admin-UI click.
  deleteCheckSocket = "/run/firn-authentik/delete-check.sock";

  deleteGuardLocations = optionalAttrs (ds.enable || hasDeclared) {
    "~ ^/api/v3/core/(users/[0-9]+|groups/[0-9a-fA-F-]+)/$" = {
      proxyPass = "http://127.0.0.1:9000";
      recommendedProxySettings = true;
      extraConfig = ''
        auth_request /_firn/user-delete-check;
        error_page 403 = @firn_user_delete_refused;
      '';
    };
    "= /_firn/user-delete-check" = {
      extraConfig = ''
        internal;
        proxy_pass http://unix:${deleteCheckSocket}:/;
        proxy_pass_request_body off;
        proxy_set_header Content-Length "";
        proxy_set_header X-Original-Method $request_method;
        proxy_set_header X-Original-URI $request_uri;
        proxy_read_timeout 60s;
      '';
    };
    "@firn_user_delete_refused" = {
      extraConfig = ''
        default_type application/json;
        return 403 '{"detail": "${deleteRefusal}"}';
      '';
    };
  };

  deleteRefusal =
    if ds.enable then
      "This user comes from the directory. Remove them there (lldap) and they leave Authentik too; to lock them out, deactivate them here; to rebuild their Authentik side, run firn-authentik-reset-user on the host."
    else
      "Declared in the NixOS configuration, so it cannot be deleted here. Remove it there first; to lock a person out, deactivate them here.";
in
{
  config = mkIf cfg.enable (mkMerge [
    (optionalAttrs webDeclared (mkIf (hasLocalweb && loginDomain != null) {
      services.firn.web.vhosts.${loginDomain}.extraLocations = deleteGuardLocations;
    }))

    (mkIf ((ds.enable || hasDeclared) && hasLocalweb) {
      systemd.sockets.firn-authentik-delete-check = {
        description = "Authentik user-deletion check for nginx";
        wantedBy = [ "sockets.target" ];
        socketConfig = {
          ListenStream = deleteCheckSocket;
          SocketUser = "root";
          SocketGroup = config.services.nginx.group;
          SocketMode = "0660";
          Accept = true;
          MaxConnections = 8;
        };
      };
      systemd.services."firn-authentik-delete-check@" = {
        description = "Check an Authentik user deletion";
        after = [ "authentik.service" ];
        environment = optionalAttrs ds.enable { SOURCE_SLUG = ds.slug; };
        serviceConfig = akServiceProperties // {
          ExecStart = "${pkgs.python3}/bin/python3 -I ${./scripts/delete-check.py} ${managePy} ${
            if ds.enable then ./scripts/delete-check-query.py else ./scripts/delete-check-declared.py
          }";
          WorkingDirectory = "/var/lib/authentik";
          StandardInput = "socket";
          StandardOutput = "socket";
          StandardError = "journal";
          RuntimeMaxSec = "60s";
        };
      };
    })
  ]);
}
