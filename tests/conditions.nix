# Check condition-values.nix against systemd.
#
# `systemd-analyze verify` never looks at the values of conditions and asserts,
# so evaluate each one with `systemd-analyze condition`, which says so when it
# can't make sense of a value.
{ pkgs, systemdLib }:
let
  inherit (pkgs) lib;
  directives = systemdLib.schema.sections.Unit;
  # systemd can't evaluate these in the sandbox, which has neither control groups
  # nor a machine ID.
  testable =
    name: verdict: value:
    if name == "ControlGroupController" then
      lib.elem value [
        "v1"
        "v2"
      ]
    else if name == "Fraction" then
      verdict == "bad"
      || lib.elem value [
        "0%"
        "100%"
      ]
    else
      !(name == "MemoryPressure" && lib.hasPrefix "system." value);

  cases = lib.concatLists (
    lib.mapAttrsToList (
      name: values:
      lib.concatMap
        (
          kind:
          lib.concatMap
            (
              verdict:
              map (value: {
                inherit name;
                expected = if verdict == "bad" then "rejected" else "accepted";
                assignment = "${kind}${name}=${value}";
              }) (lib.filter (testable name verdict) (values.${verdict} or [ ]))
            )
            (
              lib.optionals (directives ? "${kind}${name}") [
                "good"
                "bad"
                "silent"
              ]
            )
        )
        [
          "Condition"
          "Assert"
        ]
    ) (import ./condition-values.nix)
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

    failed=0 compared=0 skipped=0
    compare() {
      local name=$1 expected=$2 assignment=$3 actual output
      # Without support in the kernel, systemd doesn't look at the value.
      if [[ $name == *Pressure ]] && ! cat /proc/pressure/{cpu,io,memory} &> /dev/null; then
        skipped=$((skipped + 1))
        return
      fi
      output=$(analyze condition "$assignment" 2>&1) || true
      case $output in
        *"Couldn't determine result"*) actual=rejected ;;
        *"Conditions succeeded"* | *"Conditions failed"*) actual=accepted ;;
        *"Asserts succeeded"* | *"Asserts failed"*) actual=accepted ;;
        *) actual="confused: $output" ;;
      esac
      compared=$((compared + 1))
      if [[ $actual != "$expected" ]]; then
        echo "$assignment: should be $expected by systemd, but is $actual"
        failed=1
      fi
    }
    ${lib.concatMapStrings (
      c: "compare ${c.name} ${c.expected} ${lib.escapeShellArg c.assignment}\n"
    ) cases}
    echo "$compared conditions and asserts compared with systemd, $skipped skipped"
    [[ $failed == 0 && $compared -gt 0 ]]
    touch $out
  ''
