# Module system types. Errors point at the file that set the bad value, and
# mkForce, mkDefault, mkIf and mkMerge all work per directive.
{
  lib,
  checkDirective,
  sections,
  parsers,
  # Throw on the first bad value. ./modules.nix turns this off, because it
  # checks whole units afterwards and reports everything at once.
  strict ? true,
}:
let
  inherit (lib) types;

  # The last two path components say which directive this is.
  directive = lib.mkOptionType {
    name = "systemdDirective";
    description = "value of a systemd directive";
    descriptionClass = "noun";
    check = _: true;
    merge =
      loc: defs:
      let
        name = lib.last loc;
        section = lib.last (lib.init loc);
        parser = sections.${section}.${name} or null;
        checkDef =
          def:
          let
            r = checkDirective section name def.value;
          in
          if !strict || r.errors == [ ] then
            def
          else
            throw ''
              systemd.nix: invalid `${lib.showOption loc}`, defined in ${toString def.file}:
              ${lib.concatMapStrings (e: "  - [${section}] ${name}=: ${e}\n") r.errors}'';
        # null means "unset", so it yields to any other definition.
        checked = lib.filter (d: d.value != null) (map checkDef defs);
        values = map (d: d.value) checked;
      in
      if checked == [ ] then
        null
      else if lib.length checked == 1 then
        lib.head values
      else if parser == "environ" && lib.all (v: lib.isAttrs v && !(v ? outPath)) values then
        (types.attrsOf types.raw).merge loc checked
      else if parser != null && parsers.${parser}.list then
        lib.concatMap lib.toList values
      else
        lib.mergeEqualOption loc checked;
  };
in
{
  # One unit's settings: { Unit = { ... }; Service = { ... }; ... }
  settings = types.attrsOf (types.attrsOf directive);

  # { "name.service" = settings; }
  units = types.attrsOf (types.attrsOf (types.attrsOf directive));
}
