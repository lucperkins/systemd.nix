# README.md, rendered from README.md.j2 with the versions in generate.nix.
{ lib, pkgs }:
let
  versions = map lib.toInt (lib.attrNames (import ./generate.nix { inherit lib pkgs; }));
  data = pkgs.writers.writeJSON "readme.json" {
    oldest = lib.foldl' lib.min (lib.head versions) versions;
    newest = lib.foldl' lib.max (lib.head versions) versions;
  };
in
template:
pkgs.runCommand "README.md" { nativeBuildInputs = [ pkgs.minijinja ]; } ''
  minijinja-cli --strict --autoescape none ${template} ${data} > $out
''
