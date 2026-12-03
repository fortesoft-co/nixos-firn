# Authentik identity provider — preset over nix-community/authentik-nix.
#
# Applies `mkDefault`-style values to the upstream `services.authentik.*` (and
# `services.authentik-{proxy,ldap}.*`) option set for an opinionated homelab IdP:
# native authentik server + worker + migrate (DynamicUser, StateDirectory), an
# optional local postgres, the proxy outpost (nginx forward auth) and LDAP
# outpost (for apps that bind LDAP), secrets assembled from runtime files, and an admin web
# UI fronted by firn web (NOT upstream's services.authentik.nginx, which
# this module leaves off). State is relocatable to an external drive via a bind
# mount.
#
# nixos-firn's flake imports the upstream module together with this one
# (nixosModules.authentik), so services.authentik.* is always defined. To pin
# upstream yourself, override the input:
#
#   inputs.nixos-firn.inputs.authentik-nix.follows = "authentik-nix";
#
#   { nixos-firn, ... }: {
#     imports = [ nixos-firn.nixosModules.authentik ];
#     services.firn.authentik.enable = true;
#     services.firn.authentik.secrets.AUTHENTIK_SECRET_KEY = config.age.secrets.authentik-secret-key.path;
#   }
{
  imports = [
    ./server.nix
    ./secrets.nix
    ./dashboard.nix
    ./delete-guard
    ./blueprints.nix
    ./mfa.nix
    ./users
    ./outposts
    ./forward-auth.nix
    ./oidc
    ./gate-groups
    ./directory-source
    ./enrollment.nix
    ./joining
    ./recovery.nix
    ./member-lists
    ../../lib/state-option.nix
    ../tunnel
  ];
}
