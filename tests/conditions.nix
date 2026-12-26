# Compare our verdicts on Condition...= values with systemd's.
#
# `systemd-analyze verify` never looks at these, so evaluate each one with
# `systemd-analyze condition`, which says so when it can't make sense of a value.
# It says nothing about unknown names, such as those of architectures: to
# systemd, those are just conditions that aren't met.
{ pkgs, systemdLib }:
let
  inherit (pkgs) lib;

  versions = [
    ">=5"
    ">= 5"
    ">=5 <100"
    ">=5 < 100"
    ">="
    "6.*"
    "$=6.*"
    "!$=6.*"
    "\">= 5\" \"<100\""
    ">=5 <"
    "\"unbalanced"
  ];
  booleans = [
    "yes"
    "off"
    "1"
    "!true"
    "| ! no"
    "maybe"
    "2"
    "!"
  ];
  values = {
    ACPower = booleans;
    FirstBoot = booleans;
    CPUs = [
      "4"
      ">=4"
      ">= 4"
      "<>4"
      "==4"
      "!=4"
      "!4"
      "$=4"
      ">="
      "=>4"
      "-1"
      "four"
      "4.5"
      "4 5"
      "4294967296"
    ];
    Capability = [
      "CAP_NET_ADMIN"
      "cap_net_admin"
      "NET_ADMIN"
      "CAP_NET_ADMN"
      "12"
      "63"
      "99"
    ];
    KernelVersion = versions;
    Version =
      versions
      ++ map (v: "systemd ${v}") versions
      ++ [
        "systemd>=250"
        "glibc >=2.30"
        "kernel>=5"
      ];
    Memory = [
      "4G"
      ">=4G"
      ">= 4G"
      "<1.5T"
      "4GB"
      "4GiB"
      "1G 512M"
      "512M 1G"
      "10%"
      "infinity"
      ">="
      "$=4G"
    ];
    OSRelease = [
      "ID=nixos"
      "ID=nixos VERSION_ID>=26.05"
      "\"NAME=Some OS\""
      "ID!=debian"
      "ID$=nix*"
      "ID"
      "ID="
      "ID =nixos"
      "ID= nixos"
      "=nixos"
      "2ID=nixos"
      "\"ID=nixos"
    ];
    Firmware = [
      "uefi"
      "device-tree"
      "device-tree-compatible(x)"
      "smbios-field(board_name = \"Custom Board\")"
      "smbios-field(board_name=x)"
      "smbios-field(board_name $= x*)"
      "smbios-field(board_name)"
      "smbios-field(board_name = )"
      "smbios-field(board_name = a b)"
      "smbios-field(board_name = x"
      "smbios-field(a/b = x)"
    ];
    MemoryPressure = [
      "10%"
      "10%%"
      "10.55%"
      "10%/1min"
      "10% / 1min"
      "10%/2min"
      "10%/"
      "101%"
      "10"
      "/1min"
      ":10%"
    ];
  };

  cases = lib.concatLists (
    lib.mapAttrsToList (
      name: vs:
      map (value: {
        assignment = "Condition${name}=${value}";
        rejected = (systemdLib.checkDirective "Unit" "Condition${name}" value).errors != [ ];
      }) vs
    ) values
  );
in
pkgs.runCommand "systemd-conditions-${toString systemdLib.version}"
  {
    nativeBuildInputs = [
      pkgs.systemd
      pkgs.bubblewrap
    ];
  }
  ''
    export XDG_RUNTIME_DIR=$TMPDIR
    # The sandbox doesn't have one, and OSRelease= can't be evaluated without.
    printf 'ID=nixos\nVERSION_ID=26.05\n' > os-release
    export SYSTEMD_OS_RELEASE=$PWD/os-release
    source ${../lib/analyze.sh}

    failed=0 rejected=0
    compare() {
      local ours=$1 assignment=$2 theirs=accepted output
      output=$(analyze condition "$assignment" 2>&1) || true
      case $output in
        *"Couldn't determine result"*) theirs=rejected ;;
        *"Conditions succeeded"* | *"Conditions failed"*) ;;
        *) theirs="confused: $output" ;;
      esac
      [[ $theirs != rejected ]] || rejected=$((rejected + 1))
      if [[ $ours != "$theirs" ]]; then
        echo "$assignment: $ours by us, $theirs by systemd"
        failed=1
      fi
    }
    ${lib.concatMapStrings (
      c: "compare ${if c.rejected then "rejected" else "accepted"} ${lib.escapeShellArg c.assignment}\n"
    ) cases}
    # Make sure that we'd notice.
    [[ $rejected -gt 0 ]]
    echo "${toString (lib.length cases)} conditions compared, $rejected rejected by systemd"
    [[ $failed == 0 ]]
    touch $out
  ''
