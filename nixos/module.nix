# NixOS integration: units declared here are validated against the systemd
# the system actually runs, then handed to NixOS's own `systemd.units`.
{ mkLib }:
{
  config,
  lib,
  ...
}:
let
  systemdLib = mkLib {
    inherit lib;
    version = lib.toInt (lib.versions.major config.systemd.package.version);
  };

  toNixos =
    name: settings:
    let
      unit = systemdLib.mkUnit name settings;
    in
    {
      inherit (unit) text;
      wantedBy = unit.install.WantedBy;
      requiredBy = unit.install.RequiredBy;
      upheldBy = unit.install.UpheldBy;
      aliases = unit.install.Alias;
    };

  mkUnits =
    scope:
    lib.mkOption {
      type = systemdLib.types.units;
      default = { };
      example = lib.literalExpression ''
        {
          "hello.service" = {
            Unit.Description = "Say hello";
            Service.ExecStart = "''${pkgs.hello}/bin/hello";
            Install.WantedBy = "multi-user.target";
          };
        }
      '';
      description = ''
        Systemd ${scope} units, keyed by full unit name. Sections and
        directives use systemd's own names and are validated during evaluation.
      '';
    };
in
{
  options.systemd-nix = {
    units = mkUnits "system";
    user.units = mkUnits "user";
  };

  config.systemd = {
    units = lib.mapAttrs toNixos config.systemd-nix.units;
    user.units = lib.mapAttrs toNixos config.systemd-nix.user.units;
  };
}
