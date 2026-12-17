# Write validated units to a store path, then have the real systemd verify
# them at build time.
{ lib }:
{
  pkgs,
  units,
  dropIns,
  user,
  systemd,
  verify,
  name,
  passthru ? { },
}:
let
  isTemplate = lib.hasInfix "@.";

  filesOf =
    { units, dropIns, ... }:
    lib.mapAttrs (_: u: u.text) units
    // lib.concatMapAttrs (
      unit: lib.mapAttrs' (n: u: lib.nameValuePair "${unit}.d/${n}.conf" u.text)
    ) dropIns;

  # What `systemctl enable` would do, since the store is read-only.
  linksOf =
    { units, ... }:
    lib.concatLists (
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
      ) units
    );

  scopes = lib.filterAttrs (_: s: s.units != { } || s.dropIns != { }) {
    system = { inherit units dropIns; };
    inherit user;
  };
  perScope = f: lib.concatLists (lib.mapAttrsToList f scopes);
  toVerify = lib.mapAttrs (_: s: lib.filter (n: !isTemplate n) (lib.attrNames s.units)) scopes;
in
pkgs.runCommand name
  {
    __structuredAttrs = true;
    preferLocalBuild = true;
    files = perScope (
      scope: s: lib.mapAttrsToList (path: text: "lib/systemd/${scope}/${path}\n${text}") (filesOf s)
    );
    links = perScope (scope: s: map (l: "lib/systemd/${scope}/${l.path}\n${l.to}") (linksOf s));
    verifySystem = toVerify.system or [ ];
    verifyUser = toVerify.user or [ ];
    nativeBuildInputs = lib.optionals verify [
      systemd
      pkgs.bubblewrap
    ];
    inherit passthru;
  }
  (
    ''
      mkdir -p "$out"
      for entry in "''${files[@]}"; do
        path=$out/''${entry%%$'\n'*}
        mkdir -p "$(dirname -- "$path")"
        printf '%s' "''${entry#*$'\n'}" > "$path"
      done
      for entry in "''${links[@]}"; do
        path=$out/''${entry%%$'\n'*}
        mkdir -p "$(dirname -- "$path")"
        ln -s -- "''${entry#*$'\n'}" "$path"
      done
    ''
    + lib.optionalString verify ''
      source ${./analyze.sh}
      export XDG_RUNTIME_DIR=$TMPDIR SYSTEMD_LOG_LEVEL=warning

      check() {
        local scope=$1 units=$out/lib/systemd/$1 status=0 log remaining="" line
        shift
        log=$(cd "$units" && SYSTEMD_UNIT_PATH=$units:${systemd}/example/systemd/$scope \
          analyze verify "--$scope" --man=no --generators=no --recursive-errors=no \
          -- "''${@/#/./}" 2>&1) || status=$?
        # Emulated x86_64 on Apple Silicon lacks faccessat2(), so systemd calls
        # every executable invalid there. Drop that message when it's untrue.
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
          echo "systemd-analyze verify rejected the generated $scope units:" >&2
          echo "$log" >&2
          exit 1
        fi
      }
      if (( ''${#verifySystem[@]} )); then check system "''${verifySystem[@]}"; fi
      if (( ''${#verifyUser[@]} )); then check user "''${verifyUser[@]}"; fi
    ''
  )
