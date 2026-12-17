# A disk mounted on first use, and two services that need it. systemd requires
# mount units to be named after their path, which escapePath takes care of.
{ pkgs, systemd }:
let
  inherit (pkgs.lib) getExe getExe';

  where = "/data/my-disk";
  name = systemd.escapePath where;
in
systemd.buildUnits {
  inherit pkgs;
  name = "example-mount";
  units = {
    "${name}.mount" = {
      Unit.Description = "Data disk";
      Mount = {
        What = "/dev/disk/by-label/data";
        Where = where;
        Type = "ext4";
        Options = "noatime";
      };
    };
    "${name}.automount" = {
      Unit.Description = "Mount the data disk on first use";
      Automount = {
        Where = where;
        TimeoutIdleSec = "10min";
      };
      Install.WantedBy = "local-fs.target";
    };

    "files.service" = {
      Unit = {
        Description = "Serve the data disk over HTTP";
        After = "network.target";
        # Orders this after the mount, and stops it if the disk goes away.
        RequiresMountsFor = where;
      };
      Service = {
        ExecStart = systemd.exec [
          (getExe pkgs.caddy)
          "file-server"
          "--browse"
          "--root"
          where
          "--listen"
          ":8080"
        ];
        DynamicUser = true;
        StateDirectory = "files";
        Environment = "XDG_DATA_HOME=%S/files";
        ReadOnlyPaths = where;
      };
      Install.WantedBy = "multi-user.target";
    };

    "trim.service" = {
      Unit = {
        Description = "Discard unused blocks on the data disk";
        RequiresMountsFor = where;
      };
      Service = {
        Type = "oneshot";
        ExecStart = systemd.exec [
          (getExe' pkgs.util-linux "fstrim")
          "--verbose"
          where
        ];
      };
    };
    "trim.timer" = {
      Unit.Description = "Trim the data disk every week";
      Timer = {
        OnCalendar = "weekly";
        Persistent = true;
      };
      Install.WantedBy = "timers.target";
    };
  };
}
