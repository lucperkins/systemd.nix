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
        f: lib.genAttrs supportedSystems (system: f (import nixpkgs { inherit system; }));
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
        }
        # These run systemd itself.
        // lib.optionalAttrs pkgs.stdenv.hostPlatform.isLinux {
          differential = import ./differential.nix {
            inherit pkgs;
            systemdLib = systemd-nix.lib.forSystemd pkgs.systemd;
          };
          conditions = import ./conditions.nix {
            inherit pkgs;
            systemdLib = systemd-nix.lib.forSystemd pkgs.systemd;
          };
          syscalls = import ./syscalls.nix {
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
