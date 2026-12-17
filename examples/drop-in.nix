# Adjust three services that something else provides, without replacing them.
# The result contains only drop-ins, so it does nothing on its own.
{ pkgs, systemd }:
let
  alwaysRestart = {
    Unit.StartLimitIntervalSec = 0;
    Service = {
      Restart = "always";
      RestartSec = "5s";
    };
  };
in
systemd.buildUnits {
  inherit pkgs;
  name = "example-drop-in";
  dropIns = {
    "nginx.service" = {
      restart = alwaysRestart;
      limits.Service = {
        MemoryMax = "1G";
        LimitNOFILE = 65536;
      };
    };
    "redis.service" = {
      restart = alwaysRestart;
      limits.Service.MemoryMax = "512M";
    };
    "postgresql.service" = {
      # Let other services be killed first when memory runs out.
      priority.Service = {
        OOMScoreAdjust = -500;
        CPUWeight = 500;
      };
    };
  };
}
