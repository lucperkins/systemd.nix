# The module hands validated units to NixOS.
{
  pkgs,
  nixpkgs,
  module,
}:
let
  system =
    units:
    nixpkgs.lib.nixosSystem {
      modules = [
        module
        {
          nixpkgs.hostPlatform = pkgs.stdenv.hostPlatform.system;
          boot.isContainer = true;
          system.stateVersion = "26.05";
          systemd-nix.units = units;
        }
      ];
    };
  good = system {
    "hello.service" = {
      Service.ExecStart = pkgs.lib.getExe pkgs.hello;
      Install.WantedBy = "multi-user.target";
    };
  };
  bad = system { "hello.service".Service.ExecStrat = "/bin/x"; };
in
assert !(builtins.tryEval (builtins.deepSeq bad.config.systemd.units null)).success;
pkgs.runCommand "nixos-test" { } ''
  units=${good.config.environment.etc."systemd/system".source}
  grep -q '^ExecStart=${pkgs.lib.getExe pkgs.hello}$' $units/hello.service
  test -e $units/multi-user.target.wants/hello.service
  touch $out
''
