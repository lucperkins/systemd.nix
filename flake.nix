{
  description = "Generate systemd units from Nix, validated against systemd's own grammar";

  inputs.nixpkgs.url = "https://flakehub.com/f/NixOS/nixpkgs/0.1";

  outputs =
    inputs:
    let
      inherit (inputs.nixpkgs) lib;
      mkLib = import ./lib;

      supportedSystems = [
        "x86_64-linux"
        "aarch64-linux"
        "aarch64-darwin"
      ];
      forEachSupportedSystem =
        f: lib.genAttrs supportedSystems (system: f inputs.nixpkgs.legacyPackages.${system});

      # Sources the schemas in ./schema are generated from.
      systemdSources = {
        "255" = "sha256-Bis+e48cDucv2bgC8G7h5YDB7gsh+6wCW3o/OV7ivuE=";
        "256" = "sha256-myLIVnuOM9v1lQ07O9OZkSYiWxb59Rp2iF4vlPdbjeU=";
        "257" = "sha256-UMjBZatLmrjetHgCvaEFBOUHejWC7WILB4+UlWC7MbY=";
        "258" = "sha256-xtGZaVNsBNxkidgfVBu8xtvj0SxpY6OyJCUE+gq59qE=";
        "259" = "sha256-lJUX1sWRouhEEPZoA9UjjOy5IUZYGGV8pltAU0E4Dsg=";
        "260" = "sha256-tg3sqC+wRAqkHNwcWGttfvQbgmHoj8zk/tH8bcrRM7c=";
        "261" = "sha256-6IB1ZEQqQ0impwBhCaLZAEgMVkVFU61JDVlGotxNzGQ=";
        "262" = "sha256-oGzFW2dD8abLXBwDczr1hvl712s03CHTUqOz6uPfhmQ=";
      };
      schemas =
        pkgs:
        lib.mapAttrs (
          version: hash:
          pkgs.runCommand "systemd-${version}.json" { nativeBuildInputs = [ pkgs.python3 ]; } ''
            python3 ${./schema/generate.py} ${
              pkgs.fetchFromGitHub {
                owner = "systemd";
                repo = "systemd";
                tag = "v${version}";
                inherit hash;
              }
            } ${version} > $out
          ''
        ) systemdSources;

      # examples/NAME.nix as example-NAME. Units only make sense on Linux, so
      # macOS builds the Linux ones, which takes a Linux builder.
      examples =
        pkgs:
        let
          linuxPkgs =
            if pkgs.stdenv.hostPlatform.isLinux then pkgs else inputs.nixpkgs.legacyPackages.aarch64-linux;
        in
        lib.mapAttrs' (
          file: _:
          lib.nameValuePair "example-${lib.removeSuffix ".nix" file}" (
            inputs.self.lib.buildUnits {
              pkgs = linuxPkgs;
              name = "example-${lib.removeSuffix ".nix" file}";
              modules = [ (./examples + "/${file}") ];
            }
          )
        ) (builtins.readDir ./examples);
    in
    {
      lib = mkLib { inherit lib; };

      nixosModules.default = import ./nixos/module.nix { inherit mkLib; };

      packages = forEachSupportedSystem examples;

      # `nix run` regenerates ./schema
      apps = forEachSupportedSystem (pkgs: {
        default = {
          type = "app";
          meta.description = "Regenerate the systemd schemas";
          program = lib.getExe (
            pkgs.writeShellApplication {
              name = "update-schemas";
              text = lib.concatStrings (
                lib.mapAttrsToList (v: drv: "install -m 644 ${drv} schema/systemd-${v}.json\n") (schemas pkgs)
              );
            }
          );
        };
      });

      checks = forEachSupportedSystem (
        pkgs:
        {
          eval = import ./tests/eval.nix { inherit pkgs mkLib; };
          schemas = pkgs.runCommand "schemas-up-to-date" { } (
            lib.concatStrings (
              lib.mapAttrsToList (v: drv: "diff ${./schema}/systemd-${v}.json ${drv}\n") (schemas pkgs)
            )
            + "touch $out"
          );
        }
        # These run systemd itself.
        // lib.optionalAttrs pkgs.stdenv.hostPlatform.isLinux {
          differential = import ./tests/differential.nix {
            inherit pkgs;
            systemdLib = inputs.self.lib.forSystemd pkgs.systemd;
          };
          build = import ./tests/build.nix {
            inherit pkgs;
            systemdLib = inputs.self.lib;
          };
          examples = pkgs.linkFarm "examples" (examples pkgs);
          nixos = import ./tests/nixos.nix {
            inherit pkgs;
            inherit (inputs) nixpkgs;
            module = inputs.self.nixosModules.default;
          };
        }
      );

      formatter = forEachSupportedSystem (pkgs: pkgs.nixfmt-tree);
    };
}
