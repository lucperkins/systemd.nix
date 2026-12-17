# Two services run by each user's own systemd instance.
{ pkgs, systemd }:
let
  inherit (pkgs.lib) getExe getExe';
in
systemd.buildUnits {
  inherit pkgs;
  name = "example-user";
  scope = "user";
  units = {
    "syncthing.service" = {
      Unit.Description = "Sync files between devices";
      Service = {
        ExecStart = systemd.exec [
          (getExe pkgs.syncthing)
          "serve"
          "--no-browser"
        ];
        Restart = "on-failure";
        # %h is the user's home directory.
        WorkingDirectory = "%h";
      };
      Install.WantedBy = "default.target";
    };

    "ssh-agent.service" = {
      Unit.Description = "Hold SSH keys in memory";
      Service = {
        # %t is the user's runtime directory. `exec` would escape it, so this
        # is a plain string. Set SSH_AUTH_SOCK to the same path to use it.
        ExecStart = "${getExe' pkgs.openssh "ssh-agent"} -D -a %t/ssh-agent.sock";
        # ssh-agent exits with 2 when it's told to stop.
        SuccessExitStatus = 2;
      };
      Install.WantedBy = "default.target";
    };
  };
}
