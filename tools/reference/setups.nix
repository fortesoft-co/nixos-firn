# Hosts that turn on everything firn has, for the reference's lists of units
# and commands. Evaluated only, never built. Two, because the directory and
# declared people don't go together.
{ self }:
let
  common = {
    boot.loader.grub.enable = false;
    fileSystems."/" = {
      device = "/dev/sda";
      fsType = "ext4";
    };
    system.stateVersion = "26.05";

    services.firn = {
      stateDir = "/srv/firn";
      dns = {
        enable = true;
        domain = "example.com";
        address = "192.168.1.10";
      };
      web.enable = true;
      tunnelConfig.cloudflare = {
        dnsTokenFile = "/run/secrets/cloudflare";
        tunnel = {
          accountIdFile = "/run/secrets/cloudflare-account";
          apiTokenFile = "/run/secrets/cloudflare";
        };
      };
      alerts = {
        enable = true;
        urlsFile = "/run/secrets/alert-urls";
      };
      authentik = {
        enable = true;
        secrets.AUTHENTIK_SECRET_KEY = "/run/secrets/authentik-key";
        bootstrap.passwordFile = "/run/secrets/authentik-admin";
        dashboard = {
          tls = true;
          publicDomain = "auth.example.com";
        };
        mfa.enforce = true;
        outposts.proxy = {
          enable = true;
          tokenKeyFile = "/run/secrets/proxy-token";
        };
        outposts.ldap = {
          enable = true;
          tokenKeyFile = "/run/secrets/ldap-token";
        };
        apps.dashboard = {
          host = "https://dashboard.lan.example.com";
          groups = [ "family" ];
        };
        oidcClients.wiki = {
          clientSecretFile = "/run/secrets/wiki-oidc";
          redirectUris = [ "https://wiki.lan.example.com/callback" ];
          groups = [ "family" ];
        };
      };
    };
    services.firn.web.vhosts."dashboard.lan.example.com" = {
      host = "127.0.0.1";
      port = 8080;
    };
  };
in
{
  declared = {
    imports = [
      self.nixosModules.default
      common
    ];
    services.firn.appAccess.wiki = {
      groups = [ "family" ];
      adapter.command = [ "/run/current-system/sw/bin/true" ];
    };
    services.firn.authentik = {
      groups.family = { };
      users.alice = {
        id = "6f1c2b0a-4d1e-4c55-9a53-0b7c1f3f2d11";
        groups = [
          "members"
          "family"
        ];
      };
    };
  };

  directory = {
    imports = [
      self.nixosModules.default
      common
    ];
    services.firn.directory = {
      enable = true;
      baseDn = "dc=example,dc=com";
      adminPasswordFile = "/run/secrets/lldap-admin";
      groups.family = { };
    };
    services.firn.authentik = {
      directorySource = {
        enable = true;
        bindPasswordFile = "/run/secrets/authentik-bind";
      };
      enrollment.enable = true;
    };

  };
}
