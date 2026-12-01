# Options for declared people and groups.
{ lib, ... }:
with lib;
let
  inherit (import ../../../lib/types.nix { inherit lib; }) secretPath;
in
{
  options.services.firn.authentik = {
    users = mkOption {
      type = types.attrsOf (
        types.submodule {
          options = {
            id = mkOption {
              type = types.nullOr (
                types.strMatching "[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}"
              );
              default = null;
              example = "6f1c2b0a-4d1e-4c55-9a53-0b7c1f3f2d11";
              description = ''
                Permanent ID, a lowercase UUID; required (`uuidgen` makes
                one). Apps know the person by it, so it survives renames and
                a rebuilt database. Never change it: that would be a
                different person, and applying it fails.
              '';
            };
            email = mkOption {
              type = types.nullOr types.str;
              default = null;
              description = "Email address. null = not owned by config.";
            };
            displayName = mkOption {
              type = types.nullOr types.str;
              default = null;
              description = "Display name. null = not owned by config (the username at first).";
            };
            groups = mkOption {
              type = types.listOf types.str;
              default = [ ];
              description = ''
                Every group the person is in: names from
                services.firn.authentik.groups, or "authentik Admins".
                Memberships added elsewhere are removed.
              '';
            };
            initialPasswordFile = mkOption {
              type = types.nullOr secretPath;
              default = null;
              description = ''
                Runtime path to a file holding the first password, readable
                by root. Set only when the person is first created; after
                that it's theirs. It reaches the unit as a systemd
                credential. null = no password: an admin sends a reset link.
              '';
            };
          };
        }
      );
      default = { };
      description = ''
        People config owns, keyed by username. Everyone else is managed in
        Authentik and left alone. Someone removed from here is disabled, not
        deleted.
      '';
    };

    groups = mkOption {
      type = types.attrsOf (
        types.submodule {
          options.admin = mkOption {
            type = types.bool;
            default = false;
            description = "Whether members are Authentik admins.";
          };
        }
      );
      default = { };
      example = literalExpression "{ family = { }; operators.admin = true; }";
      description = ''
        Groups to create, keyed by name. Members who aren't declared people
        are managed in Authentik. A group removed from here is left as it
        is.
      '';
    };

    maxUserRemovals = mkOption {
      type = types.ints.unsigned;
      default = 5;
      description = ''
        Most people that removing them from users may disable at once. When
        more are gone none is disabled and firn-users.service fails, so a
        broken config can't lock everybody out.
      '';
    };
  };
}
