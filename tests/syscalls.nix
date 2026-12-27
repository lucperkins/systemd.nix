# Check that the schema has every system call that systemd's filter groups name.
#
# The schema gets them from systemd's source, so ask systemd itself instead. The
# groups also have a few names that systemd then ignores; those don't count.
{ pkgs, systemdLib }:
let
  inherit (pkgs) lib;
  schema = systemdLib.internal.schema.raw;
in
pkgs.runCommand "systemd-syscalls-${toString systemdLib.version}"
  {
    nativeBuildInputs = [
      pkgs.systemd
      pkgs.bubblewrap
    ];
    syscalls = lib.concatLines schema.syscalls;
    groups = lib.concatLines schema.syscallGroups;
    passAsFile = [
      "syscalls"
      "groups"
    ];
  }
  ''
    export XDG_RUNTIME_DIR=$TMPDIR
    source ${../lib/analyze.sh}

    analyze syscall-filter > filters
    grep -oE '^@[a-z0-9-]+' filters | sort -u > systemd-groups
    grep -oE '^ +[a-z0-9_]+$' filters | tr -d ' ' | sort -u > systemd-syscalls
    sort -u "$groupsPath" > our-groups
    sort -u "$syscallsPath" > our-syscalls

    # The names in $1 that systemd warns about.
    unknown() {
      {
        printf '[Service]\nExecStart=${pkgs.coreutils}/bin/true\n'
        sed 's/^/SystemCallFilter=/' "$1"
      } > test.service
      analyze verify --man=no ./test.service 2>&1 \
        | sed -nE 's/.*System call (\S+) is not known, ignoring.*/\1/p' | sort -u
    }

    # Make sure that systemd's complaints are recognized.
    echo bogus_call > bogus
    [[ $(unknown bogus) == bogus_call ]]

    wc -l systemd-groups systemd-syscalls our-syscalls
    failed=0
    report() {
      if [[ -s $2 ]]; then
        echo "$1:" $(cat "$2")
        failed=1
      fi
    }
    [[ -s systemd-groups && -s systemd-syscalls ]]
    comm -3 systemd-groups our-groups > groups-differ
    report "groups that only systemd or only the schema has" groups-differ
    comm -23 systemd-syscalls our-syscalls > absent
    unknown absent > ignored
    comm -23 absent ignored > missing
    report "in systemd's groups, but not in the schema" missing
    [[ $failed == 0 ]]
    touch $out
  ''
