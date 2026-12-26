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
        f:
        lib.genAttrs supportedSystems (
          system:
          f {
            inherit system;
            pkgs = inputs.nixpkgs.legacyPackages.${system};
          }
        );
    in
    {
      lib = mkLib { inherit lib; };

      nixosModules.default = import ./nixos/module.nix { inherit mkLib; };

      # `nix run` regenerates ./schema
      apps = forEachSupportedSystem (
        { pkgs, system }: {
          default = inputs.self.apps.${system}.update-schemas;
          update-schemas = {
            type = "app";
            meta.description = "Regenerate the systemd schemas";
            program = lib.getExe (
              pkgs.writeShellApplication {
                name = "update-schemas";
                text = lib.concatStrings (
                  lib.mapAttrsToList (v: drv: "install -m 644 ${drv} schema/systemd-${v}.json\n") (
                    import ./schema/generate.nix { inherit pkgs; }
                  )
                );
              }
            );
          };
        }
      );

      formatter = forEachSupportedSystem ({ pkgs, ... }: pkgs.nixfmt-tree);
    };
}
