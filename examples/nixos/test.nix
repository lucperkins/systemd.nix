# Boot the configuration and check that everything in it runs.
{ pkgs, module }:
pkgs.testers.runNixOSTest {
  name = "example-nixos";
  nodes.machine.imports = [
    module
    ./configuration.nix
  ];
  testScript = ''
    machine.wait_for_unit("nginx.service")
    machine.wait_for_unit("status.timer")
    machine.wait_until_succeeds("curl --fail --silent localhost | grep nginx.service")

    # The timer keeps updating it.
    before = machine.succeed("curl --fail --silent localhost | head -n 1")
    machine.wait_until_succeeds(f"test \"$(curl --fail --silent localhost | head -n 1)\" != '{before.strip()}'")

    # The drop-in applies to the running nginx.
    machine.succeed("systemctl show nginx --property=MemoryMax | grep -x MemoryMax=268435456")
    machine.succeed("systemctl show nginx --property=TasksMax | grep -x TasksMax=64")
    machine.fail("journalctl --boot | grep -E '(status|nginx).*(Unknown key|Failed to parse)'")
  '';
}
