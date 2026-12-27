# One validator per `config_parse_*` function in systemd.
#
# The schema says which function parses each directive; this file says what
# that function accepts. A validator is:
#
#   check       string -> null | message (default: accept anything)
#   list        may the directive be assigned repeatedly and accumulate?
#   empty       is the empty assignment `X=` accepted?
#   specifiers  how `%` specifiers are expanded before parsing:
#                 null    they aren't; `%` is an ordinary character
#                 "path"  substitute stand-ins, then check
#                 "name"  likewise, for unit names
#                 "any"   skip the check when a specifier is present
#   warn        string -> null | message: accepted, but systemd complains
#   unchecked   why the value isn't (fully) validated, when it isn't
#
# tests/eval.nix fails if any parser in any supported systemd lacks an entry.
{
  lib,
  schema,
  g,
}:
let
  str = import ./strings.nix { inherit lib; };
  vocab = import ./vocabulary.nix { inherit lib; };
  inherit (builtins)
    elem
    elemAt
    filter
    head
    length
    mapAttrs
    match
    tail
    ;
  inherit (lib) hasPrefix removePrefix;
  inherit (str) matches splitOn;
  inherit (g)
    each
    eachQuoted
    expect
    firstError
    member
    words
    ;

  defaults = {
    check = _: null;
    list = false;
    empty = true;
    specifiers = null;
    unchecked = null;
    # string -> null | message, for values systemd accepts but complains about
    warn = _: null;
  };

  value = check: { inherit check; };
  required = check: {
    inherit check;
    empty = false;
  };
  list = check: {
    inherit check;
    list = true;
  };
  path = {
    check = g.absolutePath;
    specifiers = "path";
  };
  pathList = {
    check = eachQuoted g.absolutePath;
    list = true;
    specifiers = "path";
  };
  text = {
    specifiers = "any";
  };

  # `~` inverts the rest of the list.
  inverted = check: s: check (removePrefix "~" s);
  # `A:B:C` with each field passed to its own grammar, trailing ones optional.
  fields =
    what: checks: s:
    let
      fs = splitOn ":" s;
      go =
        fs: cs: if fs == [ ] || cs == [ ] then [ ] else [ ((head cs) (head fs)) ] ++ go (tail fs) (tail cs);
    in
    if length fs > length checks then "expected ${what}" else firstError (go fs checks);
  optional = check: s: if s == "" then null else check s;
  # `DEVICE VALUE`
  perDevice =
    check: s:
    let
      m = match "([^ \t]+)[ \t]+(.*)" s;
    in
    if m == null then
      "expected a device path followed by a value"
    else
      firstError [
        (g.absolutePath (elemAt m 0))
        (check (elemAt m 1))
      ];

  enumCheck =
    e: s:
    if elem s e.values || (e.boolean && g.isBoolean s) then
      null
    else
      "expected one of ${str.oneOf e.values}${if e.boolean then " (or a boolean)" else ""}";
  enums = mapAttrs (_: e: required (enumCheck e)) schema.enums;
  enum = name: enumCheck schema.enums.${name};
  # String tables whose lookup falls back to the raw number
  orNumber =
    max: check: s:
    if g.isNumber s then g.intBetween 0 max s else check s;

  capability =
    s:
    if g.isNumber s then
      g.intBetween 0 62 s
    else
      member "capability" vocab.capabilities (lib.toUpper s);

  signal =
    s:
    let
      rt = match "(SIG)?(RTMIN([+]([0-9]+))?|RTMAX(-([0-9]+))?)" s;
      offset = if elemAt rt 3 != null then elemAt rt 3 else elemAt rt 5;
    in
    if g.isNumber s then
      g.intBetween 1 64 s
    else if rt != null then
      (if offset == null then null else g.intBetween 0 30 offset)
    else if elem (removePrefix "SIG" s) schema.signals then
      null
    else
      "unknown signal${str.didYouMean (map (x: "SIG" + x) schema.signals) s}";

  errno =
    s:
    if s == "kill" then
      null
    else if g.isNumber s then
      g.intBetween 1 4095 s
    else
      member "errno name" vocab.errnos s;

  syscall =
    s:
    let
      m = match "([^:]+)(:(.*))?" s;
      name = elemAt m 0;
    in
    if m == null then
      "expected a system call or @group"
    else
      firstError [
        (if elemAt m 2 == null then null else errno (elemAt m 2))
        (
          if hasPrefix "@" name then
            (
              if elem name schema.syscallGroups then
                null
              else
                "unknown system call group${str.didYouMean schema.syscallGroups name}"
            )
          else if elem name schema.syscalls then
            null
          else
            "unknown system call${str.didYouMean schema.syscalls name}"
        )
      ];

  controllers = [
    "cpu"
    "cpuacct"
    "cpuset"
    "io"
    "blkio"
    "memory"
    "devices"
    "pids"
    "bpf-firewall"
    "bpf-devices"
    "bpf-foreign"
    "bpf-socket-bind"
    "bpf-restrict-network-interfaces"
    "bpf-bind-network-interface"
  ];

  namespaceFlags = {
    check =
      s:
      if g.isBoolean s then
        null
      else
        inverted (
          s:
          each (member "namespace type" [
            "cgroup"
            "ipc"
            "net"
            "mnt"
            "pid"
            "user"
            "uts"
            "time"
          ]) (words s)
        ) s;
    list = true;
  };

  architectures = [
    "native"
    "x86"
    "x86-64"
    "x32"
    "arm"
    "arm64"
    "loongarch64"
    "mips"
    "mips64"
    "mips64-n32"
    "mips-le"
    "mips64-le"
    "mips64-le-n32"
    "parisc"
    "parisc64"
    "ppc"
    "ppc64"
    "ppc64-le"
    "riscv64"
    "s390"
    "s390x"
  ];

  weight =
    s:
    firstError [
      (g.intBetween 1 10000 s)
    ];

  stdio =
    name: prefixes: s:
    let
      m = match "([a-z]+):(.*)" s;
    in
    if m != null && elemAt m 0 == "fd" then
      g.fdName (elemAt m 1)
    else if m != null && elem (elemAt m 0) prefixes then
      g.absolutePath (elemAt m 1)
    else if
      name == "exec_output"
      && elem s [
        "syslog"
        "syslog+console"
      ]
    then
      null # old spellings of journal and journal+console
    else if elem s prefixes then
      "expected a path, as in ${s}:/path"
    else
      enum name s;

  seconds = required g.time;

  # rlimit_parse(): SOFT[:HARD]. `amount` is what a valid limit other than
  # infinity comes to, as a u64.
  rlimit =
    { check, amount }:
    s:
    let
      both = match "([^:]+):([^:]+)" s;
      amountOf = l: if lib.trim l == "infinity" then str.u64.max else amount l;
    in
    firstError [
      (fields "LIMIT or SOFT:HARD" [
        check
        check
      ] s)
      (
        if both != null && str.u64.less (amountOf (elemAt both 1)) (amountOf (elemAt both 0)) then
          "the soft limit is higher than the hard limit"
        else
          null
      )
    ];
  number =
    s:
    let
      hex = match "[+]?0x0*([0-9a-fA-F]+)" s;
    in
    if hex != null then str.u64.parseHex (elemAt hex 0) else str.u64.parse (removePrefix "+" s);
  # Whole seconds, rounded up
  seconds' =
    s:
    let
      usec = g.timeSum g.secUnits s;
      whole = usec.half / 500000;
      rest = usec.half - whole * 500000;
    in
    str.u64.fromInt (whole + (rest + (usec.odd + 999999) / 2) / 500000);

  # config_parse_unit_condition_{path,string}(): leading `|` and `!`
  condition =
    check: s:
    let
      m = match "([|]?[ \t]*!?[ \t]*)(.*)" s;
    in
    check (elemAt m 1);
  conditionOf = check: {
    check = condition check;
    list = true;
    specifiers = "any";
  };

  # parse_compare_operator(), optionally with the operators for glob patterns
  compareOperator = "(<=|>=|<>|==|!=|<|>|=)";
  matchOperator = "([$]=|![$]=|<=|>=|<>|==|!=|<|>|=)";
  # Whether something other than whitespace follows the operator that `s` starts with
  hasOperand =
    s:
    let
      m = match "${matchOperator}(.*)" s;
    in
    m != null && matches "[ \t]*[^ \t].*" (elemAt m 1);
  # `>=4G`, or just `4G`
  compared =
    check: s:
    let
      m = match "${compareOperator}?[ \t]*([^<>=! \t].*)?" s;
    in
    check (if m == null || elemAt m 1 == null then "" else elemAt m 1);

  # condition_test_architecture_parameter()
  conditionArchitecture =
    s:
    let
      # What everybody else calls them.
      others = {
        aarch64 = "arm64";
        amd64 = "x86-64";
        i686 = "x86";
      };
    in
    if others ? ${s} then
      "unknown architecture; did you mean `${others.${s}}`?"
    else
      member "architecture" ([ "native" ] ++ schema.conditions.architectures) s;

  # condition_test_cpufeature(), has_cpu_with_flag()
  cpuFeature =
    s:
    let
      m = match "([^.]*)[.](.*)" s;
      arch = elemAt m 0;
      inherit (schema.conditions) cpuFeatures;
      known =
        if m == null || arch == "native" then
          cpuFeatures.x86 ++ cpuFeatures.arm64
        else if hasPrefix "x86" arch then
          cpuFeatures.x86
        else if hasPrefix "arm64" arch then
          cpuFeatures.arm64
        else
          [ ];
      feature = member "CPU feature" known (lib.toLower (if m == null then s else elemAt m 1));
    in
    if m == null then
      feature
    else if schema.version < 262 then
      "an architecture in front of the feature needs systemd 262 or later"
    else
      firstError [
        (conditionArchitecture arch)
        (if known == [ ] then "systemd doesn't know any CPU features of ${arch}" else feature)
      ];

  # condition_test_version_cmp()
  versions =
    s:
    let
      ws = str.quotedWords s;
      bare = matches "${matchOperator}?[ \t]*";
      # Only the first operator may be separated from its version.
      rest = if length ws > 1 && bare (head ws) then tail (tail ws) else ws;
      quotes = str.quoteError { cunescape = false; } s;
    in
    if quotes != null then
      quotes
    else
      expect "a version right after each operator, such as `>=6.1 <7`" (!(lib.any bare rest));

  # condition_test_psi()
  pressure = {
    # Not expanded for us, because of the `%/` in `10%/1min`.
    check = condition (
      s:
      let
        s' = lib.replaceStrings [ "%%" ] [ "%" ] s;
        m = match "(([^:]*):)?[ \t]*([^:/ \t]*)[ \t]*(/[ \t]*(.*))?" s';
      in
      if matches ".*%[A-Za-z].*" s' then
        null
      else if m == null then
        "expected [SLICE:]PERCENTAGE[/TIMESPAN], such as `user.slice:50%/1min`"
      else
        firstError [
          (if elemAt m 1 == null || elemAt m 1 == "" then null else g.unitNameOf [ "slice" ] (elemAt m 1))
          (expect "a percentage from 0% to 100%" (g.isPercent (elemAt m 2)))
          (
            if elemAt m 3 == null || elemAt m 4 == "" then
              null
            else
              member "time span" [
                "10sec"
                "1min"
                "5min"
              ] (elemAt m 4)
          )
        ]
    );
    list = true;
  };

  # condition_test_firmware()
  firmware =
    s:
    let
      smbios = match "smbios-field[(]([^!<=>$/]+)([!<=>$].*)[)]" s;
      field = lib.trim (elemAt smbios 0);
      value = elemAt (match "${matchOperator}(.*)" (elemAt smbios 1)) 1;
    in
    if
      elem s [
        "uefi"
        "device-tree"
      ]
      || matches "device-tree-compatible[(].+[)]" s
    then
      null
    else if hasPrefix "smbios-field(" s then
      expect "a field, an operator and a value, such as `smbios-field(board_name = \"Custom Board\")`" (
        smbios != null
        && field != "."
        && field != ".."
        && hasOperand (elemAt smbios 1)
        && str.quoteError { cunescape = false; } value == null
        && length (str.quotedWords value) == 1
      )
    else
      "expected one of uefi, device-tree, device-tree-compatible(...), smbios-field(...)";

  directoryEntry =
    s:
    fields "SOURCE[:SYMLINK[:ro]]" [
      (
        p:
        firstError [
          (g.relativePath p)
          (if p == "." || p == "" then "expected a directory name" else null)
          (if p == "private" || hasPrefix "private/" p then "`private` is reserved by systemd" else null)
        ]
      )
      (optional (
        p:
        firstError [
          (g.relativePath p)
          (
            if schema.version >= 263 && (p == "private" || hasPrefix "private/" p) then
              "`private` is reserved by systemd"
            else
              null
          )
        ]
      ))
      (optional (member "flag" [ "ro" ]))
    ] s;

  openFile = fields "PATH[:NAME[:OPTIONS]]" [
    g.absolutePath
    g.fdName
    (
      s:
      each (member "option" [
        "read-only"
        "append"
        "truncate"
        "graceful"
      ]) (splitOn "," s)
    )
  ];

  networkInterfaces = {
    check = inverted (g.eachQuotedOrComma (g.ifname { alternative = true; }));
    list = true;
  };

  # image_policy_from_string(): DESIGNATOR=FLAG+FLAG:...
  imagePolicy =
    let
      flags = s: each (member "partition policy" vocab.partitionPolicies) (splitOn "[+]" s);
      rule =
        r:
        let
          m = match "([^=]*)=(.*)" r;
        in
        if m == null then
          "expected PARTITION=POLICY+POLICY"
        else
          firstError [
            (optional (member "partition" vocab.partitions) (elemAt m 0))
            (optional flags (elemAt m 1))
          ];
    in
    value (
      s:
      if
        elem s [
          "*"
          "-"
          "~"
        ]
      then
        null
      else
        each rule (splitOn ":" s)
    );
  # PARTITION:OPTIONS, where a lone OPTIONS applies to the root partition
  imageOptions = fs: if length fs < 2 then null else member "partition" vocab.partitions (head fs);
  images = {
    check = eachQuoted (
      w:
      let
        fs = splitOn ":" w;
        source = removePrefix "-" (head fs);
      in
      firstError [
        (g.absolutePath source)
        (g.notApiPath source)
        (imageOptions (tail fs))
      ]
    );
    list = true;
    specifiers = "path";
    unchecked = "mount options";
  };
  bpfDelegate = {
    unchecked = "BPF names depend on the kernel headers systemd was built with";
  };
in
mapAttrs (_: v: defaults // v) (
  enums
  // {
    # --- Scalars
    bool = required g.boolean;
    tristate = value g.boolean;
    unsigned = required g.unsigned;
    int = required (g.intBetween (-2147483648) 2147483647);
    long = required (g.intBetween (-str.u64.maxInt - 1) str.u64.maxInt);
    iec_size = required g.size;
    iec_size_long = required g.longSize;
    mode = required g.mode;
    sec = seconds;
    sec_fix_0 = seconds;
    sec_def_infinity = value g.time;
    service_timeout = seconds;
    service_timeout_abort = value g.time;
    job_timeout_sec = seconds;
    job_running_timeout_sec = seconds;
    nsec = required g.nsec;
    string = { };
    unit_string_printf = text;
    unit_description = text // {
      check = s: if matches ".*[[:cntrl:]].*" s then "must not contain control characters" else null;
    };
    unit_path_printf = path;
    unit_path_strv_printf = pathList;
    signal = required signal;
    tty_size = value g.unsigned;
    concurrency_max = value (s: if s == "infinity" then null else g.unsigned s);
    exit_status = value (g.intBetween 0 255);
    exec_nice = value (g.intBetween (-20) 19);
    exec_oom_score_adjust = value (g.intBetween (-1000) 1000);
    exec_io_priority = value (g.intBetween 0 7);
    exec_cpu_sched_prio = required (g.intBetween 0 99);
    swap_priority = value (g.intBetween (-1) 32767);

    # --- Enums with extra accepted forms
    cpuset_partition = enums.cpuset_partition or { } // {
      empty = true;
    };
    managed_oom_mode = enums.managed_oom_mode // {
      empty = true;
    };
    numa_policy = enums.numa_policy // {
      empty = true;
    };
    kill_mode = enums.kill_mode // {
      empty = true;
      warn =
        s: if s == "none" then "is unsafe: it leaves processes running when the unit stops" else null;
    };
    log_level = required (orNumber 7 (enum "log_level"));
    log_facility = required (orNumber 127 (enum "log_facility"));
    exec_io_class = value (orNumber 7 (enum "exec_io_class"));
    # 7 is SCHED_EXT.
    exec_cpu_sched_policy = value (
      orNumber (if schema.version >= 260 then 7 else 6) (enum "exec_cpu_sched_policy")
    );
    ip_tos = value (orNumber 255 (enum "ip_tos"));
    exec_input = {
      check = stdio "exec_input" [ "file" ];
      specifiers = "path";
      empty = false;
    };
    exec_output = {
      check = stdio "exec_output" [
        "file"
        "append"
        "truncate"
      ];
      specifiers = "path";
      empty = false;
    };
    protect_hostname = {
      check =
        s:
        let
          m = match "([^:]+):(.+)" s;
        in
        if m == null then
          enum "protect_hostname" s
        else
          expect "yes:HOSTNAME or private:HOSTNAME" (
            matches "[A-Za-z0-9-]+([.][A-Za-z0-9-]+)*" (elemAt m 1)
            && (elem (elemAt m 0) schema.enums.protect_hostname.values || g.isBoolean (elemAt m 0))
          );
      specifiers = "any";
    };
    socket_bind = required (
      s:
      expect "default, both, ipv6-only or a boolean" (
        elem s [
          "default"
          "both"
          "ipv6-only"
        ]
        || g.isBoolean s
      )
    );
    socket_protocol =
      let
        since263 = schema.version >= 263;
        protocols = [
          "udplite"
          "sctp"
          "mptcp"
        ]
        ++ lib.optional since263 "mptcp-auto";
      in
      {
        check = s: expect "one of ${str.oneOf protocols}" (elem (lib.toLower s) protocols);
        empty = since263;
      };
    socket_timestamping = required (
      s:
      if g.isBoolean s then
        null
      else
        member "timestamping mode" [
          "off"
          "us"
          "usec"
          "μs"
          "µs"
          "ns"
          "nsec"
        ] s
    );
    exec_mount_propagation_flag = value (
      member "propagation mode" [
        "shared"
        "slave"
        "private"
      ]
    );
    job_mode_isolate = required g.boolean;
    exec_mount_apivfs = value g.boolean;
    personality = value (member "architecture" (filter (a: a != "native") architectures));
    service_refresh_on_reload = {
      check =
        s:
        if g.isBoolean s then
          null
        else
          inverted (
            s:
            each (member "refreshable resource" [
              "extensions"
              "credentials"
            ]) (words s)
          ) s;
      list = true;
    };

    # --- Units
    unit_deps = {
      check = s: each g.unitName (words s);
      list = true;
      specifiers = "name";
    };
    obsolete_unit_deps = {
      check = s: each g.unitName (words s);
      list = true;
      specifiers = "name";
      warn = _: "is obsolete; use the directive without `Overridable`";
    };
    install = {
      check = s: each g.unitName (words s);
      list = true;
      specifiers = "name";
    };
    "install:instance" = {
      check = s: expect "an instance name" (matches "[A-Za-z0-9:_.\\@-]+" s);
      specifiers = "name";
    };
    trigger_unit = {
      check = g.unitName;
      specifiers = "name";
      empty = false;
    };
    unit_slice = {
      check = g.unitNameOf [ "slice" ];
      specifiers = "name";
      empty = false;
    };
    socket_service = {
      check =
        s:
        firstError [
          (g.unitNameOf [ "service" ] s)
          (if (g.parseUnitName s).isTemplate then "a template needs an instance name" else null)
        ];
      specifiers = "name";
      empty = false;
    };
    service_sockets = {
      check = s: each (g.unitNameOf [ "socket" ]) (words s);
      list = true;
      specifiers = "name";
    };
    unit_mounts_for = pathList;
    unit_requires_mounts_for = pathList;
    documentation = {
      check =
        s:
        eachQuoted (
          u:
          expect "a URI starting with http://, https://, file:/, info: or man:" (
            matches "(https?://|file:/|info:|man:).+" u
          )
        ) s;
      list = true;
      specifiers = "any";
    };
    unit_condition_path = {
      check = s: g.absolutePath (elemAt (match "[|]?!?(.*)" s) 0);
      list = true;
      specifiers = "path";
    };

    # condition_test_*(): systemd only looks at these when the unit starts, and
    # then takes most mistakes to mean that the condition isn't met.
    "condition:ACPower" = conditionOf g.boolean;
    "condition:Architecture" = conditionOf conditionArchitecture;
    "condition:CPUFeature" = conditionOf cpuFeature;
    "condition:CPUPressure" = pressure;
    "condition:CPUs" = conditionOf (compared g.unsigned);
    "condition:Capability" = conditionOf capability;
    "condition:ControlGroupController" = conditionOf (
      s:
      if s == "v1" || s == "v2" then
        null
      else if words s == [ ] then
        "expected a controller"
      else
        each (member "controller" schema.conditions.cgroupControllers) (words s)
    );
    "condition:Credential" = conditionOf g.credentialName;
    "condition:Environment" = conditionOf (
      s: expect "a variable, or an assignment such as NAME=value" (g.isEnvName (head (splitOn "=" s)))
    );
    "condition:Firmware" = conditionOf firmware;
    "condition:FirstBoot" = conditionOf g.boolean;
    "condition:Fraction" = conditionOf (
      s:
      let
        ws = words s;
      in
      expect "a percentage, optionally after a tag, such as `my-rollout 10%`" (
        length ws >= 1 && length ws <= 2 && g.isPercent (lib.last ws)
      )
    );
    "condition:Group" = conditionOf g.userName;
    # A host name pattern, or an ID.
    "condition:Host" = conditionOf (_: null);
    "condition:IOPressure" = pressure;
    "condition:KernelCommandLine" = conditionOf (_: null);
    "condition:KernelModuleLoaded" = conditionOf (
      s: expect "the name of a kernel module, without `.ko`" (matches "[A-Za-z0-9_-]+" s)
    );
    "condition:KernelVersion" = conditionOf versions;
    # A pattern.
    "condition:MachineTag" = conditionOf (_: null);
    "condition:Memory" = conditionOf (compared g.size);
    "condition:MemoryPressure" = pressure;
    "condition:OSRelease" = conditionOf (
      eachQuoted (
        w:
        expect "a field, an operator and a value without spaces around it, such as `VERSION_ID>=26.05`" (
          let
            m = match "[A-Za-z_][A-Za-z0-9_]*([!<=>$].*)" w;
          in
          m != null && hasOperand (elemAt m 0) && !(matches "[!<=>$]+[ \t].*" (elemAt m 0))
        )
      )
    );
    "condition:Security" = conditionOf (member "security feature" schema.conditions.security);
    "condition:User" = conditionOf (s: if s == "@system" then null else g.userName s);
    "condition:Version" = conditionOf (
      s:
      let
        m = match "(systemd|glibc|kernel)([!<=>$ \t].*)?" s;
      in
      versions (
        if m == null then
          s
        else if elemAt m 1 == null then
          ""
        else
          elemAt m 1
      )
    );
    "condition:Virtualization" = conditionOf (
      s:
      if g.isBoolean s then
        null
      else if s == "none" then
        "never true; write `no` to check for bare metal"
      else
        member "kind of virtualization" (
          [
            "vm"
            "container"
            "private-users"
          ]
          ++ lib.remove "none" schema.conditions.virtualizations
        ) s
    );

    # object_tag_is_valid()
    tags = {
      check =
        s:
        each (
          w:
          firstError [
            (expect "a tag such as company.role=web, made up of letters, digits, `-`, `.` and `=`" (
              matches "[A-Za-z0-9]([A-Za-z0-9.-]*[A-Za-z0-9])?(=[A-Za-z0-9.=-]*)?" w
            ))
            (if builtins.stringLength w > 255 then "tag is too long" else null)
          ]
        ) (words s);
      list = true;
      specifiers = "any";
    };

    # --- Commands and environment
    exec = {
      check = g.command;
      list = true;
      specifiers = "path";
    };
    environ = {
      check =
        s:
        firstError [
          (str.quoteError { cunescape = true; } s)
          (each g.envAssignment (str.quotedWords s))
        ];
      list = true;
      specifiers = "path";
    };
    pass_environ = {
      check = eachQuoted g.envName;
      list = true;
      specifiers = "any";
    };
    unset_environ = {
      check =
        s:
        firstError [
          (str.quoteError { cunescape = true; } s)
          (eachQuoted (w: if lib.hasInfix "=" w then g.envAssignment w else g.envName w) s)
        ];
      list = true;
      specifiers = "any";
    };
    unit_env_file = {
      check = s: g.absolutePath (removePrefix "-" s);
      list = true;
      specifiers = "path";
    };
    working_directory = {
      check =
        s:
        let
          p = removePrefix "-" s;
        in
        if p == "~" then null else g.absolutePath p;
      specifiers = "path";
    };
    colon_separated_paths = {
      check = s: each g.absolutePath (splitOn ":" s);
      list = true;
      specifiers = "path";
    };
    exec_input_text = {
      check = str.quoteError {
        cunescape = true;
        quotes = false;
      };
      list = true;
      specifiers = "any";
    };
    exec_input_data = list g.base64;
    set_status = list (
      s:
      each (
        w:
        if g.isNumber w then
          g.intBetween 0 255 w
        else if elem w schema.exitStatuses || signal w == null then
          null
        else
          "expected an exit status (0-255 or a name such as TEMPFAIL) or a signal"
      ) (words s)
    );
    pid_file = {
      check =
        s:
        firstError [
          (g.pathSafe s)
          (g.notApiPath s)
        ];
      specifiers = "path";
    };
    bus_name = {
      check =
        s:
        expect "a D-Bus well-known name such as org.example.Service" (
          matches "[A-Za-z_-][A-Za-z0-9_-]*([.][A-Za-z_-][A-Za-z0-9_-]*)+" s && builtins.stringLength s <= 255
        );
      specifiers = "any";
      empty = false;
    };
    fdname = {
      check = g.fdName;
      specifiers = "any";
    };
    open_file = list (
      s:
      firstError [
        (str.quoteError {
          cunescape = true;
          quotes = false;
        } s)
        (if s == "/" then "needs a file name" else null)
        (if matches ".*\\\\[abfnrtv].*" s then "path must not contain control characters" else null)
        (openFile s)
      ]
    );
    luo_sessions = list (
      s:
      each (w: expect "a session name" (matches "[!-9;-~]+" w && !(matches ".*[*?\"'[].*" w))) (words s)
    );
    reboot_parameter = {
      check = s: expect "ASCII text" (matches "[ -~\t]*" s);
      specifiers = "any";
    };

    # --- Users
    user_group_compat = {
      check = g.userName;
      specifiers = "any";
    };
    user_group_strv_compat = {
      check = s: each g.userName (words s);
      list = true;
      specifiers = "any";
    };

    # --- Files and directories
    namespace_path_strv = {
      check = eachQuoted (w: g.absolutePath (elemAt (match "-?[+]?(.*)" w) 0));
      list = true;
      specifiers = "path";
    };
    bind_paths = {
      check = eachQuoted (
        fields "SOURCE[:DESTINATION[:rbind|norbind]]" [
          (p: g.absolutePath (removePrefix "-" p))
          g.absolutePath
          (optional (
            member "option" [
              "rbind"
              "norbind"
            ]
          ))
        ]
      );
      list = true;
      specifiers = "path";
    };
    temporary_filesystems = {
      check = eachQuoted (w: g.absolutePath (head (splitOn ":" w)));
      list = true;
      specifiers = "path";
      unchecked = "mount options";
    };
    exec_directories = {
      check =
        s:
        firstError [
          (str.quoteError { cunescape = true; } s)
          (eachQuoted directoryEntry s)
        ];
      list = true;
      specifiers = "name";
    };
    exec_quota = value (s: if s == "off" || g.isPercent s then null else g.size s);
    path_spec = {
      check = g.absolutePath;
      list = true;
      specifiers = "path";
    };
    mount_node = text;
    xattr = {
      check = s: expect "user.NAME=VALUE" (matches "user[.][^=]+=.*" s);
      list = true;
      specifiers = "any";
    };
    root_image_options = {
      check =
        s:
        firstError [
          (str.quoteError { cunescape = true; } s)
          (eachQuoted (w: imageOptions (splitOn ":" w)) s)
        ];
      list = true;
      specifiers = "any";
      unchecked = "mount options";
    };
    mount_images = images // {
      check = eachQuoted (
        w:
        let
          fs = splitOn ":" w;
        in
        firstError [
          (g.absolutePath (removePrefix "-" (head fs)))
          (if length fs < 2 then "expected SOURCE:DESTINATION" else g.absolutePath (elemAt fs 1))
          (imageOptions (lib.drop 2 fs))
        ]
      );
    };
    extension_images = images;
    image_policy = imagePolicy;
    exec_root_hash = value (
      s:
      if hasPrefix "/" s then
        g.absolutePath s
      else
        expect "an absolute path or a hex-encoded hash of at least 16 bytes" (
          matches "([0-9a-fA-F]{2}){16,}" s
        )
    );
    exec_root_hash_sig = value (
      s:
      if hasPrefix "/" s then
        g.absolutePath s
      else
        expect "an absolute path or base64:DATA" (hasPrefix "base64:" s)
    );

    # --- Credentials
    set_credential = {
      check =
        s: if matches "[^:]*:.+" s then g.credentialName (head (splitOn ":" s)) else "expected NAME:VALUE";
      list = true;
      specifiers = "any";
    };
    load_credential = {
      check =
        s:
        let
          m = match "([^:]*)(:(.*))?" s;
          p = elemAt m 2;
        in
        firstError [
          (g.credentialName (elemAt m 0))
          (
            if p == null || p == "" then
              null
            else if hasPrefix "/" p then
              firstError [
                (g.absolutePath p)
                (if lib.hasInfix "//" p then "path must not contain `//`" else null)
              ]
            else
              g.credentialName p
          )
        ];
      list = true;
      specifiers = "path";
    };
    import_credential = {
      check = fields "GLOB[:NAME]" [
        (
          s:
          let
            name = lib.removeSuffix "*" s;
          in
          if s == "*" then
            null
          else if matches ".*[]*?[].*" name then
            "only a single `*` at the end is allowed"
          else
            g.credentialName name
        )
        (optional g.credentialName)
      ];
      list = true;
      specifiers = "any";
    };

    # --- Logging
    log_extra_fields = {
      check =
        s:
        firstError [
          (str.quoteError { cunescape = true; } s)
          (each (w: expect "FIELD=value, with an upper case field name" (matches "[A-Z][A-Z0-9_]*=.*" w)) (
            str.quotedWords s
          ))
        ];
      list = true;
      specifiers = "any";
    };
    log_filter_patterns = {
      check = inverted (s: expect "a pattern" (s != ""));
      list = true;
      unchecked = "PCRE2 syntax";
    };
    log_namespace = {
      check = s: expect "a log namespace name" (g.isFileName s && matches "[A-Za-z0-9:_.@-]+" s);
      specifiers = "any";
    };

    # --- Sandboxing
    capability_set = list (inverted (eachQuoted capability));
    exec_secure_bits = value (
      s:
      each (member "secure bit" (
        builtins.concatMap
          (b: [
            b
            "${b}-locked"
          ])
          (
            [
              "keep-caps"
              "no-setuid-fixup"
              "noroot"
              "no-cap-ambient-raise"
            ]
            ++ (
              if schema.version >= 258 then
                [
                  "exec-restrict-file"
                  "exec-deny-interactive"
                ]
              else
                [ ]
            )
          )
      )) (words s)
    );
    address_families = list (
      s:
      if s == "none" then
        null
      else
        inverted (g.eachQuotedOrComma (
          w:
          let
            name = lib.toUpper w;
          in
          # The AF_ prefix is optional since systemd 263.
          if schema.version >= 263 && elem "AF_${name}" vocab.addressFamilies then
            null
          else
            member "address family" vocab.addressFamilies name
        )) s
    );
    io_uring_filter = list (
      inverted (g.eachQuotedOrComma (member "io_uring operation" schema.enums.io_uring_filter.values))
    );
    namespace_flags = namespaceFlags;
    "namespace_flags:delegate" = namespaceFlags // {
      check =
        s:
        if !(hasPrefix "~" s) && elem "user" (words s) then
          "the user namespace cannot be delegated"
        else
          namespaceFlags.check s;
    };
    restrict_namespaces = namespaceFlags;
    syscall_filter = list (
      s:
      firstError [
        (inverted (s: each syscall (g.wordsOrComma s)) s)
        (
          if !(hasPrefix "~" s) && matches ".*:[^k].*" s then
            "only deny lists (starting with `~`) can give an errno per system call"
          else
            null
        )
      ]
    );
    syscall_log = list (
      inverted (
        s:
        each (w: if lib.hasInfix ":" w then "cannot take an errno here" else syscall w) (g.wordsOrComma s)
      )
    );
    syscall_errno = value errno;
    syscall_archs = list (eachQuoted (member "architecture" architectures));
    restrict_filesystems = {
      check = inverted (
        g.eachQuotedOrComma (
          w: if hasPrefix "@" w then member "file system group" vocab.filesystemGroups w else null
        )
      );
      list = true;
      unchecked = "names of individual file systems";
    };
    exec_selinux_context = { };
    exec_apparmor_profile = text;
    exec_smack_process_label = text;
    bpf_delegate_commands = bpfDelegate;
    bpf_delegate_maps = bpfDelegate;
    bpf_delegate_programs = bpfDelegate;
    bpf_delegate_attachments = bpfDelegate;

    # --- Scheduling
    exec_coredump_filter = list (
      s:
      each (
        w:
        if matches "[+]?(0x)?[0-9a-fA-F]{1,16}" w then
          null
        else
          member "core dump mapping type" [
            "default"
            "all"
            "private-anonymous"
            "shared-anonymous"
            "private-file-backed"
            "shared-file-backed"
            "elf-headers"
            "private-huge"
            "shared-huge"
            "private-dax"
            "shared-dax"
          ] w
      ) (words s)
    );
    exec_cpu_affinity = {
      check = s: if s == "numa" then null else g.cpuSet s;
      list = true;
      specifiers = "any";
    };
    numa_mask = value (s: if s == "all" then null else g.cpuSet s);
    allowed_cpuset = {
      check = g.cpuSet;
      specifiers = "any";
      list = true;
    };
    unit_cpu_set = {
      check = g.cpuSet;
      specifiers = "any";
      list = true;
    };

    # --- Resource control
    cg_weight = value weight;
    cg_cpu_weight = value (s: if s == "idle" then null else weight s);
    cpu_shares = value (g.intBetween 2 262144);
    cpu_quota = value (
      s:
      expect "a percentage greater than zero such as 50% or 200%" (
        g.isPercentUnbounded s && !(matches "[+]?0+([.]0+)?[%‰‱]+" s)
      )
    );
    memory_limit = value (g.sizeOrPercentOrInfinity { zero = false; });
    "memory_limit:zero" = value (g.sizeOrPercentOrInfinity { zero = true; });
    tasks_max = value (
      s:
      if s == "infinity" || g.isPercent s then
        null
      else
        firstError [
          (expect "a positive integer, a percentage or infinity" (g.isNumber s && str.toInt s != 0))
          (if g.isLimit s then null else "too large")
        ]
    );
    device_allow = {
      check =
        s:
        let
          m = match "([^ \t]+)([ \t]+([^ \t]+))?" s;
        in
        if m == null then
          "expected a device and optional access such as `/dev/null rw`"
        else
          firstError [
            (expect "a device node such as /dev/null, or char-GROUP / block-GROUP" (
              matches "/dev/.+|/run/systemd/inaccessible/(chr|blk)|(char|block)-.+" (elemAt m 0)
            ))
            (expect "access made up of r, w and m" (elemAt m 2 == null || matches "[rwm]+" (elemAt m 2)))
          ];
      list = true;
      specifiers = "path";
    };
    io_device_weight = {
      check = perDevice weight;
      list = true;
      specifiers = "path";
    };
    io_device_latency = {
      check = perDevice g.time;
      list = true;
      specifiers = "path";
    };
    io_limit = {
      check = perDevice (
        s: if s == "infinity" then null else g.sizeOrPercentOrInfinity { zero = false; } s
      );
      list = true;
      specifiers = "path";
    };
    blockio_weight = value (g.intBetween 10 1000);
    blockio_device_weight = {
      check = perDevice (g.intBetween 10 1000);
      list = true;
      specifiers = "path";
    };
    blockio_bandwidth = {
      check = perDevice g.siSize;
      list = true;
      specifiers = "path";
    };
    delegate = list (s: if g.isBoolean s then null else eachQuoted (member "controller" controllers) s);
    delegate_subgroup = value (s: expect "a control group name" (matches "[^/_.][^/]*" s));
    disable_controllers = list (eachQuoted (member "controller" controllers));
    in_addr_prefixes = list (s: each g.ipPrefix (words s));
    ip_filter_bpf_progs = {
      check = g.absolutePath;
      list = true;
      specifiers = "path";
    };
    bpf_foreign_program = {
      check =
        s:
        let
          m = match "([a-z0-9_]+):(.*)" s;
        in
        if m == null then
          "expected TYPE:/path/to/pinned/program"
        else
          firstError [
            (member "BPF attach type" [
              "ingress"
              "egress"
              "sock_create"
              "sock_ops"
              "device"
              "bind4"
              "bind6"
              "connect4"
              "connect6"
              "post_bind4"
              "post_bind6"
              "sendmsg4"
              "sendmsg6"
              "sysctl"
              "recvmsg4"
              "recvmsg6"
              "getsockopt"
              "setsockopt"
            ] (elemAt m 0))
            (g.absolutePath (elemAt m 1))
          ];
      list = true;
      specifiers = "path";
    };
    cgroup_socket_bind = list (
      s:
      let
        m = match "((ipv4|ipv6)(:|$))?((tcp|udp)(:|$))?([+]?(0x[0-9a-fA-F]+|[0-9]+)(-([0-9]+))?|any)?" s;
        lo = elemAt m 7;
        hi = elemAt m 9;
      in
      firstError [
        (expect "[ipv4|ipv6:][tcp|udp:][PORT|LOW-HIGH|any]" (m != null && !(lib.hasSuffix ":" s)))
        (if lo == null then null else g.intBetween 0 65535 lo)
        (if hi == null then null else g.intBetween 0 65535 hi)
        (if hi != null && str.toInt hi < str.toInt lo then "port range is reversed" else null)
      ]
    );
    restrict_network_interfaces = networkInterfaces;
    bind_network_interface = {
      check = g.ifname { alternative = true; };
      specifiers = "any";
    };
    cgroup_nft_set = {
      check = eachQuoted (
        w:
        expect "SOURCE:FAMILY:TABLE:SET, where SOURCE is cgroup, user or group" (
          matches "(cgroup|user|group):(arp|bridge|inet|ip|ip6|netdev):[A-Za-z][A-Za-z0-9/\\_.]*:[A-Za-z][A-Za-z0-9/\\_.]*" w
        )
      );
      list = true;
    };
    managed_oom_mem_pressure_limit = value (s: expect "a percentage from 0% to 100%" (g.isPercent s));
    managed_oom_mem_pressure_duration_sec = value (
      s:
      firstError [
        (g.time s)
        (expect "at least 1s and less than infinity" (
          !(matches "0*([.][0-9]+)? *(s|sec|seconds?)?|0+ *[a-z]*|infinity|[0-9]{1,3} *(ms|msec)|[0-9]{1,6} *(us|usec)" s)
        ))
      ]
    );
    managed_oom_rules = list (eachQuoted (w: expect "the name of an oomd rule file" (g.isFileName w)));
    "rlimit:time" = required (rlimit {
      check = g.time;
      amount = seconds';
    });
    "rlimit:usec" = required (rlimit {
      check = g.usec;
      amount = g.timeSum g.usecUnits;
    });
    "rlimit:size" = required (rlimit {
      check = s: if s == "infinity" then null else g.limitedSize s;
      amount = g.sizeSum 1024;
    });
    "rlimit:number" = required (rlimit {
      check =
        s:
        if s == "infinity" then
          null
        else
          firstError [
            (expect "a non-negative integer or infinity" (g.isNumber s))
            (if g.isLimit s then null else "too large")
          ];
      amount = number;
    });
    # Nice levels from 19 to -20 are limits from 1 to 40.
    "rlimit:nice" = required (rlimit {
      check =
        s:
        if hasPrefix "+" s then
          g.intBetween 0 19 (removePrefix "+" s)
        else if hasPrefix "-" s then
          g.intBetween (-20) 0 s
        else
          g.intBetween 0 40 s;
      amount =
        s:
        str.u64.fromInt (
          if hasPrefix "+" s then
            20 - str.toInt s
          else if hasPrefix "-" s then
            20 + str.toInt (removePrefix "-" s)
          else
            str.toInt s
        );
    });

    # --- Activation
    socket_bindtodevice = {
      check = s: if s == "*" then null else g.ifname { alternative = false; } s;
      specifiers = "any";
    };
    "socket_listen:address" = {
      check = g.socketAddress;
      list = true;
      specifiers = "any";
    };
    "socket_listen:path" = {
      check =
        s:
        firstError [
          (g.absolutePath s)
          (g.notApiPath s)
        ];
      list = true;
      specifiers = "path";
    };
    "socket_listen:special" = {
      check = g.absolutePath;
      list = true;
      specifiers = "path";
    };
    "socket_listen:netlink" = {
      check =
        s:
        expect "a netlink family and optional group, such as `kobject-uevent 1`" (
          matches "[^ \t]+([ \t]+[0-9]+)?" s
          && (
            elem (head (words s)) vocab.netlinkFamilies || g.intBetween 0 2147483647 (head (words s)) == null
          )
        );
      list = true;
      specifiers = "any";
    };
    "timer:calendar" = {
      check = g.calendar;
      list = true;
      specifiers = "any";
    };
    "timer:span" = {
      check = g.time;
      list = true;
      specifiers = "any";
    };
  }
)
// {
  # Directives systemd still recognises only to say they no longer do anything.
  removed = defaults // {
    check = _: "has been removed from systemd and is ignored";
  };
}
