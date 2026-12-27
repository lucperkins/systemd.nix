{
  description = "systemd.nix: generate systemd units from Nix, validated against systemd's own grammar";

  inputs.nixpkgs.url = "https://flakehub.com/f/NixOS/nixpkgs/0.1";

  outputs =
    inputs:
    let
      inherit (inputs.nixpkgs) lib;

      supportedSystems = [
        "x86_64-linux"
        "aarch64-linux"
        "aarch64-darwin"
      ];
      forEachSupportedSystem =
        f:
        lib.genAttrs supportedSystems (
          system:
          f {
            inherit system;
            pkgs = import inputs.nixpkgs { inherit system; };
          }
        );
    in
    {
      lib = import ./lib { inherit lib; };

      nixosModules.default = ./nixos/module.nix;

      formatter = forEachSupportedSystem ({ pkgs, ... }: pkgs.nixfmt-tree);

      # Checks of the repo itself. The library's tests are in ./tests.
      checks = forEachSupportedSystem (
        { pkgs, system }:
        {
          # The same formatter as `nix fmt`, which needs a writable tree.
          formatting =
            pkgs.runCommand "formatting" { nativeBuildInputs = [ inputs.self.formatter.${system} ]; }
              ''
                cp -r --no-preserve=mode ${inputs.self} source
                treefmt --ci --tree-root source source
                touch $out
              '';
          # Leaves function arguments alone: it doesn't see `args.version` as a use
          # of `version`, and the examples all take the same ones.
          deadnix = pkgs.runCommand "deadnix" { nativeBuildInputs = [ pkgs.deadnix ]; } ''
            deadnix --fail --no-lambda-pattern-names ${inputs.self}
            touch $out
          '';
          statix = pkgs.runCommand "statix" { nativeBuildInputs = [ pkgs.statix ]; } ''
            statix check ${inputs.self}
            touch $out
          '';
          # Offline, since builds have no network access.
          zizmor = pkgs.runCommand "zizmor" { nativeBuildInputs = [ pkgs.zizmor ]; } ''
            zizmor --offline --no-progress ${inputs.self}/.github/workflows
            touch $out
          '';
        }
      );
    };
}
