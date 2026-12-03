{
  description = "Self-hosted web gateway for NixOS: split-horizon DNS, an nginx vhost registry with ACME, a user directory and Authentik SSO, each usable on its own.";

  # Only for checks (NixOS VM tests); the modules use the host's nixpkgs.
  inputs.nixpkgs.url = "github:NixOS/nixpkgs/nixos-unstable";

  # Tunnel options come with the default module; point this input at your
  # own copy with inputs.nixos-firn.inputs.nixos-cloudflared.follows.
  inputs.nixos-cloudflared.url = "github:fortesoft-co/nixos-cloudflared";
  inputs.nixos-cloudflared.inputs.nixpkgs.follows = "nixpkgs";
  # Upstream Authentik module, brought in by nixosModules.authentik; follow it
  # from your own flake to pin a different revision.
  inputs.authentik-nix.url = "github:nix-community/authentik-nix";
  # Only for the upgrade check: the Authentik before the one above
  # (2026.5.6). Moved along to the replaced one on every Authentik update.
  inputs.authentik-nix-previous.url = "github:nix-community/authentik-nix/30c37930450d7a5fefa8ffec613f037fc75c3071";

  outputs =
    {
      self,
      nixpkgs,
      nixos-cloudflared,
      authentik-nix,
      authentik-nix-previous,
    }:
    {
      nixosModules = {
        dns = ./modules/dns;
        web = ./modules/web;
        directory = ./modules/directory;
        appAccess = ./modules/app-access;
        alerts = ./modules/alerts;
        authentik = {
          imports = [
            ./modules/authentik
            authentik-nix.nixosModules.default
          ];
        };
        default = {
          imports = [
            self.nixosModules.dns
            self.nixosModules.web
            self.nixosModules.directory
            self.nixosModules.authentik
            self.nixosModules.appAccess
            self.nixosModules.alerts
            nixos-cloudflared.nixosModules.default
          ];
        };
      };

      # The options reference in docs/reference, and the command that
      # writes it there: nix run .#update-reference
      packages.x86_64-linux.reference = import ./tools/reference {
        pkgs = nixpkgs.legacyPackages.x86_64-linux;
        inherit self;
      };
      apps.x86_64-linux.update-reference =
        let
          pkgs = nixpkgs.legacyPackages.x86_64-linux;
        in
        {
          type = "app";
          meta.description = "Write the options reference into docs/reference";
          program = toString (
            pkgs.writeShellScript "update-reference" ''
              set -eu
              [ -f flake.nix ] && [ -d docs ] || { echo "run this in the nixos-firn checkout" >&2; exit 1; }
              rm -rf docs/reference
              cp -r ${self.packages.x86_64-linux.reference} docs/reference
              chmod -R u+w docs/reference
              echo "docs/reference updated"
            ''
          );
        };

      checks.x86_64-linux =
        let
          pkgs = nixpkgs.legacyPackages.x86_64-linux;
        in
        {
          directory = import ./tests/directory.nix { inherit pkgs self; };
          app-access = import ./tests/app-access.nix { inherit pkgs self; };
          app-access-authentik = import ./tests/app-access-authentik.nix { inherit pkgs self; };
          state = import ./tests/state.nix { inherit pkgs self; };
          alerts = import ./tests/alerts.nix { inherit pkgs self; };
          dns = import ./tests/dns.nix { inherit pkgs self; };
          web = import ./tests/web.nix { inherit pkgs self; };
          docs = import ./tests/docs.nix { inherit pkgs self; };
          authentik-directory = import ./tests/authentik-directory.nix { inherit pkgs self; };
          authentik-oidc = import ./tests/authentik-oidc.nix { inherit pkgs self; };
          authentik-users = import ./tests/authentik-users.nix { inherit pkgs self; };
          authentik-joining = import ./tests/authentik-joining.nix { inherit pkgs self; };
          authentik-upgrade = import ./tests/authentik-upgrade.nix {
            inherit pkgs self;
            previous = authentik-nix-previous;
          };
          authentik-forward-auth = import ./tests/authentik-forward-auth.nix { inherit pkgs self; };
          authentik-public = import ./tests/authentik-public.nix { inherit pkgs self; };
          authentik-enrollment = import ./tests/authentik-enrollment.nix { inherit pkgs self; };
        };
    };
}
