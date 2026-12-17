# Three oneshot services: dump the database, upload the dump, and prune old
# backups. One timer runs the first two every night, another prunes weekly.
{ pkgs, systemd }:
let
  inherit (pkgs.lib) getExe getExe';

  restic = getExe pkgs.restic;
  environment = {
    RESTIC_REPOSITORY = "/srv/backups";
    RESTIC_PASSWORD_FILE = "/etc/restic/password";
  };
in
systemd.buildUnits {
  inherit pkgs;
  name = "example-backup";
  units = {
    "backup-dump.service" = {
      Unit = {
        Description = "Dump the database";
        After = "postgresql.service";
      };
      Service = {
        Type = "oneshot";
        User = "postgres";
        StateDirectory = "backup";
        ExecStart = systemd.exec [
          (getExe' pkgs.postgresql "pg_dumpall")
          "--file"
          "/var/lib/backup/all.sql"
        ];
      };
    };

    # Starting this starts the dump first, and a failed dump stops the upload.
    "backup-upload.service" = {
      Unit = {
        Description = "Upload the database dump";
        Requires = "backup-dump.service";
        After = [
          "backup-dump.service"
          "network-online.target"
        ];
        Wants = "network-online.target";
      };
      Service = {
        Type = "oneshot";
        Environment = environment;
        # Arguments are passed literally: quoting and `%` are handled.
        ExecStart = systemd.exec [
          restic
          "backup"
          "--tag"
          "nightly 100%"
          "/var/lib/backup"
        ];
      };
    };
    "backup-upload.timer" = {
      Unit.Description = "Back up the database every night";
      Timer = {
        OnCalendar = "*-*-* 03:00:00";
        RandomizedDelaySec = "15min";
        Persistent = true;
      };
      Install.WantedBy = "timers.target";
    };

    "backup-prune.service" = {
      Unit = {
        Description = "Prune old backups";
        After = "backup-upload.service";
      };
      Service = {
        Type = "oneshot";
        Environment = environment;
        # Only oneshot services may have several commands.
        ExecStart = [
          "${restic} forget --keep-daily 7 --keep-weekly 4 --prune"
          "${restic} check"
        ];
      };
    };
    "backup-prune.timer" = {
      Unit.Description = "Prune old backups every week";
      Timer = {
        OnCalendar = "Sun 05:00";
        Persistent = true;
      };
      Install.WantedBy = "timers.target";
    };
  };
}
