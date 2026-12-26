# Sourced in builds: run systemd-analyze, which insists on a writable /run
# that the Nix sandbox doesn't provide.
analyze() {
  if mkdir -p /run/systemd 2>/dev/null && [[ -w /run/systemd ]]; then
    systemd-analyze "$@"
  else
    # The sandbox's root can be read-only to the build, so /run can't be added
    # to it. Bind what's in it into a new root instead.
    local path binds=()
    for path in /*; do
      [[ $path == /run ]] || binds+=(--dev-bind "$path" "$path")
    done
    bwrap "${binds[@]}" --tmpfs /run systemd-analyze "$@"
  fi
}
