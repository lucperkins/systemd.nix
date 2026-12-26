{
  description = "Tests for systemd.nix";

  inputs.systemd-nix.url = "path:..";

  outputs =
    inputs:
    let
      inherit (inputs) systemd-nix;
      inherit (systemd-nix.inputs) nixpkgs;
      inherit (nixpkgs) lib;

      supportedSystems = [
        "x86_64-linux"
        "aarch64-linux"
        "aarch64-darwin"
      ];
      forEachSupportedSystem =
        f: lib.genAttrs supportedSystems (system: f nixpkgs.legacyPackages.${system});
    in
    {
      checks = forEachSupportedSystem (
        pkgs:
        {
          eval = import ./eval.nix { inherit pkgs; };
          schemas = pkgs.runCommand "schemas-up-to-date" { } (
            lib.concatStrings (
              lib.mapAttrsToList (v: drv: "diff ${systemd-nix}/schema/systemd-${v}.json ${drv}\n") (
                import (systemd-nix + "/schema/generate.nix") { inherit pkgs; }
              )
            )
            + "touch $out"
          );
          # The same formatter as `nix fmt`, which needs a writable tree.
          formatting =
            pkgs.runCommand "formatting"
              { nativeBuildInputs = [ systemd-nix.formatter.${pkgs.stdenv.hostPlatform.system} ]; }
              ''
                cp -r --no-preserve=mode ${systemd-nix} source
                treefmt --ci --tree-root source source
                touch $out
              '';
          # Offline, since builds have no network access.
          zizmor = pkgs.runCommand "zizmor" { nativeBuildInputs = [ pkgs.zizmor ]; } ''
            zizmor --offline --no-progress ${systemd-nix}/.github/workflows
            touch $out
          '';
        }
        # These run systemd itself.
        // lib.optionalAttrs pkgs.stdenv.hostPlatform.isLinux {
          differential = import ./differential.nix {
            inherit pkgs;
            systemdLib = systemd-nix.lib.forSystemd pkgs.systemd;
          };
          build = import ./build.nix {
            inherit pkgs;
            systemdLib = systemd-nix.lib;
          };
          nixos = import ./nixos.nix {
            inherit pkgs nixpkgs;
            module = systemd-nix.nixosModules.default;
          };
        }
      );
    };
}
