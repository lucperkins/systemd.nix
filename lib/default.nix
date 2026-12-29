# The public library. See README.md for a tour.
{
  lib,
  # systemd version to validate against. Without one, buildUnits goes by the
  # systemd it's given, and everything else by the newest version.
  version ? null,
}@args:
let
  version = if args.version or null == null then newestVersion else args.version;
  newestVersion = lib.foldl' lib.max 0 (loadSchema null).versions;
  str = import ./strings.nix { inherit lib; };
  g = import ./grammar.nix { inherit lib version; };
  loadSchema = import ./schema.nix { inherit lib; };
  rules = import ./rules.nix { inherit lib; };
  schema = loadSchema version;

  inherit (builtins)
    attrNames
    elem
    isAttrs
    isBool
    isFloat
    isInt
    isList
    isPath
    isString
    typeOf
    ;
  inherit (lib)
    concatLists
    concatMap
    concatMapStrings
    concatStringsSep
    filter
    hasPrefix
    mapAttrsToList
    optional
    optionals
    replaceStrings
    ;

  # --- Escaping -------------------------------------------------------------

  # A string that survives specifier expansion unchanged.
  escapeSpecifiers = replaceStrings [ "%" ] [ "%%" ];

  quote =
    s: "\"${replaceStrings [ "\\" "\"" "\n" "\t" "\r" ] [ "\\\\" "\\\"" "\\n" "\\t" "\\r" ] s}\"";
  # Quote only where needed, to keep generated units readable.
  quoteIfNeeded = s: if str.matches "[]A-Za-z0-9_/.,:=@%$+{}[-]+" s then s else quote s;

  # Names systemd uses for mount, automount and swap units: systemd-escape -p
  escapePath =
    path:
    let
      parts = filter (p: p != "" && p != ".") (lib.splitString "/" path);
      escapeChar =
        c:
        if str.matches "[A-Za-z0-9:_.]" c then
          c
        else if str.matches "[ -~]" c then
          "\\x" + lib.fixedWidthString 2 "0" (lib.toLower (lib.toHexString (lib.strings.charToInt c)))
        else
          throw "systemd.nix: escapePath: non-ASCII paths are not supported: ${path}";
      escaped = concatStringsSep "-" (
        map (lib.concatMapStrings escapeChar) (map lib.stringToCharacters parts)
      );
    in
    if elem ".." parts then
      throw "systemd.nix: escapePath: path must not contain `..`: ${path}"
    else if parts == [ ] then
      "-"
    else if hasPrefix "." escaped then
      "\\x2e" + lib.removePrefix "." escaped
    else
      escaped;

  # Build a command line from an argument vector, so nothing in an argument
  # is ever interpreted by systemd.
  exec =
    arg:
    let
      a = if isList arg then { argv = arg; } else arg;
      flags = lib.concatStrings (
        optional (a.ignoreFailure or false) "-"
        ++ optional (a.fullPrivileges or false) "+"
        ++ optional (a.keepUser or false) "!"
      );
      known = [
        "argv"
        "ignoreFailure"
        "fullPrivileges"
        "keepUser"
        "expandVariables"
      ];
      unknown = filter (n: !elem n known) (attrNames a);
      toArg = v: if isPath v then "${v}" else toString v;
      vars = if a.expandVariables or false then lib.id else replaceStrings [ "$" ] [ "$$" ];
      argument = v: quoteIfNeeded (vars (escapeSpecifiers (toArg v)));
    in
    if unknown != [ ] then
      throw "systemd.nix: exec: unknown attribute `${lib.head unknown}`; expected ${str.oneOf known}"
    else if a.argv or [ ] == [ ] then
      throw "systemd.nix: exec: argv must not be empty"
    else
      flags
      + concatStringsSep " " (
        [ (quoteIfNeeded (escapeSpecifiers (toArg (lib.head a.argv)))) ] ++ map argument (lib.tail a.argv)
      );

  # The path of a shell script, for ExecStart= and its relatives. Takes what
  # writeShellApplication takes, so it's checked with shellcheck, and adds the
  # everyday tools that NixOS puts on the PATH of its own services.
  script =
    {
      pkgs,
      runtimeInputs ? [ ],
      ...
    }@scriptArgs:
    lib.getExe (
      pkgs.writeShellApplication (
        removeAttrs scriptArgs [ "pkgs" ]
        // {
          runtimeInputs = runtimeInputs ++ [
            pkgs.coreutils
            pkgs.findutils
            pkgs.gnugrep
            pkgs.gnused
          ];
        }
      )
    );

  # --- Values ---------------------------------------------------------------

  ok = v: {
    value = v;
    error = null;
  };
  bad = e: {
    value = null;
    error = e;
  };

  encodeScalar =
    v:
    if isString v then
      ok v
    else if isBool v then
      ok (lib.boolToYesNo v)
    else if isInt v then
      ok (toString v)
    else if isFloat v then
      ok (lib.strings.floatToString v)
    else if isPath v || (isAttrs v && v ? outPath) then
      ok "${v}"
    else
      bad "cannot represent a Nix ${if isAttrs v then "attribute set" else typeOf v} here";

  # A directive's Nix value as a list of assignments.
  encode =
    parser: v:
    if isAttrs v && !(v ? outPath) && parser == "environ" then
      mapAttrsToList (
        n: x:
        let
          e = encodeScalar x;
        in
        if e.error != null then
          bad "`${n}`: ${e.error}"
        else
          ok (quoteIfNeeded (escapeSpecifiers "${n}=${e.value}"))
      ) (lib.filterAttrs (_: x: x != null) v)
    else if isList v then
      (if v == [ ] then [ (ok "") ] else map encodeScalar v)
    else
      [ (encodeScalar v) ];

  # Stand-ins for specifiers whose value is only known at run time.
  absoluteSpecifiers = lib.stringToCharacters "CdDEfhISLtTVyY";
  substitute =
    mode: s:
    concatMapStrings (
      t:
      if isString t then
        t
      else
        let
          c = lib.head t;
        in
        if c == "%" then
          "%"
        else if mode == "path" && elem c absoluteSpecifiers then
          "/x"
        else
          "x"
    ) (builtins.split "%(.)" s);
  specifiersIn = s: filter (c: c != "%") (map lib.head (filter isList (builtins.split "%(.)" s)));

  # Validate one assignment, already reduced to a single line.
  checkAssignment =
    p: s:
    let
      specifiers = if p.specifiers == null then [ ] else specifiersIn s;
      unknown = filter (c: !lib.hasInfix c schema.raw.specifiers) specifiers;
      warning = p.warn s;
      error =
        if s == "" then
          (if p.empty then null else "must not be empty")
        else if unknown != [ ] then
          "`%${lib.head unknown}` is not a specifier; write `%%` for a literal percent sign"
        else if p.specifiers == null then
          p.check s
        else if p.specifiers == "any" then
          (if specifiers == [ ] then p.check (substitute "any" s) else null)
        else
          p.check (substitute p.specifiers s);
    in
    {
      errors = optional (error != null) error;
      warnings = optional (warning != null) warning;
    };

  # systemd ignores these, but they still must not break out of their line.
  isExtension = hasPrefix "X-";
  extensionNameError =
    n:
    if
      lib.any (c: lib.hasInfix c n) [
        "\n"
        "\r"
        "\\"
        "["
        "]"
        "="
      ]
    then
      "name contains a line break or one of `[ ] = \\`"
    else
      null;

  unknownDirective =
    section: name:
    let
      here = attrNames schema.sections.${section};
      elsewhere = filter (s: schema.sections.${s} ? ${name}) (attrNames schema.sections);
      introduced = schema.introducedIn section name;
    in
    if introduced != null then
      "needs systemd ${toString introduced} or later (validating against ${toString version})"
    else if elsewhere != [ ] then
      "belongs in ${
        concatStringsSep " or " (
          map (s: "[${s}]") (if elem "Unit" elsewhere then [ "Unit" ] else elsewhere)
        )
      }, not [${section}]"
    else
      "unknown directive${
        let
          c = str.closest here name;
        in
        if c == null then "" else "; did you mean `${c}=`?"
      }";

  show = v: if lib.stringLength v > 80 then "${lib.substring 0 77 v}..." else v;

  # Validate one directive: { lines, errors, warnings }, messages unprefixed.
  checkDirective =
    section: name: v:
    if v == null then
      {
        lines = [ ];
        errors = [ ];
        warnings = [ ];
      }
    else
      let
        extension = isExtension section || isExtension name;
        parser = if extension then null else schema.sections.${section}.${name} or null;
        encoded = map (
          e:
          if e.error != null then
            e
          else
            let
              l = str.logicalLine e.value;
            in
            if l.error == null then ok l.value else bad "`${show e.value}`: ${l.error}"
        ) (encode parser v);
        failed =
          optional (extension && extensionNameError name != null) (extensionNameError name)
          ++ concatMap (e: optional (e.error != null) e.error) encoded;
        lines = map (e: e.value) encoded;
        p = schema.parsers.${parser};
        results = map (s: checkAssignment p s // { inherit s; }) lines;
        prefix = s: m: if s == "" then m else "`${show s}`: ${m}";
      in
      {
        lines = if failed == [ ] then lines else [ ];
        errors =
          if !extension && parser == null then
            [ (unknownDirective section name) ]
          else if failed != [ ] then
            failed
          else if extension then
            [ ]
          else
            optional (!p.list && parser != "removed" && lib.length lines > 1)
              "takes a single value, but got a list of ${toString (lib.length lines)} (systemd would use only the last)"
            ++ concatMap (r: map (prefix r.s) r.errors) results;
        warnings =
          if parser == null || failed != [ ] then [ ] else concatMap (r: map (prefix r.s) r.warnings) results;
      };

  # --- Units ----------------------------------------------------------------

  typeSections = {
    service = [ "Service" ];
    socket = [ "Socket" ];
    timer = [ "Timer" ];
    path = [ "Path" ];
    mount = [ "Mount" ];
    automount = [ "Automount" ];
    swap = [ "Swap" ];
    slice = [ "Slice" ];
    target = [ ];
  };

  sectionsFor = type: [ "Unit" ] ++ typeSections.${type} ++ [ "Install" ];

  # Validate a whole unit without throwing.
  checkUnit' =
    {
      dropIn ? false,
    }:
    name: settings:
    let
      parsed = g.parseUnitName name;
      type = if parsed == null then null else parsed.type;
      supported = type != null && typeSections ? ${type};
      allowed = sectionsFor type;
      given = attrNames settings;
      valid = filter (
        s: (elem s allowed || isExtension s && extensionNameError s == null) && isAttrs settings.${s}
      ) given;

      checked = lib.genAttrs valid (s: lib.mapAttrs (checkDirective s) settings.${s});
      collect =
        what:
        concatLists (
          mapAttrsToList (
            s: ds:
            concatLists (
              mapAttrsToList (
                d: r:
                map (m: {
                  path = [
                    s
                    d
                  ];
                  message = "[${s}] ${d}=: ${m}";
                }) r.${what}
              ) ds
            )
          ) checked
        );
      whole = map (message: {
        path = [ ];
        inherit message;
      });
      messages = map (p: p.message);

      sectionErrors = concatMap (
        s:
        map
          (message: {
            path = [ s ];
            inherit message;
          })
          (
            if isExtension s && extensionNameError s != null then
              [ "[${s}]: ${extensionNameError s}" ]
            else if elem s valid then
              [ ]
            else if elem s allowed || isExtension s then
              [ "[${s}] must be an attribute set of directives" ]
            else if elem s (concatLists (lib.attrValues typeSections)) then
              [ "[${s}] is not allowed in a ${type} unit" ]
            else
              [ "[${s}] is not a section of a ${type} unit${str.didYouMean allowed s}" ]
          )
      ) given;

      # Everything assigned since the last reset.
      get =
        s: d:
        let
          lines = checked.${s}.${d}.lines or [ ];
        in
        lib.foldl' (acc: l: if l == "" then [ ] else acc ++ [ l ]) [ ] lines;
      crossChecks = rules {
        inherit
          name
          type
          get
          escapePath
          ;
      };

      directiveErrors = sectionErrors ++ collect "errors";
      renderSection =
        s:
        let
          ls = concatLists (mapAttrsToList (d: r: map (l: "${d}=${l}\n") r.lines) checked.${s});
        in
        optional (ls != [ ]) "[${s}]\n${lib.concatStrings ls}";
    in
    if !supported then
      rec {
        errors = [
          "name: ${
            if parsed == null then
              toString (g.unitName name)
            else
              "${type} units cannot be configured through unit files"
          }"
        ];
        problems = whole errors;
        warnings = [ ];
        text = null;
      }
    else
      rec {
        # `path` says which directive a problem is about, so that modules can
        # say which file set it.
        #
        # Cross-directive rules would only add noise on top of broken values.
        problems =
          directiveErrors ++ optionals (!dropIn && directiveErrors == [ ]) (whole crossChecks.errors);
        errors = messages problems;
        warnings =
          messages (collect "warnings") ++ optionals (!dropIn && directiveErrors == [ ]) crossChecks.warnings;
        text = concatStringsSep "\n" (
          concatMap renderSection (filter (s: elem s valid) allowed ++ filter isExtension valid)
        );
        inherit get;
        install = lib.genAttrs [ "WantedBy" "RequiredBy" "UpheldBy" "Alias" "Also" ] (
          d: concatMap str.words (get "Install" d)
        );
      };

  report =
    name: errors:
    "systemd.nix: ${name} is not valid (checked against systemd ${toString version}):\n"
    + concatMapStrings (e: "  - ${e}\n") errors;

  mk =
    args: name: settings:
    let
      r = checkUnit' args name settings;
      warned = lib.foldr (w: lib.warn "systemd.nix: ${name}: ${w}");
    in
    if r.errors != [ ] then
      throw (report name r.errors)
    else
      warned {
        inherit name settings;
        inherit (r) text install;
      } r.warnings;

  mkTypes =
    strict:
    import ./types.nix {
      inherit lib checkDirective strict;
      inherit (schema) sections parsers;
    };

  unitsModule = import ./modules.nix {
    inherit checkUnit' version;
    types = mkTypes false;
    checkSet = import ./set.nix { inherit lib; };
    systemdLib = public;
  };

  # Evaluate modules and return { config, options, units, dropIns, user }, or
  # throw one report covering every unit.
  evalUnits =
    {
      modules,
      specialArgs ? { },
    }:
    let
      eval = lib.evalModules {
        inherit specialArgs;
        modules = [ unitsModule ] ++ modules;
      };
    in
    {
      inherit (eval) config options;
      inherit (eval.config.result) units dropIns user;
    };

  public = {
    inherit
      version
      escapePath
      escapeSpecifiers
      exec
      script
      checkDirective
      ;
    supportedVersions = schema.versions;

    # The same library, validating against another systemd.
    forVersion =
      v:
      import ./. {
        inherit lib;
        version = v;
      };
    # ...taking the version from a systemd package.
    forSystemd =
      systemd:
      import ./. {
        inherit lib;
        version = lib.toInt (lib.versions.major systemd.version);
      };

    # Everything wrong with a unit, as data: { errors, warnings, text, install }.
    checkUnit = name: settings: removeAttrs (checkUnit' { } name settings) [ "get" ];
    checkDropIn = name: settings: removeAttrs (checkUnit' { dropIn = true; } name settings) [ "get" ];

    # A validated unit: { name, text, settings, install }. Throws a report
    # listing every problem when there are any.
    mkUnit = mk { };
    # Same, for settings layered over an existing unit: each directive is
    # checked, but the unit need not be complete.
    mkDropIn = mk { dropIn = true; };

    # What the schema knows: directive -> parser, and which parsers' values are
    # accepted without full validation (with the reason).
    schema = {
      inherit (schema) sections unchecked;
    };

    # Option types for your own modules. These throw on the first bad value.
    types = mkTypes true;

    # A module declaring `units`, `dropIns`, `user`, `assertions` and `warnings`,
    # and checking them together.
    module = unitsModule;
    inherit evalUnits;

    # A package of the units that `modules` define.
    buildUnits =
      {
        pkgs,
        modules,
        specialArgs ? { },
        systemd ? pkgs.systemd,
        # Run `systemd-analyze verify` on the result. Needs a Linux builder.
        verify ? true,
        name ? "systemd-units",
      }:
      let
        self =
          if args.version or null == null then
            import ./. {
              inherit lib;
              version = lib.toInt (lib.versions.major systemd.version);
            }
          else
            { inherit evalUnits; };
        evaluated = self.evalUnits {
          inherit specialArgs;
          modules = [ { _module.args.pkgs = lib.mkDefault pkgs; } ] ++ modules;
        };
      in
      import ./build.nix { inherit lib; } {
        inherit
          pkgs
          systemd
          verify
          name
          ;
        inherit (evaluated) units dropIns user;
        passthru = evaluated;
      };

    # For tests.
    internal = {
      inherit schema report;
      buildTree = import ./build.nix { inherit lib; };
    };
  };
in
public
