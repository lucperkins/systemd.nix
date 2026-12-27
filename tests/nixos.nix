# The module hands validated units to NixOS.
{
  pkgs,
  nixpkgs,
  module,
}:
let
  system =
    cfg:
    nixpkgs.lib.nixosSystem {
      modules = [
        module
        {
          nixpkgs.hostPlatform = pkgs.stdenv.hostPlatform.system;
          boot.isContainer = true;
          system.stateVersion = "26.05";
          systemd-nix = cfg;
          services.dbus.enable = true;
        }
      ];
    };
  good = system {
    units."hello.service" = {
      Service.ExecStart = pkgs.lib.getExe pkgs.hello;
      Install.WantedBy = "multi-user.target";
    };
    dropIns."hello.service".limits.Service.MemoryMax = "1G";
    dropIns."systemd-journald.service" = {
      a.Service.MemoryMax = "1G";
      b.Service.CPUWeight = 50;
    };
    user.units."agent.service".Service.ExecStart = pkgs.lib.getExe pkgs.hello;
    user.dropIns."agent.service".limits.Service.MemoryMax = "2G";
  };
  # Whether NixOS takes a unit with this directive. Only the name differs, so
  # nothing else can be what it objects to.
  accepts =
    directive:
    (builtins.tryEval (
      builtins.deepSeq
        (system { units."hello.service".Service.${directive} = "/bin/x"; })
        .config.systemd.units."hello.service".text
        null
    )).success;
in
assert accepts "ExecStart";
assert !accepts "ExecStrat";
pkgs.runCommand "nixos-test" { } ''
  units=${good.config.environment.etc."systemd/system".source}
  grep -q '^ExecStart=${pkgs.lib.getExe pkgs.hello}$' $units/hello.service
  test -e $units/multi-user.target.wants/hello.service
  grep -q MemoryMax=1G $units/hello.service.d/limits.conf
  grep -q MemoryMax=1G $units/systemd-journald.service.d/a.conf
  grep -q CPUWeight=50 $units/systemd-journald.service.d/b.conf
  user=${good.config.environment.etc."systemd/user".source}
  test -e $user/agent.service
  grep -q MemoryMax=2G $user/agent.service.d/limits.conf
  touch $out
''
