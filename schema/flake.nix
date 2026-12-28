{
  description = "Schema generator for systemd.nix";

  inputs.systemd-nix.url = "path:..";

  outputs =
    inputs:
    let
      inherit (inputs.systemd-nix.inputs) nixpkgs;
      inherit (nixpkgs) lib;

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
            pkgs = import nixpkgs { inherit system; };
          }
        );
    in
    {
      # Run from the root of the repo: `nix run ./schema`
      apps = forEachSupportedSystem (
        { pkgs, system }:
        {
          default = inputs.self.apps.${system}.update-schemas;
          update-schemas = {
            type = "app";
            meta.description = "Regenerate the systemd schemas";
            program = lib.getExe (
              pkgs.writeShellApplication {
                name = "update-schemas";
                text = lib.concatStrings (
                  lib.mapAttrsToList (v: drv: "install -m 644 ${drv} schema/systemd-${v}.json\n") (
                    import ./generate.nix { inherit lib pkgs; }
                  )
                );
              }
            );
          };
          update-systemd = {
            type = "app";
            meta.description = "Catch up with the systemd in the latest Nixpkgs";
            program = lib.getExe (
              pkgs.writeShellApplication {
                name = "update-systemd";
                runtimeInputs = [ pkgs.nushell ];
                text = "nu --no-config-file ${./update-systemd.nu}";
              }
            );
          };
        }
      );
    };
}
