# Checks that need to see every unit of a system at once.
{ lib }:
# { unit name -> result of checkUnit }, all of them free of errors
units:
let
  inherit (lib)
    attrNames
    concatMap
    concatStringsSep
    elem
    filter
    filterAttrs
    hasInfix
    optional
    unique
    ;
  words = s: filter (w: w != "") (lib.splitString " " s);
  names = attrNames units;
  get =
    unit: section: directive:
    units.${unit}.get section directive;
  getWords =
    unit: section: directive:
    concatMap words (get unit section directive);
  last = default: xs: if xs == [ ] then default else lib.last xs;
  isTrue =
    v:
    elem (lib.toLower v) [
      "1"
      "yes"
      "y"
      "true"
      "t"
      "on"
    ];
  withoutSuffix = n: lib.head (builtins.match "(.*)[.][a-z]+" n);
  ofType = t: filter (lib.hasSuffix ".${t}") names;

  aliases = concatMap (unit: map (alias: { inherit unit alias; }) units.${unit}.install.Alias) names;
  # a@b.service is provided by a@.service.
  provided =
    n:
    units ? ${n}
    || lib.any (a: a.alias == n) aliases
    || (
      let
        m = builtins.match "([^@]+)@.*([.][a-z]+)" n;
      in
      m != null && units ? "${lib.head m}@${lib.last m}"
    );

  aliasErrors = concatMap (
    a:
    let
      others = filter (b: b.alias == a.alias && b.unit != a.unit) aliases;
    in
    map
      (message: {
        inherit (a) unit;
        inherit message;
      })
      (
        optional (
          units ? ${a.alias} && a.alias != a.unit
        ) "[Install] Alias=${a.alias} is also the name of a unit"
        ++
          optional (others != [ ])
            "[Install] Alias=${a.alias} is also claimed by ${concatStringsSep ", " (map (o: o.unit) others)}"
      )
  ) aliases;

  # What each timer, socket and path unit starts.
  triggers =
    map (unit: {
      inherit unit;
      target = last "${withoutSuffix unit}.service" (get unit "Timer" "Unit");
    }) (ofType "timer")
    ++ map (unit: {
      inherit unit;
      target = last "${withoutSuffix unit}.service" (get unit "Path" "Unit");
    }) (ofType "path")
    ++ map (
      unit:
      let
        accept = isTrue (last "no" (get unit "Socket" "Accept"));
      in
      {
        inherit unit;
        target =
          if accept then
            "${withoutSuffix unit}@.service"
          else
            last "${withoutSuffix unit}.service" (get unit "Socket" "Service");
      }
    ) (ofType "socket");
  triggerWarnings = map (t: {
    inherit (t) unit;
    message = "starts ${t.target}, which is not defined here";
  }) (filter (t: !hasInfix "%" t.target && !provided t.target) triggers);

  # Two sockets can't listen on one address, unless they say how to share it.
  addresses = concatMap (
    unit:
    let
      shared =
        isTrue (last "no" (get unit "Socket" "ReusePort")) || get unit "Socket" "BindToDevice" != [ ];
    in
    concatMap
      (
        directive:
        map (address: {
          inherit unit directive address;
        }) (filter (a: !hasInfix "%" a) (get unit "Socket" directive))
      )
      (
        lib.optionals (!shared) [
          "ListenStream"
          "ListenDatagram"
          "ListenSequentialPacket"
        ]
      )
  ) (ofType "socket");
  conflicting =
    a: b: elem a (getWords b "Unit" "Conflicts") || elem b (getWords a "Unit" "Conflicts");
  addressErrors = concatMap (
    group:
    concatMap (
      a:
      let
        others = unique (
          map (b: b.unit) (filter (b: b.unit != a.unit && !conflicting a.unit b.unit) group)
        );
      in
      optional (others != [ ]) {
        inherit (a) unit;
        message = "[Socket] ${a.directive}=${a.address} is also used by ${concatStringsSep ", " others}";
      }
    ) group
  ) (lib.attrValues (lib.groupBy (a: "${a.directive}=${a.address}") addresses));

  # Units that order themselves in a circle. systemd breaks the circle by not
  # starting one of them. Peel off units with nothing left to wait for until
  # only circles, and what waits for them, remain.
  after =
    let
      edges = concatMap (
        unit:
        map (other: {
          inherit unit other;
        }) (getWords unit "Unit" "After")
        ++ map (other: {
          unit = other;
          other = unit;
        }) (getWords unit "Unit" "Before")
      ) names;
    in
    lib.mapAttrs (_: map (e: e.other)) (
      lib.groupBy (e: e.unit) (
        filter (e: units ? ${e.unit} && units ? ${e.other} && e.unit != e.other) edges
      )
    );
  peel =
    graph:
    let
      next = filterAttrs (_: os: os != [ ]) (lib.mapAttrs (_: filter (o: graph ? ${o})) graph);
    in
    if attrNames next == attrNames graph then graph else peel next;
  stuck = peel after;
  walk =
    path: n:
    if elem n path then
      lib.drop (lib.lists.findFirstIndex (p: p == n) 0 path) path ++ [ n ]
    else
      walk (path ++ [ n ]) (lib.head (filter (o: stuck ? ${o}) stuck.${n}));
  cycle = walk [ ] (lib.head (attrNames stuck));
  cycleErrors = optional (stuck != { }) {
    unit = lib.head cycle;
    message = "ordering cycle: ${concatStringsSep " after " cycle}";
  };
in
{
  errors = aliasErrors ++ addressErrors ++ cycleErrors;
  warnings = triggerWarnings;
}
