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
        let
          pkgs = import nixpkgs { inherit system; };
        in
        lib.genAttrs names (
          name:
          inputs.systemd-nix.lib.buildUnits {
            inherit pkgs;
            name = "example-${name}";
            modules = [ (./. + "/${name}.nix") ];
          }
        );

      nixosModule = inputs.systemd-nix.nixosModules.default;

      # Run the NixOS example as a virtual machine on `system`.
      vmApp =
        system: machine:
        let
          inherit
            (machine.extendModules {
              modules = [ { virtualisation.host.pkgs = import nixpkgs { inherit system; }; } ];
            })
            config
            ;
        in
        {
          type = "app";
          meta.description = "Run the example NixOS configuration in a virtual machine";
          program = lib.getExe config.system.build.vm;
        };
    in
    {
      # `nix run ./examples#nixos` runs this in a virtual machine.
      nixosConfigurations = lib.genAttrs linuxSystems (
        system:
        lib.nixosSystem {
          modules = [
            nixosModule
            ./nixos/configuration.nix
            ./nixos/vm.nix
            { nixpkgs.hostPlatform = system; }
          ];
        }
      );

      apps =
        lib.genAttrs linuxSystems (system: {
          nixos = vmApp system inputs.self.nixosConfigurations.${system};
        })
        // {
          aarch64-darwin.nixos = vmApp "aarch64-darwin" inputs.self.nixosConfigurations.aarch64-linux;
        };

      # Units only make sense on Linux, so macOS builds the Linux ones, which
      # takes a Linux builder.
      packages = lib.genAttrs linuxSystems examplesFor // {
        aarch64-darwin = examplesFor "aarch64-linux";
      };

      checks = lib.recursiveUpdate (lib.genAttrs linuxSystems examplesFor) {
        # Boots a virtual machine, and GitHub's Arm runners can't do that.
        x86_64-linux.nixos = import ./nixos/test.nix {
          pkgs = import nixpkgs { system = "x86_64-linux"; };
          module = nixosModule;
        };
      };
    };
}
