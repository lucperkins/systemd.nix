# Value grammars: functions `string -> null | message`.
#
# Each one mirrors a parser in systemd's source, named in its comment. They
# aim to accept exactly what systemd accepts; tests/differential.nix checks
# that against the real `systemd-analyze verify`.
{ lib, version }:
let
  str = import ./strings.nix { inherit lib; };
  inherit (builtins)
    all
    any
    elem
    elemAt
    head
    length
    match
    stringLength
    ;
  inherit (lib) hasPrefix removePrefix;
  inherit (str)
    didYouMean
    matches
    splitOn
    toInt
    words
    ;

  ws = "[ \t]*";
  expect = what: ok: if ok then null else "expected ${what}";
  firstError = lib.findFirst (e: e != null) null;
in
rec {
  inherit expect firstError;

  # First failing word, if any. `f` is itself a grammar.
  each =
    f: ws:
    # A lone word is the whole value, which the report already quotes.
    if length ws == 1 then
      f (head ws)
    else
      firstError (
        map (
          w:
          let
            e = f w;
          in
          if e == null then null else "`${w}`: ${e}"
        ) ws
      );

  # For list-like values that must be quoted properly before being split.
  eachQuoted = eachSplit str.quotedWords;
  # Likewise, for lists that may also use commas since systemd 263.
  eachQuotedOrComma = if version >= 263 then eachSplit (str.quotedWordsBy " \t\n,") else eachQuoted;
  wordsOrComma = if version >= 263 then s: words (lib.replaceStrings [ "," ] [ " " ] s) else words;
  eachSplit =
    split: f: s:
    let
      q = str.quoteError { cunescape = false; } s;
    in
    if q != null then q else each f (split s);

  # parse_boolean()
  isBoolean =
    s:
    elem (lib.toLower s) [
      "1"
      "yes"
      "y"
      "true"
      "t"
      "on"
      "0"
      "no"
      "n"
      "false"
      "f"
      "off"
    ];
  boolean = s: expect "a boolean" (isBoolean s);

  # safe_atou() and friends
  isNumber = matches "[+]?(0x[0-9a-fA-F]+|[0-9]+)";
  intBetween =
    min: max: s:
    let
      neg = hasPrefix "-" s;
      n = toInt (if neg then removePrefix "-" s else s);
      v = if neg then -n else n;
    in
    expect "an integer from ${toString min} to ${toString max}" (n != null && v >= min && v <= max);
  unsigned = intBetween 0 4294967295;

  # parse_mode()
  mode = s: expect "an octal mode such as 0755" (matches "0*[0-7]{1,4}" s);

  # parse_time(), parse_sec()
  timeUnits =
    let
      # In microseconds
      units = rec {
        us = 1;
        ms = 1000 * us;
        s = 1000 * ms;
        min = 60 * s;
        h = 60 * min;
        d = 24 * h;
        w = 7 * d;
        M = 2629800 * s;
        y = 31557600 * s;
      };
    in
    units
    // {
      usec = units.us;
      "μs" = units.us;
      "µs" = units.us;
      msec = units.ms;
      sec = units.s;
      second = units.s;
      seconds = units.s;
      m = units.min;
      minute = units.min;
      minutes = units.min;
      hr = units.h;
      hour = units.h;
      hours = units.h;
      day = units.d;
      days = units.d;
      week = units.w;
      weeks = units.w;
      month = units.M;
      months = units.M;
      year = units.y;
      years = units.y;
    };
  # As a u64, or null when it's too long
  timeSum =
    units:
    str.sumOfUnits {
      inherit units;
      # Parsed as a signed integer
      fits =
        whole: most: _:
        str.u64.less whole most && whole.half <= str.u64.maxInt / 2;
    };
  secUnits = timeUnits // {
    "" = timeUnits.s;
  };
  usecUnits = timeUnits // {
    "" = timeUnits.us;
  };
  timeIn =
    { units, example }:
    let
      names = lib.sort (a: b: stringLength a > stringLength b) (
        builtins.filter (n: n != "") (builtins.attrNames units)
      );
      unit = "(${lib.concatStringsSep "|" names})";
      num = "[+]?([0-9]+|[0-9]*[.][0-9]+)";
      wellFormed = matches "${ws}(infinity${ws}|(${num}(${ws}${unit}${ws}|[ \t]+))*${num}(${ws}${unit}${ws}|${ws}))";
      sum = timeSum units;
    in
    s:
    if !(wellFormed s) then
      "expected a time span such as ${example}"
    else if
      !(lib.hasInfix "infinity" s)
      && elem (sum s) [
        null
        str.u64.max
      ]
    then
      "too long; write `infinity` for no limit"
    else
      null;
  time = timeIn {
    units = secUnits;
    example = "30s, 1h 30min or infinity";
  };
  usec = timeIn {
    units = usecUnits;
    example = "50ms, 1s or infinity";
  };
  nsec = timeIn {
    units = lib.mapAttrs (_: n: 1000 * n) timeUnits // {
      "" = 1;
      ns = 1;
      nsec = 1;
    };
    example = "50us or 10ms";
  };

  # parse_size(): suffixes may be chained, but only in descending order
  isSize =
    let
      n = "[+]?[0-9]+([.][0-9]*)?";
      part = suffix: "(${ws}${n}${ws}${suffix})?";
      re = "${part "E"}${part "P"}${part "T"}${part "G"}${part "M"}${part "K"}${part "B"}${part ""}";
    in
    s: s != "" && matches re s;
  sizeUnits = base: rec {
    "" = 1;
    B = 1;
    K = base;
    M = base * K;
    G = base * M;
    T = base * G;
    P = base * T;
    E = base * P;
  };
  # As a u64, or null when it's too large
  sizeSum =
    base:
    str.sumOfUnits {
      units = sizeUnits base;
      # A fraction counts as one more.
      fits =
        whole: most: fraction:
        !fraction || str.u64.less whole most;
    };
  sizeIn =
    { base, fits }:
    let
      sum = sizeSum base;
    in
    s:
    firstError [
      (expect "a size such as 512M or 1.5G (suffixes are K, M, G, T, P, E, not MB or MiB)" (isSize s))
      (if sum s != null && fits (sum s) then null else "too large")
    ];
  size = sizeIn {
    base = 1024;
    fits = _: true;
  };
  siSize = sizeIn {
    base = 1000;
    fits = _: true;
  };
  # Where 2^64 - 1 would mean infinity
  limitedSize = sizeIn {
    base = 1024;
    fits = n: n != str.u64.max;
  };
  # Has to fit into a signed integer
  longSize = sizeIn {
    base = 1024;
    fits = n: n.half <= str.u64.maxInt / 2;
  };

  # safe_atou64(), where 2^64 - 1 would mean infinity
  isLimit =
    s:
    let
      hex = match "[+]?0x0*([0-9a-fA-F]+)" s;
      n = str.u64.parse (removePrefix "+" s);
    in
    isNumber s
    && (
      if hex != null then
        stringLength (elemAt hex 0) <= 16 && lib.toLower (elemAt hex 0) != "ffffffffffffffff"
      else
        n != null && n != str.u64.max
    );

  # parse_permyriad_unbounded() and parse_permyriad()
  # Signs and leading zeros are refused since systemd 263.
  isPercentUnbounded =
    let
      n = if version >= 263 then "(0|[1-9][0-9]*)" else "[+]?[0-9]+";
    in
    matches "${n}([.][0-9]{1,2})?%|${n}([.][0-9])?‰|${n}‱";
  isPercent =
    s:
    isPercentUnbounded s
    && (
      !(lib.hasSuffix "%" s)
      || (
        let
          whole = toInt (elemAt (match "([+]?[0-9]+).*" s) 0);
        in
        whole != null && (whole < 100 || matches "[+]?0*100([.]0+)?%" s)
      )
    );

  sizeOrPercentOrInfinity =
    { zero }:
    s:
    firstError [
      (
        if s == "infinity" || isPercent s then
          null
        else if isPercentUnbounded s then
          "percentage must not exceed 100%"
        else
          limitedSize s
      )
      (if !zero && matches "[+]?0+([.]0*)?[KMGTPEB%]?" s then "must be greater than zero" else null)
    ];

  # path_simplify_and_warn()
  absolutePath =
    s:
    firstError [
      (expect "an absolute path" (hasPrefix "/" s))
      (pathSafe s)
    ];
  relativePath =
    s:
    firstError [
      (
        if hasPrefix "/" s then
          "expected a path relative to its base directory, not an absolute path"
        else
          null
      )
      (pathSafe s)
    ];
  pathSafe =
    s:
    firstError [
      (if any (c: c == "..") (splitOn "/" s) then "path must not contain `..`" else null)
      (
        if any (c: stringLength c > 255) (splitOn "/" s) || stringLength s >= 4096 then
          "path is too long"
        else
          null
      )
    ];

  notApiPath =
    s: if matches "/(dev|proc|sys)(/.*)?" s then "must not be below /dev, /proc or /sys" else null;
  # string_is_safe() with STRING_FILENAME
  isFileName =
    s:
    s != ""
    && !(elem s [
      "."
      ".."
    ])
    && stringLength s <= 255
    && !(matches ".*[][:cntrl:]/\\\"'*?[].*" s);

  # unit_name_is_valid()
  unitSuffixes = [
    "service"
    "socket"
    "target"
    "device"
    "mount"
    "automount"
    "swap"
    "timer"
    "path"
    "slice"
    "scope"
  ];
  parseUnitName =
    s:
    let
      m = match "([A-Za-z0-9:_.\\-]+)(@([A-Za-z0-9:_.\\@-]*))?[.]([a-z]+)" s;
    in
    if m == null || !elem (elemAt m 3) unitSuffixes || stringLength s >= 256 then
      null
    else
      {
        prefix = elemAt m 0;
        isTemplate = elemAt m 2 == "";
        instance = elemAt m 2;
        type = elemAt m 3;
      };
  unitName =
    s:
    if parseUnitName s != null then
      null
    else if
      !(matches ".*[.](service|socket|target|device|mount|automount|swap|timer|path|slice|scope)" s)
    then
      "expected a unit name with a type suffix, such as `${s}.service`"
    else
      "not a valid unit name";
  unitNameOf =
    types: s:
    let
      e = unitName s;
    in
    if e != null then
      e
    else
      expect "the name of a ${builtins.concatStringsSep " or " types} unit" (
        elem (parseUnitName s).type types
      );

  # env_name_is_valid(), env_assignment_is_valid()
  isEnvName = matches "[A-Za-z_][A-Za-z0-9_]*";
  envName = s: expect "an environment variable name" (isEnvName s);
  envAssignment =
    s:
    expect "an assignment such as NAME=value" (isEnvName (head (splitOn "=" s)) && lib.hasInfix "=" s);

  # valid_user_group_name() in relaxed mode
  userName =
    s:
    expect "a user or group name or numeric ID" (
      if matches "[0-9]+" s then
        matches "0|[1-9][0-9]*" s && toInt s != null && toInt s < 4294967295 && toInt s != 65535
      else
        s != "" && !(matches ".*[:/].*|-[0-9]*|[.]{1,2}| .*|.* |.*[[:cntrl:]].*" s)
    );

  # ifname_valid()
  ifname =
    { alternative }:
    s:
    expect "a network interface name" (
      stringLength s < (if alternative then 128 else 16)
      && matches "[!-~]+" s
      && !(matches ".*[:/%].*" s)
      && !(elem s [
        "."
        ".."
        "all"
        "default"
      ])
      && !(matches "[0-9]+" s || isNumber s && unsigned s == null)
    );

  fdName =
    s:
    expect "a file descriptor name (no colons, at most 255 characters)" (
      matches "[ -9;-~]*" s && stringLength s <= 255
    );

  credentialName =
    s:
    expect "a credential name" (
      matches "[ -9;-~]+" s && !(matches ".*/.*|[.]{1,2}" s) && stringLength s <= 255
    );

  # --- Addresses

  isIPv4 =
    s:
    let
      parts = splitOn "[.]" s;
    in
    length parts == 4 && all (p: matches "0|[1-9][0-9]{0,2}" p && toInt p <= 255) parts;

  isIPv6 =
    s:
    let
      halves = splitOn "::" s;
      groups = h: if h == "" then [ ] else splitOn ":" h;
      count =
        h:
        let
          gs = groups h;
          n = length gs;
          v4 = n > 0 && isIPv4 (elemAt gs (n - 1));
          hex = if v4 then builtins.genList (elemAt gs) (n - 1) else gs;
        in
        if all (matches "[0-9a-fA-F]{1,4}") hex then length hex + (if v4 then 2 else 0) else 100;
      total = builtins.foldl' (a: h: a + count h) 0 halves;
    in
    if length halves == 1 then total == 8 else length halves == 2 && total <= 7;

  ipPrefix =
    s:
    let
      m = match "([^/]+)(/([0-9]{1,3}))?" s;
      addr = elemAt m 0;
      len = if elemAt m 2 == null then 0 else toInt (elemAt m 2);
    in
    if
      elem s [
        "any"
        "localhost"
        "link-local"
        "multicast"
      ]
    then
      null
    else
      expect "an IP address or prefix such as 10.0.0.0/8, or any, localhost, link-local, multicast" (
        m != null && ((isIPv4 addr && len <= 32) || (isIPv6 addr && len <= 128))
      );

  port = intBetween 1 65535;

  # socket_address_parse()
  socketAddress =
    s:
    let
      v6 = match "\\[([^]%]+)(%[^]]+)?]:([0-9]+)(%[^ ]+)?" s;
      v4 = match "([0-9.]+):([0-9]+)" s;
    in
    if hasPrefix "/" s then
      firstError [
        (pathSafe s)
        (if s == "/" then "needs a file name" else null)
        (if stringLength s > 107 then "socket path is longer than 107 characters" else null)
      ]
    else if hasPrefix "@" s then
      expect "an abstract socket name of at most 107 characters" (
        stringLength s > 1 && stringLength s <= 107
      )
    else if hasPrefix "vsock:" s then
      expect "vsock:CID:PORT" (matches "vsock:[0-9]*:[0-9]+" s)
    else if isNumber s then
      port s
    else if v6 != null then
      firstError [
        (expect "a valid IPv6 address" (isIPv6 (elemAt v6 0)))
        (port (elemAt v6 2))
      ]
    else if v4 != null then
      firstError [
        (expect "a valid IPv4 address" (isIPv4 (elemAt v4 0)))
        (port (elemAt v4 1))
      ]
    else
      "expected a port, IPv4:PORT, [IPv6]:PORT, vsock:CID:PORT, an absolute path or @abstract-name";

  # --- Calendar events: calendar_spec_from_string()
  calendar =
    let
      num = "[0-9]+([.][0-9]+)?";
      item = "(${num}([.][.]${num})?(/${num})?|[*](/${num})?)";
      comp = "${item}(,${item})*";
      day = "(monday|mon|tuesday|tue|wednesday|wed|thursday|thu|friday|fri|saturday|sat|sunday|sun)";
      days = "${day}((,|[.][.]|-)${day})*,?";
      date = "((${comp}-)?${comp}[-~]${comp})";
      clock = "${comp}:${comp}(:${comp})?";
      zone = "(utc|[a-z][a-z0-9_+-]*(/[a-z0-9_+-]+)*)";
      re = "(${days}|(${days} +)?(${date}|${clock}|${date}[ t]${clock}))( +${zone})?";
      shorthand = "(minutely|hourly|daily|monthly|weekly|yearly|annually|quarterly|biannually|bi-annually|semiannually|semi-annually)( +${zone})?";
    in
    s:
    let
      l = lib.toLower s;
      # Every number in a component such as `1..5/2,8` is within range.
      within =
        lo: hi: c:
        all (n: n == "*" || (toInt n != null && toInt n >= lo && toInt n <= hi)) (
          lib.concatMap (i: splitOn "[.][.]" (head (splitOn "/" i))) (splitOn "," c)
        );
      inRange =
        w:
        let
          t = splitOn ":" w;
          d = splitOn "[-~]" w;
          n = length d;
        in
        if length t > 1 then
          within 0 23 (head t) && within 0 59 (elemAt t 1)
        else if matches "[0-9*].*" w && n > 1 then
          within 1 31 (elemAt d (n - 1)) && within 1 12 (elemAt d (n - 2))
        else
          true;
    in
    expect "a calendar event such as daily, Mon..Fri 09:00 or *-*-01 04:00:00" (
      matches "@[0-9]+([.][0-9]+)?" s
      || matches shorthand l
      || (matches re l && all inRange (splitOn " +|t" l))
    );

  # config_parse_exec()
  command =
    s:
    let
      q = str.quoteError { cunescape = true; } (builtins.replaceStrings [ " \\; " ] [ " " ] "${s} ");
      argv = str.quotedWords s;
      m = match "([-@:|+!]*)(.*)" (head argv);
      flags = elemAt m 0;
      exe = elemAt m 1;
      viaShell = lib.hasInfix "|" flags;
    in
    if q != null then
      q
    else if argv == [ ] then
      "expected a command"
    else if lib.hasInfix "+" flags && lib.hasInfix "!" flags then
      "the `+` and `!` prefixes cannot be combined"
    else if viaShell then
      null
    else if exe == "" then
      "expected an executable after the `${flags}` prefix"
    else if lib.hasInfix "@" flags && length argv < 2 then
      "the `@` prefix needs another argument to use as argv[0]"
    else if matches ".*[\"'*?[].*|.*\\\\[^x].*" exe then
      "executable path must not contain quotes, backslashes, globs or control characters"
    else if hasPrefix "$" exe then
      "the executable cannot come from a variable"
    else if lib.hasSuffix "/" exe then
      "executable path names a directory"
    else if lib.hasInfix "/" exe && !(hasPrefix "/" exe) then
      "executable must be an absolute path or a bare file name"
    else if
      elem exe [
        "."
        ".."
      ]
    then
      "executable must be an absolute path or a bare file name"
    else
      pathSafe exe;

  # parse_cpu_set()
  cpuSet =
    let
      n = "[+]?(0x[0-9a-fA-F]+|[0-9]+)";
    in
    s:
    firstError [
      (expect "CPU or node indexes and ranges such as 0-3,8" (
        matches "${n}(-${n})?([, \t]+${n}(-${n})?)*[, \t]*" s
      ))
      (expect "ranges that count upwards" (
        all (
          r:
          let
            m = match "([^-]+)-([^-]+)" r;
          in
          m == null || toInt (elemAt m 0) <= toInt (elemAt m 1)
        ) (splitOn "[, \t]+" s)
      ))
      (expect "indexes below 8192" (
        all (i: i == "" || (toInt i != null && toInt i < 8192)) (splitOn "[-, \t]+" s)
      ))
    ];

  base64 =
    s:
    let
      data = lib.replaceStrings [ " " "\t" ] [ "" "" ] s;
    in
    expect "Base64 data" (matches "[A-Za-z0-9+/_-]*={0,2}" data && lib.mod (stringLength data) 4 == 0);

  # Membership in a vocabulary, with a suggestion.
  member =
    what: xs: s:
    if elem s xs then
      null
    else if length xs <= 16 then
      "expected one of ${str.oneOf xs}"
    else
      "unknown ${what}${didYouMean xs s}";

  inherit words;
}
