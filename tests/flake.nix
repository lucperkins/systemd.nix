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
          eval = import ./eval.nix { inherit lib pkgs; };
          schemas = pkgs.runCommand "schemas-up-to-date" { } (
            lib.concatStrings (
              lib.mapAttrsToList (v: drv: "diff ${systemd-nix}/schema/systemd-${v}.json ${drv}\n") (
                import (systemd-nix + "/schema/generate.nix") { inherit lib pkgs; }
              )
            )
            + "touch $out"
          );
          readme =
            let
              readme = import (systemd-nix + "/schema/readme.nix") { inherit lib pkgs; } (
                systemd-nix + "/README.md.j2"
              );
            in
            pkgs.runCommand "readme-up-to-date" { } ''
              diff ${systemd-nix}/README.md ${readme}
              touch $out
            '';
        }
        # These run systemd itself.
        // lib.optionalAttrs pkgs.stdenv.hostPlatform.isLinux {
          differential = import ./differential.nix {
            inherit lib pkgs;
            systemdLib = systemd-nix.lib.forSystemd pkgs.systemd;
          };
          conditions = import ./conditions.nix {
            inherit lib pkgs;
            systemdLib = systemd-nix.lib.forSystemd pkgs.systemd;
          };
          syscalls = import ./syscalls.nix {
            inherit lib pkgs;
            systemdLib = systemd-nix.lib.forSystemd pkgs.systemd;
          };
          build = import ./build.nix {
            inherit lib pkgs;
            systemdLib = systemd-nix.lib;
          };
          nixos = import ./nixos.nix {
            inherit lib pkgs nixpkgs;
            module = systemd-nix.nixosModules.default;
          };
        }
      );
    };
}
