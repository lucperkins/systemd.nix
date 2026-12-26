{
  description = "Example units for systemd.nix";

  inputs.systemd-nix.url = "path:..";

  outputs =
    inputs:
    let
      inherit (inputs.systemd-nix.inputs) nixpkgs;
      inherit (nixpkgs) lib;

      linuxSystems = [
        "x86_64-linux"
        "aarch64-linux"
      ];

      # NAME.nix as NAME.
      names = map (lib.removeSuffix ".nix") (
        lib.filter (file: lib.hasSuffix ".nix" file && file != "flake.nix") (
          lib.attrNames (builtins.readDir ./.)
        )
      );
      examplesFor =
        system:
        lib.genAttrs names (
          name:
          inputs.systemd-nix.lib.buildUnits {
            pkgs = nixpkgs.legacyPackages.${system};
            name = "example-${name}";
            modules = [ (./. + "/${name}.nix") ];
          }
        );
    in
    {
      # Units only make sense on Linux, so macOS builds the Linux ones, which
      # takes a Linux builder.
      packages = lib.genAttrs linuxSystems examplesFor // {
        aarch64-darwin = examplesFor "aarch64-linux";
      };

      checks = lib.genAttrs linuxSystems examplesFor;
    };
}
