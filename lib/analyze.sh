# Sourced in builds: run systemd-analyze, which insists on a writable /run
# that the Nix sandbox doesn't provide.
analyze() {
  if mkdir -p /run/systemd 2>/dev/null && [[ -w /run/systemd ]]; then
    systemd-analyze "$@"
  else
    bwrap --dev-bind / / --tmpfs /run systemd-analyze "$@"
  fi
}
