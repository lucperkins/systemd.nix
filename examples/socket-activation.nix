# Services that only start once somebody connects, done both ways:
#
#   echo    one service instance per connection (Accept=yes)
#   proxy   one service for all connections, which brings up a backend that
#           knows nothing about socket activation
{ pkgs, systemd }:
let
  inherit (pkgs.lib) getExe getExe';
in
systemd.buildUnits {
  inherit pkgs;
  name = "example-socket-activation";
  units = {
    "echo.socket" = {
      Unit.Description = "Echo socket";
      Socket = {
        ListenStream = [
          "127.0.0.1:7777"
          "/run/echo.sock"
        ];
        Accept = true;
        MaxConnections = 16;
      };
      Install.WantedBy = "sockets.target";
    };
    "echo@.service" = {
      Unit.Description = "Echo connection %i";
      Service = {
        ExecStart = getExe' pkgs.coreutils "cat";
        StandardInput = "socket";
        StandardOutput = "socket";
        StandardError = "journal";
        DynamicUser = true;
      };
    };

    "proxy.socket" = {
      Unit.Description = "Front door for the backend";
      Socket.ListenStream = 8080;
      Install.WantedBy = "sockets.target";
    };
    "proxy.service" = {
      Unit = {
        Description = "Forward connections to the backend";
        Requires = [
          "proxy.socket"
          "backend.service"
        ];
        After = [
          "proxy.socket"
          "backend.service"
        ];
      };
      Service = {
        Type = "notify";
        # Exits when idle, and the next connection starts it again.
        ExecStart = systemd.exec [
          "${pkgs.systemd}/lib/systemd/systemd-socket-proxyd"
          "--exit-idle-time=10min"
          "127.0.0.1:8081"
        ];
        DynamicUser = true;
        PrivateTmp = true;
      };
    };
    "backend.service" = {
      Unit = {
        Description = "Web server that starts on demand";
        # Stop along with the proxy.
        StopWhenUnneeded = true;
      };
      Service = {
        Type = "notify";
        ExecStart = systemd.exec [
          (getExe pkgs.caddy)
          "file-server"
          "--root"
          "/srv/www"
          "--listen"
          "127.0.0.1:8081"
        ];
        DynamicUser = true;
        StateDirectory = "backend";
        Environment = "XDG_DATA_HOME=%S/backend";
      };
    };
  };
}
