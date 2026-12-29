# buildUnits produces the layout systemd expects, and systemd accepts it.
{
  lib,
  pkgs,
  systemdLib,
}:
let
  hello = lib.getExe pkgs.hello;
  script = systemdLib.script {
    inherit pkgs;
    name = "script";
    runtimeInputs = [ pkgs.hello ];
    text = ''
      hello --greeting "$1" | sed s/100/99/ | grep 99 | cat
      find /dev/null
    '';
  };
  # Shellcheck wants the variable quoted. The failure is in building the script
  # itself, which `script` only returns the path of.
  sloppy = systemdLib.script {
    pkgs = pkgs // {
      writeShellApplication = args: pkgs.testers.testBuildFailure (pkgs.writeShellApplication args);
    };
    name = "sloppy";
    text = "echo $1";
  };
  tree = systemdLib.buildUnits {
    inherit pkgs;
    modules = [
      {
        units = {
          "hello.service" = {
            Unit.Description = "Say hello";
            Service = {
              Type = "oneshot";
              ExecStart = systemdLib.exec [
                hello
                "--greeting"
                "100% \"legit\" $HOME"
              ];
              DynamicUser = true;
            };
            Install = {
              WantedBy = [ "multi-user.target" ];
              Alias = "hi.service";
            };
          };
          "hello.timer" = {
            Timer.OnCalendar = "daily";
            Install.WantedBy = "timers.target";
          };
          "data-my\\x2ddisk.mount".Mount = {
            What = "/dev/disk/by-label/data";
            Where = "/data/my-disk";
          };
          "script.service".Service = {
            Type = "oneshot";
            ExecStart = systemdLib.exec [
              script
              "100% $HOME"
            ];
          };
          "worker@.service".Service.ExecStart = "${hello} --greeting %i";
        };
        dropIns."hello.service".limits.Service.MemoryMax = "1G";
      }
      { user.units."agent.service".Service.ExecStart = hello; }
    ];
  };
  # Passes our checks, but the executable doesn't exist.
  broken = pkgs.testers.testBuildFailure (
    systemdLib.buildUnits {
      inherit pkgs;
      modules = [ { units."broken.service".Service.ExecStart = "/no/such/binary"; } ];
    }
  );
in
pkgs.runCommand "build-tests" { } ''
  test -f ${tree}/lib/systemd/user/agent.service
  cd ${tree}/lib/systemd/system
  diff <(find . ! -type d | sort) - <<'EOF'
  ./data-my\x2ddisk.mount
  ./hello.service
  ./hello.service.d/limits.conf
  ./hello.timer
  ./hi.service
  ./multi-user.target.wants/hello.service
  ./script.service
  ./timers.target.wants/hello.timer
  ./worker@.service
  EOF
  test -f multi-user.target.wants/hello.service
  # Its tools are there even with nothing on the PATH, as under systemd.
  diff <(PATH= ${script} 100) - <<'EOF'
  99
  /dev/null
  EOF
  grep -q SC2086 ${dirOf (dirOf sloppy)}/testBuildFailure.log
  grep -q 'not executable' ${broken}/testBuildFailure.log
  touch $out
''
