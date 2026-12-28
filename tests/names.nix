# Names: every systemd unit and command firn's modules make starts with
# `firn-`, so they're found together and clash with nothing else on the
# host. What carries another project's own name is listed here, with why;
# a new unit or command is either named ours or added to that list.
# Evaluation only, no VM.
{
  pkgs,
  self,
}:
let
  inherit (pkgs) lib;
  prefix = "firn-";

  # Not ours to name.
  kept = { };

  inherit (self.packages.${pkgs.stdenv.hostPlatform.system}.reference) made;
  names = lib.unique (map (x: x.name) (made.units ++ made.commands));

  stray = lib.filter (n: !(lib.hasPrefix prefix n) && !(kept ? ${n})) names;
  gone = lib.filter (n: !(lib.elem n names)) (lib.attrNames kept);
in
assert lib.assertMsg (names != [ ]) "names: no unit or command found; the check is looking in the wrong place";
assert lib.assertMsg (stray == [ ]) ''
  names: these don't start with `${prefix}`: ${lib.concatStringsSep ", " stray}.
  Rename them, or list them in tests/names.nix with why they keep their name.'';
assert lib.assertMsg (gone == [ ]) ''
  names: listed in tests/names.nix but no longer made: ${lib.concatStringsSep ", " gone}. Remove them.'';
pkgs.runCommand "firn-names" { } "touch $out"
