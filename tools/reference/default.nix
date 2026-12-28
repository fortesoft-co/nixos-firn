# The options reference, docs/reference/<page>.md: every option, grouped by
# the file that declares it, and the systemd units and commands each file
# makes. Built from the modules; `nix run .#update-reference` copies it into
# docs/, and the docs check fails while the copy there differs.
{ pkgs, self }:
let
  inherit (pkgs) lib;
  root = "${toString self}/";
  rel = file: lib.removePrefix root (toString file);
  ours = file: lib.hasPrefix root (toString file);

  eval =
    module:
    import "${pkgs.path}/nixos/lib/eval-config.nix" {
      inherit (pkgs.stdenv.hostPlatform) system;
      modules = [ module ];
    };

  # Options from the modules alone, so no default is computed from a host.
  options = map (o: {
    inherit (o) name description type readOnly;
    default = o.default.text or null;
    example = o.example.text or null;
    declarations = map rel o.declarations;
  }) (
    lib.filter (o: o.visible && !o.internal) (
      lib.optionAttrSetToDocList (eval self.nixosModules.default).options.services.firn
    )
  );

  setups = import ./setups.nix { inherit self; };

  # A unit is made by the file that describes it; a timer, whose description
  # NixOS writes, by the file that sets when it runs.
  unitsOf =
    opts:
    lib.concatMap (
      kind:
      lib.concatMap (
        name:
        let
          unit = opts.systemd.${kind}.valueMeta.attrs.${name}.configuration.options;
          files = lib.filter ours (if kind == "timers" then unit.timerConfig.files else unit.description.files);
        in
        lib.optional (files != [ ]) {
          inherit kind name;
          files = map rel files;
        }
      ) (lib.attrNames opts.systemd.${kind}.valueMeta.attrs)
    ) [ "services" "timers" "sockets" "paths" ];

  commandsOf =
    opts:
    lib.concatMap (
      d:
      lib.optionals (ours d.file) (
        map (p: {
          name = p.meta.mainProgram or (lib.getName p);
          files = [ (rel d.file) ];
        }) d.value
      )
    ) opts.environment.systemPackages.definitionsWithLocations;

  setupOptions = map (s: (eval s).options) (lib.attrValues setups);

  units = lib.unique (lib.concatMap unitsOf setupOptions);
  commands = lib.unique (lib.concatMap commandsOf setupOptions);

  data = pkgs.writeText "firn-reference.json" (
    builtins.toJSON {
      inherit options;
      inherit units commands;
    }
  );
in
pkgs.runCommand "firn-reference"
  {
    nativeBuildInputs = [ pkgs.python3 ];
    # Every unit and command the modules make, for the names check.
    passthru.made = { inherit units commands; };
  }
  ''
  mkdir $out
  python3 -I ${./render.py} ${data} $out
''
