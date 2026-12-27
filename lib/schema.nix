# Load a generated schema and resolve directives to validators.
{ lib }:
version:
let
  str = import ./strings.nix { inherit lib; };
  g = import ./grammar.nix { inherit lib version; };
  inherit (builtins)
    attrNames
    concatLists
    elem
    filter
    fromJSON
    listToAttrs
    map
    mapAttrs
    pathExists
    readFile
    ;

  versions = map (f: fromJSON (builtins.head (builtins.match "systemd-([0-9]+)[.]json" f))) (
    filter (str.matches "systemd-[0-9]+[.]json") (attrNames (builtins.readDir ../schema))
  );
  load = v: fromJSON (readFile (../schema + "/systemd-${toString v}.json"));
  directivesOf =
    raw:
    mapAttrs (
      _: s: builtins.foldl' (a: group: a // raw.groups.${group}) { } s.include // s.directives
    ) raw.sections;

  raw =
    if pathExists (../schema + "/systemd-${toString version}.json") then
      load version
    else
      throw "systemd.nix: no schema for systemd ${toString version}; supported versions are ${str.oneOf (map toString versions)}";

  parsers = import ./parsers.nix {
    schema = raw;
    inherit lib g;
  };

  # A few parsers behave differently depending on the directive's name.
  parserKey =
    name: parser:
    if parser == "timer" then
      (if name == "OnCalendar" then "timer:calendar" else "timer:span")
    else if parser == "socket_listen" then
      (
        if name == "ListenNetlink" then
          "socket_listen:netlink"
        else if name == "ListenSpecial" then
          "socket_listen:special"
        else if
          elem name [
            "ListenStream"
            "ListenDatagram"
            "ListenSequentialPacket"
          ]
        then
          "socket_listen:address"
        else
          "socket_listen:path"
      )
    else if parser == "memory_limit" then
      (if str.matches ".*(Min|Low|SwapMax)" name then "memory_limit:zero" else "memory_limit")
    else if lib.hasPrefix "rlimit:" parser then
      (
        if name == "LimitCPU" then
          "rlimit:time"
        else if name == "LimitRTTIME" then
          "rlimit:usec"
        else if name == "LimitNICE" then
          "rlimit:nice"
        else if
          elem name [
            "LimitFSIZE"
            "LimitDATA"
            "LimitSTACK"
            "LimitCORE"
            "LimitRSS"
            "LimitAS"
            "LimitMEMLOCK"
            "LimitMSGQUEUE"
          ]
        then
          "rlimit:size"
        else
          "rlimit:number"
      )
    else if parser == "unit_condition_string" then
      "condition:${lib.removePrefix "Assert" (lib.removePrefix "Condition" name)}"
    else if parser == "namespace_flags" && name == "DelegateNamespaces" then
      "namespace_flags:delegate"
    else if name == "DefaultInstance" then
      "install:instance"
    else
      parser;

  sections = mapAttrs (_: mapAttrs parserKey) (directivesOf raw);
in
{
  inherit
    version
    versions
    sections
    parsers
    raw
    ;

  # First supported version that has `section.name`, or null. Error path only.
  introducedIn =
    section: name:
    let
      having = filter (v: v > version && (directivesOf (load v)).${section} or { } ? ${name}) versions;
    in
    if having == [ ] then null else lib.foldl' lib.min (lib.head having) having;

  # Parser keys with no validator; must be empty (see tests).
  missing = attrNames (
    builtins.removeAttrs (listToAttrs (
      map (p: {
        name = p;
        value = null;
      }) (concatLists (map builtins.attrValues (builtins.attrValues sections)))
    )) (attrNames parsers)
  );

  # Parser keys whose values are not fully checked, with the reason.
  unchecked = mapAttrs (_: p: p.unchecked) (
    builtins.removeAttrs parsers (filter (n: parsers.${n}.unchecked == null) (attrNames parsers))
  );
}
