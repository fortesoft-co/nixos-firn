# The docs keep up with the modules: every option appears, in backticks, in
# its module's page (docs/<module>.md, docs/state.md for stateDir,
# docs/tunnel.md for tunnelConfig) unless that page links to its generated
# reference; every relative link and #anchor in README.md and docs/
# resolves; and docs/reference is what the modules generate.
# Evaluation only, no VM.
{ pkgs, self }:
let
  inherit (pkgs) lib;

  options =
    (import "${pkgs.path}/nixos/lib/eval-config.nix" {
      system = pkgs.stdenv.hostPlatform.system;
      modules = [ self.nixosModules.default ];
    }).options.services.firn;

  names = map (o: o.name) (
    lib.filter (o: o.visible && !o.internal) (lib.optionAttrSetToDocList options)
  );
  # Containers (an option with options under it) are documented by their
  # leaves.
  leaves = lib.filter (n: !lib.any (m: lib.hasPrefix "${n}." m) names) names;

  # services.firn.<module>.<rest> → { page; written = how the page names it }.
  entry =
    name:
    let
      parts = lib.splitString "." name;
      module = lib.elemAt parts 2;
      rest = lib.drop 3 parts;
    in
    if module == "stateDir" then
      {
        page = "state.md";
        written = name;
      }
    else if module == "tunnelConfig" then
      {
        page = "tunnel.md";
        written = lib.concatStringsSep "." rest;
      }
    else if module == "appAccess" then
      {
        page = "app-access.md";
        # appAccess.<name>.groups is written groups.
        written = lib.concatStringsSep "." (lib.drop 1 rest);
      }
    else
      {
        page = "${module}.md";
        written = lib.concatStringsSep "." rest;
      };

  expected = pkgs.writeText "firn-options.json" (builtins.toJSON (map entry leaves));
in
pkgs.runCommand "firn-docs"
  {
    nativeBuildInputs = [ pkgs.python3 ];
    docs = lib.fileset.toSource {
      root = ../.;
      fileset = lib.fileset.unions [
        ../README.md
        ../LICENSE
        ../docs
        # Link targets for the reference.
        ../modules
        ../lib
      ];
    };
  }
  ''
    python3 -I ${./docs.py} "$docs" ${expected}
    if ! diff -r ${self.packages.${pkgs.stdenv.hostPlatform.system}.reference} "$docs/docs/reference" > reference.diff; then
      head -40 reference.diff
      echo "docs/reference is out of date: run nix run .#update-reference"
      exit 1
    fi
    touch $out
  ''
