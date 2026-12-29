# A NixOS machine that serves a page about itself. systemd.nix provides the
# service and timer that write the page, and adjusts the nginx that NixOS sets up
# to serve it.
{ pkgs, ... }:
{
  systemd-nix = { systemd, ... }: {
    units = {
      "status.service" = {
        Unit.Description = "Write the status page";
        Service = {
          Type = "oneshot";
          ExecStart = systemd.script {
            inherit pkgs;
            name = "write-status";
            runtimeInputs = [ pkgs.systemd ];
            text = ''
              {
                echo "Updated $(date)"
                echo
                systemctl list-units --type=service --state=running --no-pager
              } > "$STATE_DIRECTORY/index.txt"
            '';
          };
          StateDirectory = "status";
          ProtectSystem = "strict";
          ProtectHome = true;
          PrivateTmp = true;
          NoNewPrivileges = true;
        };
      };
      "status.timer" = {
        Unit.Description = "Update the status page";
        Timer = {
          OnActiveSec = 0;
          OnUnitActiveSec = "10s";
          AccuracySec = "1s";
        };
        Install.WantedBy = "timers.target";
      };
    };

    # nginx.service itself comes from NixOS.
    dropIns."nginx.service".limits.Service = {
      MemoryMax = "256M";
      TasksMax = 64;
    };
  };

  services.nginx = {
    enable = true;
    virtualHosts.default = {
      root = "/var/lib/status";
      locations."/".index = "index.txt";
    };
  };
  networking.firewall.allowedTCPPorts = [ 80 ];

  system.stateVersion = "26.05";
}
