# NixOS integration: units declared here are validated against the systemd
# the system actually runs, then handed to NixOS's own `systemd.units`.
{ mkLib }:
{
  config,
  lib,
  pkgs,
  ...
}:
let
  systemdLib = mkLib {
    inherit lib;
    version = lib.toInt (lib.versions.major config.systemd.package.version);
  };
  inherit (config.systemd-nix) result;

  toNixos = _: unit: {
    inherit (unit) text;
    wantedBy = unit.install.WantedBy;
    requiredBy = unit.install.RequiredBy;
    upheldBy = unit.install.UpheldBy;
    aliases = unit.install.Alias;
  };

  # NixOS allows one drop-in per unit, always called overrides.conf. Going
  # through a package keeps them all, under their own names.
  dropIns = systemdLib.internal.buildTree {
    inherit pkgs;
    inherit (result) dropIns;
    units = { };
    user = {
      inherit (result.user) dropIns;
      units = { };
    };
    systemd = config.systemd.package;
    verify = false;
    name = "systemd-nix-drop-ins";
  };
in
{
  options.systemd-nix = lib.mkOption {
    type = lib.types.submoduleWith {
      modules = [
        systemdLib.module
        { _module.args.pkgs = pkgs; }
      ];
    };
    default = { };
    description = "Systemd units, validated during evaluation.";
  };

  config.systemd = {
    units = lib.mapAttrs toNixos result.units;
    user.units = lib.mapAttrs toNixos result.user.units;
    packages = lib.mkIf (config.systemd-nix.dropIns != { } || config.systemd-nix.user.dropIns != { }) [
      dropIns
    ];
  };
}
