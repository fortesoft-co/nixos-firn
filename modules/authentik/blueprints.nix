# Blueprints: your own, and the ones made from other options, next to the
# ones Authentik ships.
{
  config,
  lib,
  pkgs,
  ...
}:
with lib;
let
  cfg = config.services.firn.authentik;

  settingsFormat = pkgs.formats.yaml { };

  # Custom blueprints + the system blueprints assembled into one blueprints_dir.
  # Uses cp (not symlinkJoin) because authentik's retrieve_file resolves symlinks
  # and checks the resolved path is inside blueprints_dir — symlinks to other
  # nix store paths fail that check ("Invalid blueprint path").
  blueprintsDir = pkgs.runCommand "authentik-blueprints" { }
    ''
      mkdir -p $out
      # System + default blueprints (real copies, not symlinks)
      cp -r ${config.services.authentik.authentikComponents.staticWorkdirDeps}/blueprints/. $out/
      # Custom blueprints from cfg.blueprints (attrsets → settingsFormat, or paths)
      ${concatStringsSep "\n" (mapAttrsToList (name: v:
        if isAttrs v
        then "cp ${settingsFormat.generate "blueprint-${name}.yaml" v} $out/blueprint-${name}.yaml"
        else "cp ${v} $out/$(basename ${v})"
      ) cfg.blueprints)}
      # Blueprints made from other options
      ${concatStringsSep "\n" (mapAttrsToList (name: file: "cp ${file} $out/${name}") cfg.generatedBlueprints)}
    '';
in
{
  options.services.firn.authentik = {
    blueprints = mkOption {
      type = types.attrsOf (types.either types.path types.attrs);
      default = { };
      example = literalExpression ''
        {
          hermes-forward-auth = {
            version = 1;
            metadata.name = "hermes-forward-auth";
            metadata.labels."blueprints.goauthentik.io/instantiate" = "true";
            entries = [ { ... } ];
          };
        }
      '';
      description = ''
        Custom authentik blueprints, keyed by filename (without .yaml). Each
        value is either a path to a YAML file or (preferred) a Nix attrset
        rendered to YAML — so the config lives in Nix and is validated at build.
        Blueprints are auto-discovered and applied on startup (and re-applied
        periodically); use them to declaratively define applications, providers
        (proxy/LDAP/OIDC), outposts, flows, users, groups, brands. The module
        assembles these with the system blueprints into blueprints_dir. Each
        blueprint needs
          metadata.labels."blueprints.goauthentik.io/instantiate" = "true"
        to auto-apply. Schema: https://goauthentik.io/blueprints/schema.json
      '';
    };

    generatedBlueprints = mkOption {
      type = types.attrsOf types.package;
      default = { };
      internal = true;
      description = "Blueprints made from other options, keyed by file name.";
    };
  };

  config = mkIf cfg.enable (mkMerge [
    (mkIf (cfg.blueprints != { } || cfg.generatedBlueprints != { }) {
      services.authentik.settings.blueprints_dir = "${blueprintsDir}";
    })
  ]);
}
