# Compare this library's verdicts with systemd's own.
#
# For every parser, every value in values.nix goes into a unit file of its
# own. `systemd-analyze verify` complains about a line exactly when systemd
# would ignore or refuse it, so its verdict and ours have to agree, except
# where `divergences` says why not.
{
  pkgs,
  systemdLib,
  systemd ? pkgs.systemd,
}:
let
  inherit (pkgs) lib;
  inherit (systemdLib.internal) schema;
  values = import ./values.nix;
  divergences = import ./divergences.nix { inherit lib; };

  sections = [
    "Service"
    "Unit"
    "Socket"
    "Timer"
    "Path"
    "Slice"
    "Swap"
  ];
  # One directive per parser, taken from the first section that has it.
  # [Install] is only read by systemctl, so verify says nothing about it.
  representatives = lib.foldl' (
    acc: section:
    lib.foldl' (
      acc: name:
      let
        parser = schema.sections.${section}.${name};
      in
      if acc ? ${parser} then acc else acc // { ${parser} = { inherit section name parser; }; }
    ) acc (lib.attrNames schema.sections.${section})
  ) { } sections;

  cases =
    lib.concatMap
      (
        r:
        map (
          value:
          let
            result = systemdLib.checkDirective r.section r.name value;
            first = xs: if xs == [ ] then null else lib.head xs;
            error = first result.errors;
          in
          {
            inherit (r) parser section name;
            ext = if r.section == "Unit" then "service" else lib.toLower r.section;
            inherit value;
            inherit error;
            warning = first result.warnings;
            excuse = divergences r value error;
          }
        ) values
      )
      (
        lib.attrValues (
          removeAttrs representatives [
            "removed"
            "install"
            "install:instance"
          ]
        )
      );
in
pkgs.runCommand "systemd-differential-${toString systemdLib.version}"
  {
    nativeBuildInputs = [
      pkgs.python3
      systemd
      pkgs.bubblewrap
    ];
    cases = builtins.toJSON cases;
    passAsFile = [ "cases" ];
    passthru = { inherit cases; };
  }
  ''
    export XDG_RUNTIME_DIR=$TMPDIR/run
    mkdir -p "$XDG_RUNTIME_DIR" "$out"
    source ${../lib/analyze.sh}
    export -f analyze
    python3 ${./differential.py} "$casesPath" "$TMPDIR/units" "$out/report.txt" \
      ${systemd}/example/systemd/system || { cat "$out/report.txt"; exit 1; }
    tail -n 1 "$out/report.txt"
  ''
