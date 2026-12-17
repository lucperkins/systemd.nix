# Two long-running services, a web server and a metrics exporter, sharing one
# set of sandboxing options. Settings are plain attribute sets, so sharing
# them takes nothing more than `//`.
{ pkgs, systemd }:
let
  inherit (pkgs.lib) getExe getExe';

  hardening = {
    DynamicUser = true;
    # An empty list means "none", not "unset".
    CapabilityBoundingSet = [ ];
    NoNewPrivileges = true;
    ProtectSystem = "strict";
    ProtectHome = true;
    PrivateDevices = true;
    PrivateTmp = true;
    ProtectKernelModules = true;
    ProtectKernelTunables = true;
    ProtectControlGroups = true;
    RestrictNamespaces = true;
    RestrictAddressFamilies = [
      "AF_INET"
      "AF_INET6"
      "AF_UNIX"
    ];
    SystemCallArchitectures = "native";
    # One line per element, so the second filters the first.
    SystemCallFilter = [
      "@system-service"
      "~@privileged @resources"
    ];
  };

  restart = {
    Restart = "on-failure";
    RestartSec = "2s";
  };
in
systemd.buildUnits {
  inherit pkgs;
  name = "example-hardened";
  units = {
    "web.service" = {
      Unit = {
        Description = "Static file server";
        After = "network.target";
        StartLimitIntervalSec = "5min";
        StartLimitBurst = 5;
      };
      Service =
        hardening
        // restart
        // {
          ExecStart = systemd.exec [
            (getExe pkgs.caddy)
            "file-server"
            "--root"
            "/srv/www"
            "--listen"
            ":8080"
          ];
          StateDirectory = "web";
          # `%S` is /var/lib. Specifiers work in plain strings, but the
          # attribute set form of Environment would pass it through literally.
          Environment = "XDG_DATA_HOME=%S/web";
          MemoryMax = "512M";
          TasksMax = 256;
        };
      Install.WantedBy = "multi-user.target";
    };

    "metrics.service" = {
      Unit = {
        Description = "Host metrics exporter";
        After = "network.target";
      };
      Service =
        hardening
        // restart
        // {
          ExecStart = systemd.exec [
            (getExe' pkgs.prometheus-node-exporter "node_exporter")
            "--web.listen-address=127.0.0.1:9100"
          ];
          # Reads interface details over netlink, which `hardening` forbids.
          RestrictAddressFamilies = hardening.RestrictAddressFamilies ++ [ "AF_NETLINK" ];
          # Only reachable from this machine.
          IPAddressDeny = "any";
          IPAddressAllow = "localhost";
          MemoryMax = "64M";
        };
      Install.WantedBy = "multi-user.target";
    };
  };
}
