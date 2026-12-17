# Write validated units to a store path, then have the real systemd verify
# them at build time.
{ lib, mk }:
{
  pkgs,
  # { "name.service" = { Unit = ...; Service = ...; }; }
  units ? { },
  # { "name.service" = { "dropin-name" = { Service = ...; }; }; }
  dropIns ? { },
  # "system" or "user"
  scope ? "system",
  # Run `systemd-analyze verify` on the result. Needs a Linux builder.
  verify ? true,
  systemd ? pkgs.systemd,
  name ? "systemd-units",
}:
let
  built = lib.mapAttrs (mk { }) units;
  builtDropIns = lib.mapAttrs (unit: lib.mapAttrs (_: mk { dropIn = true; } unit)) dropIns;

  files =
    lib.mapAttrs' (n: u: lib.nameValuePair n u.text) built
    // lib.concatMapAttrs (
      unit: lib.mapAttrs' (n: u: lib.nameValuePair "${unit}.d/${n}.conf" u.text)
    ) builtDropIns;

  # What `systemctl enable` would do, since the store is read-only.
  isTemplate = lib.hasInfix "@.";
  links = lib.concatLists (
    lib.mapAttrsToList (
      n: u:
      let
        wanted =
          dir: by:
          map (target: {
            path = "${target}.${dir}/${n}";
            to = "../${n}";
          }) by;
        unresolved = lib.hasInfix "%";
      in
      lib.filter (l: !unresolved l.path) (
        lib.optionals (!isTemplate n) (
          wanted "wants" u.install.WantedBy
          ++ wanted "requires" u.install.RequiredBy
          ++ wanted "upholds" u.install.UpheldBy
        )
        ++ map (alias: {
          path = alias;
          to = n;
        }) u.install.Alias
      )
    ) built
  );

  dir = "lib/systemd/${scope}";
in
pkgs.runCommand name
  {
    __structuredAttrs = true;
    preferLocalBuild = true;
    files = lib.attrValues (lib.mapAttrs (path: text: "${path}\n${text}") files);
    links = map (l: "${l.path}\n${l.to}") links;
    toVerify = lib.filter (n: !isTemplate n) (lib.attrNames units);
    nativeBuildInputs = lib.optionals verify [
      systemd
      pkgs.bubblewrap
    ];
    passthru = {
      units = built;
      dropIns = builtDropIns;
    };
  }
  (
    ''
      units=$out/${dir}
      mkdir -p "$units"
      for entry in "''${files[@]}"; do
        path=$units/''${entry%%$'\n'*}
        mkdir -p "$(dirname -- "$path")"
        printf '%s' "''${entry#*$'\n'}" > "$path"
      done
      for entry in "''${links[@]}"; do
        path=$units/''${entry%%$'\n'*}
        mkdir -p "$(dirname -- "$path")"
        ln -s -- "''${entry#*$'\n'}" "$path"
      done
    ''
    + lib.optionalString verify ''
      if (( ''${#toVerify[@]} )); then
        source ${./analyze.sh}
        export SYSTEMD_UNIT_PATH=$units:${systemd}/example/systemd/${scope}
        export XDG_RUNTIME_DIR=$TMPDIR SYSTEMD_LOG_LEVEL=warning
        status=0
        log=$(cd "$units" && analyze verify --${scope} --man=no --generators=no \
          --recursive-errors=no -- "''${toVerify[@]/#/./}" 2>&1) || status=$?
        # Emulated x86_64 on Apple Silicon lacks faccessat2(), so systemd calls
      # every executable invalid there. Drop that message when it's untrue.
      remaining=""
      while IFS= read -r line; do
        if [[ $line =~ ^[^:]+:\ Command\ (.*)\ is\ not\ executable:\ Invalid\ argument$ && -x ''${BASH_REMATCH[1]} ]]; then
          status=0
        elif [[ -n $line ]]; then
          remaining+=$line$'\n'
        fi
      done <<< "$log"
      # It exits 0 for settings it ignored, so anything it says about our
      # files is a failure.
      if (( status )) || grep -qF -e "$units" -e "not executable" <<< "$remaining"; then
        echo "systemd-analyze verify rejected the generated units:" >&2
          echo "$log" >&2
          exit 1
        fi
      fi
    ''
  )
