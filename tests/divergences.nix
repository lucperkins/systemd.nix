# Known, deliberate differences from `systemd-analyze verify`, as
# `directive -> value -> error | null -> null | reason`.
{ lib }:
{ parser, ... }:
value: error:
let
  strict = error != null;
  has = s: lib.hasInfix s value;
in
# --- Stricter than systemd
if strict && lib.hasPrefix "condition:" parser then
  "systemd only looks at conditions when the unit starts; see conditions.nix"
else if
  strict
  && lib.elem parser [
    "unit_deps"
    "capability_set"
    "exec_secure_bits"
    "disable_controllers"
    "image_policy"
  ]
then
  "systemd drops unknown names here without saying so"
else if strict && has ".." then
  "some parsers accept `..` in paths; we reject it everywhere"
else if
  strict
  && lib.elem parser [
    "io_limit"
    "io_device_weight"
    "io_device_latency"
  ]
then
  "systemd accepts relative device paths, which can never match a device"
else if
  strict
  && lib.elem parser [
    "exec_input"
    "exec_output"
  ]
then
  "systemd accepts `file` and friends without a path, which does nothing useful"
else if
  strict
  && lib.elem parser [
    "exec_directories"
    "root_image_options"
    "extension_images"
    "mount_images"
  ]
  && has ":"
then
  "systemd ignores stray `:` fields"
else if strict && parser == "exec" && has "$" then
  "systemd only notices a variable as executable when the unit starts"
else if strict && parser == "tags" && has "\\" then
  "systemd drops backslashes from tags"
else if strict && value == "idle" then
  "libseccomp knows idle(), which Linux removed"

# --- More lenient
else if !strict && builtins.match ".*%[A-Za-z].*" value != null then
  "depends on what the specifier expands to"
else if strict && has "%i" then
  "expands to nothing outside a template instance"
else if parser == "timer:calendar" && has "Europe/" then
  "nixpkgs' systemd looks for time zones in /etc/zoneinfo, which the sandbox lacks"
else if parser == "personality" then
  "depends on the CPU architecture"
else if
  parser == "ip_filter_bpf_progs"
  || (
    !strict
    && parser == "exec_cpu_sched_policy"
    && lib.elem value [
      "7"
      "007"
      "ext"
    ]
  )
then
  "depends on the running kernel"
else
  null
