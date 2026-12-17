# The module every evaluation starts from. Modules define units, and `result`
# is all of them validated, or one report of everything wrong with them.
{
  checkUnit',
  checkSet,
  types,
  version,
  systemdLib,
}:
{
  lib,
  config,
  options,
  ...
}:
let
  inherit (lib)
    concatLists
    concatMap
    concatMapStrings
    mapAttrs
    mapAttrsToList
    mkOption
    optional
    optionals
    ;

  unitOptions = scope: {
    units = mkOption {
      type = types.units;
      default = { };
      example = lib.literalExpression ''
        {
          "hello.service" = {
            Unit.Description = "Say hello";
            Service.ExecStart = lib.getExe pkgs.hello;
            Install.WantedBy = "multi-user.target";
          };
        }
      '';
      description = ''
        Systemd ${scope} units, keyed by full unit name. Sections and
        directives use systemd's own names.
      '';
    };
    dropIns = mkOption {
      type = lib.types.attrsOf types.units;
      default = { };
      example = {
        "nginx.service".limits.Service.MemoryMax = "1G";
      };
      description = ''
        Drop-ins for ${scope} units, keyed by unit name and then by a name for
        the drop-in. They add to a unit defined elsewhere.
      '';
    };
  };

  # lib.modules has this too, but not for use from outside.
  dischargeProperties =
    v:
    let
      type = v._type or null;
    in
    if !lib.isAttrs v then
      [ v ]
    else if type == "merge" then
      concatMap dischargeProperties v.contents
    else if type == "if" then
      optionals v.condition (dischargeProperties v.content)
    else if type == "order" then
      dischargeProperties v.content
    else
      [ v ];

  # The files with a say in the value at `path`: the same discharging of
  # mkIf, mkMerge and mkForce that the module system does on the way down.
  filesFor =
    option: path:
    let
      discharge =
        defs:
        lib.filterOverrides (
          concatMap (
            d:
            map (value: {
              inherit (d) file;
              inherit value;
            }) (dischargeProperties d.value)
          ) defs
        );
      descend =
        defs: name:
        concatMap (
          d:
          optional (lib.isAttrs d.value && d.value ? ${name}) {
            inherit (d) file;
            value = d.value.${name};
          }
        ) (discharge defs);
    in
    lib.filter (f: f != lib.modules.unknownModule or "<unknown-file>") (
      lib.unique (
        map (d: toString d.file) (discharge (lib.foldl' descend option.definitionsWithLocations path))
      )
    );

  # One scope's units and drop-ins: { built, errors, warnings }, where each
  # problem is { unit, message, files }.
  checkScope =
    label: cfg: opts:
    let
      problemsOf =
        option: path: unit: r:
        map (p: {
          inherit unit;
          inherit (p) message;
          files = filesFor option (path ++ p.path);
        }) r.problems;
      warningsOf =
        unit: r:
        map (message: {
          inherit unit message;
          files = [ ];
        }) r.warnings;

      units = mapAttrs (checkUnit' { }) cfg.units;
      dropIns = mapAttrs (unit: mapAttrs (_: checkUnit' { dropIn = true; } unit)) cfg.dropIns;
      dropInList = concatLists (
        mapAttrsToList (
          unit:
          mapAttrsToList (
            name: result: {
              inherit unit name result;
              title = "${label unit}, drop-in ${name}";
            }
          )
        ) dropIns
      );

      unitErrors =
        concatLists (mapAttrsToList (n: r: problemsOf opts.units [ n ] (label n) r) units)
        ++ concatMap (
          d:
          problemsOf opts.dropIns [
            d.unit
            d.name
          ] d.title d.result
          ++
            optional
              (
                d.name == ""
                || lib.hasPrefix "." d.name
                || lib.any (c: lib.hasInfix c d.name) [
                  "/"
                  "\n"
                  "\r"
                ]
              )
              {
                unit = d.title;
                message = "name: cannot be used as a file name";
                files = [ ];
              }
        ) dropInList;
      set = checkSet units;
      fromSet = p: {
        unit = label p.unit;
        inherit (p) message;
        files = filesFor opts.units [ p.unit ];
      };
      finish = name: settings: r: {
        inherit name settings;
        inherit (r) text install;
      };
    in
    {
      # Comparing units only makes sense once each is valid by itself.
      errors = unitErrors ++ optionals (unitErrors == [ ]) (map fromSet set.errors);
      warnings =
        concatLists (mapAttrsToList (n: warningsOf (label n)) units)
        ++ concatMap (d: warningsOf d.title d.result) dropInList
        ++ optionals (unitErrors == [ ]) (map fromSet set.warnings);
      built = {
        units = mapAttrs (n: r: finish n cfg.units.${n} r) units;
        dropIns = mapAttrs (u: mapAttrs (n: r: finish u cfg.dropIns.${u}.${n} r)) dropIns;
      };
    };

  system = checkScope (n: n) config options;
  user = checkScope (n: "${n} (user)") config.user options.user;

  errors = system.errors ++ user.errors;
  failedAssertions = map (a: a.message) (lib.filter (a: !a.assertion) config.assertions);
  warnings = map (w: "${w.unit}: ${w.message}") (system.warnings ++ user.warnings) ++ config.warnings;

  # Name the file once when it's the same for everything in a unit.
  report =
    let
      byUnit = lib.groupBy (e: e.unit) errors;
      one =
        unit: es:
        "\n${unit}\n"
        + concatMapStrings (
          e:
          "  - ${e.message}\n"
          + lib.optionalString (e.files != [ ]) "    set in ${lib.concatStringsSep ", " e.files}\n"
        ) es;
    in
    lib.concatStrings (mapAttrsToList one byUnit)
    + lib.optionalString (failedAssertions != [ ]) (
      "\nfailed assertions\n" + concatMapStrings (m: "  - ${m}\n") failedAssertions
    );
in
{
  options = unitOptions "system" // {
    user = unitOptions "user";

    assertions = mkOption {
      type = lib.types.listOf (
        lib.types.submodule {
          options = {
            assertion = mkOption { type = lib.types.bool; };
            message = mkOption { type = lib.types.str; };
          };
        }
      );
      default = [ ];
      description = "Conditions that must hold, each with the message to fail with if it doesn't.";
    };

    warnings = mkOption {
      type = lib.types.listOf lib.types.str;
      default = [ ];
      description = "Messages to show during evaluation.";
    };

    problems = mkOption {
      type = lib.types.raw;
      readOnly = true;
      internal = true;
      description = "What `result` reports: { errors, assertions, warnings }.";
    };

    result = mkOption {
      type = lib.types.raw;
      readOnly = true;
      internal = true;
      description = "The validated units.";
    };
  };

  config = {
    _module.args.systemd = systemdLib;
    problems = {
      inherit errors warnings;
      assertions = failedAssertions;
    };
    result =
      if errors != [ ] || failedAssertions != [ ] then
        throw "systemd.nix: invalid configuration (checked against systemd ${toString version})\n${report}"
      else
        lib.foldr (w: lib.warn "systemd.nix: ${w}") (system.built // { user = user.built; }) warnings;
  };
}
