# What it takes to try the configuration as a throwaway virtual machine.
{ modulesPath, ... }:
{
  imports = [ (modulesPath + "/virtualisation/qemu-vm.nix") ];

  networking.hostName = "example";
  services.getty.autologinUser = "root";
  users.motd = ''

    The status page is at http://localhost:8080 on the host.
    Run `systemctl cat nginx status.timer` to see the units, and `poweroff` to quit.
  '';

  # On macOS, Nix renames this file's directory because it clashes with
  # `terminfo/L`, so the initrd wouldn't build. Nothing here needs it.
  boot.initrd.systemd.contents."/etc/terminfo/l/linux".enable = false;

  virtualisation = {
    graphics = false;
    # Keep nothing between runs.
    diskImage = null;
    forwardPorts = [
      {
        from = "host";
        host.address = "127.0.0.1";
        host.port = 8080;
        guest.port = 80;
      }
    ];
  };
}
