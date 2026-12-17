# A queue and some workers that use it. The workers are instances of one
# template; a target groups everything, and a slice caps what they use in
# total. Like any module, this one can have options of its own.
{
  config,
  lib,
  pkgs,
  systemd,
  ...
}:
let
  inherit (lib) getExe';

  workers = map (n: "worker@${toString n}.service") (lib.range 1 config.workers.count);
in
{
  options.workers.count = lib.mkOption {
    type = lib.types.ints.between 1 64;
    default = 3;
    description = "How many workers to run.";
  };

  config.units = {
    "queue.service" = {
      Unit = {
        Description = "Job queue";
        PartOf = "workers.target";
      };
      Service = {
        Type = "notify";
        ExecStart = systemd.exec [
          (getExe' pkgs.redis "redis-server")
          "--port"
          0
          "--unixsocket"
          "/run/queue/redis.sock"
          # The workers run as other users and have to be able to connect.
          "--unixsocketperm"
          "777"
          "--supervised"
          "systemd"
          "--dir"
          "/var/lib/queue"
        ];
        Slice = "workers.slice";
        RuntimeDirectory = "queue";
        StateDirectory = "queue";
        DynamicUser = true;
      };
    };

    "worker@.service" = {
      Unit = {
        Description = "Worker %i";
        PartOf = "workers.target";
        Requires = "queue.service";
        After = "queue.service";
      };
      Service = {
        # Stands in for a real worker.
        ExecStart = "${getExe' pkgs.coreutils "sleep"} infinity";
        Environment = [
          "WORKER_ID=%i"
          "QUEUE=/run/queue/redis.sock"
        ];
        Slice = "workers.slice";
        Restart = "always";
        DynamicUser = true;
      };
    };

    "workers.target" = {
      Unit = {
        Description = "The queue and all workers";
        Wants = [ "queue.service" ] ++ workers;
      };
      Install.WantedBy = "multi-user.target";
    };
    "workers.slice" = {
      Unit.Description = "Resources shared by the queue and its workers";
      Slice = {
        CPUQuota = "200%";
        MemoryMax = "2G";
      };
    };
  };
}
