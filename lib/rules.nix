# Checks that span directives, ported from the *_verify() and *_load()
# functions in systemd's src/core. A unit failing one of the `errors` is
# refused by systemd at load time; `warnings` are things it logs and ignores.
{ lib }:
let
  str = import ./strings.nix { inherit lib; };
  inherit (builtins) elem length;
  inherit (lib) optional;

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
in
{
  name,
  type,
  # get SECTION NAME -> effective assignments, after resets
  get,
  escapePath,
}:
let
  has = s: n: get s n != [ ];
  one =
    s: n: default:
    if has s n then lib.last (get s n) else default;
  flag = s: n: has s n && isTrue (one s n "no");

  execStart = get "Service" "ExecStart";
  successAction = one "Unit" "SuccessAction" "none" != "none";
  serviceType = one "Service" "Type" (
    if has "Service" "BusName" then
      "dbus"
    else if execStart != [ ] then
      "simple"
    else
      "oneshot"
  );
  oneshot = serviceType == "oneshot";

  # A terminal from the PTY broker (systemd 263) has no device path, so it
  # can't be mixed with ordinary ones.
  stdio = map (n: one "Service" n "") [
    "StandardInput"
    "StandardOutput"
    "StandardError"
  ];
  broker = lib.any (lib.hasPrefix "broker") stdio;

  mountName =
    section: suffix:
    let
      where = one section "Where" null;
      expected = "${escapePath where}.${suffix}";
    in
    if where == null then
      [ "[${section}] Where= is required" ]
    else if lib.hasInfix "%" where then
      [ ]
    else
      optional (
        expected != name
      ) "[${section}] Where=${where} requires the unit to be named `${expected}`";

  rules = {
    service = {
      errors =
        optional (
          execStart == [ ] && !has "Service" "ExecStop" && !successAction
        ) "[Service] needs ExecStart=, ExecStop= or [Unit] SuccessAction="
        ++ optional (
          !oneshot && execStart == [ ] && (has "Service" "ExecStop" || successAction)
        ) "[Service] ExecStart= is required unless Type=oneshot"
        ++ optional (
          execStart == [ ] && has "Service" "ExecStop" && !successAction && !flag "Service" "RemainAfterExit"
        ) "[Service] without ExecStart= needs RemainAfterExit=yes"
        ++ optional (
          !oneshot && length execStart > 1
        ) "[Service] has ${toString (length execStart)} ExecStart= commands, which only Type=oneshot allows"
        ++ optional (
          oneshot
          && elem (one "Service" "Restart" "no") [
            "always"
            "on-success"
          ]
        ) "[Service] Restart=${one "Service" "Restart" "no"} is not allowed with Type=oneshot"
        ++ optional (
          oneshot && one "Service" "ExitType" "main" == "cgroup"
        ) "[Service] ExitType=cgroup is not allowed with Type=oneshot"
        ++ optional (
          serviceType == "dbus" && !has "Service" "BusName"
        ) "[Service] Type=dbus requires BusName="
        ++ optional (
          serviceType == "forking" && flag "Service" "PrivatePIDs"
        ) "[Service] PrivatePIDs= is not supported with Type=forking"
        ++ optional (broker && has "Service" "TTYPath") "[Service] TTYPath= cannot be combined with broker"
        ++
          optional (broker && lib.any (lib.hasPrefix "tty") stdio)
            "[Service] tty and broker cannot be combined in StandardInput=, StandardOutput= and StandardError=";
      warnings =
        optional (
          oneshot && one "Service" "RuntimeMaxSec" "infinity" != "infinity"
        ) "[Service] RuntimeMaxSec= has no effect with Type=oneshot; use TimeoutStartSec="
        ++ optional (
          has "Service" "RuntimeRandomizedExtraSec" && !has "Service" "RuntimeMaxSec"
        ) "[Service] RuntimeRandomizedExtraSec= has no effect without RuntimeMaxSec="
        ++ optional (
          one "Service" "RestartSteps" "0" != "0" && !has "Service" "RestartMaxDelaySec"
        ) "[Service] RestartSteps= has no effect without RestartMaxDelaySec="
        ++ optional (
          has "Service" "RestartMaxDelaySec" && one "Service" "RestartSteps" "0" == "0"
        ) "[Service] RestartMaxDelaySec= has no effect without RestartSteps="
        ++ optional (
          has "Service" "RestartSec" && one "Service" "Restart" "no" == "no"
        ) "[Service] RestartSec= has no effect without Restart="
        ++ optional (
          has "Service" "USBFunctionDescriptors" != has "Service" "USBFunctionStrings"
        ) "[Service] USBFunctionDescriptors= and USBFunctionStrings= must be set together";
    };

    socket =
      let
        listens = lib.concatMap (get "Socket") [
          "ListenStream"
          "ListenDatagram"
          "ListenSequentialPacket"
          "ListenFIFO"
          "ListenNetlink"
          "ListenSpecial"
          "ListenMessageQueue"
          "ListenUSBFunction"
        ];
        accept = flag "Socket" "Accept";
      in
      {
        errors =
          optional (listens == [ ]) "[Socket] needs at least one Listen directive, such as ListenStream="
          ++ optional (
            accept && has "Socket" "Service"
          ) "[Socket] Service= cannot be combined with Accept=yes"
          ++ optional (
            one "Socket" "MaxConnections" "64" == "0"
          ) "[Socket] MaxConnections= must be at least 1"
          ++ optional (
            accept
            && has "Socket" "DeferTrigger"
            && !elem (lib.toLower (one "Socket" "DeferTrigger" "no")) [
              "no"
              "0"
              "n"
              "false"
              "f"
              "off"
            ]
          ) "[Socket] DeferTrigger= cannot be combined with Accept=yes"
          ++ optional (
            accept
            && lib.any (has "Socket") [
              "ListenDatagram"
              "ListenFIFO"
              "ListenSpecial"
              "ListenMessageQueue"
              "ListenNetlink"
              "ListenUSBFunction"
            ]
          ) "[Socket] Accept=yes only works with ListenStream= and ListenSequentialPacket=";
        warnings = [ ];
      };

    timer = {
      errors = optional (
        !lib.any (has "Timer") [
          "OnCalendar"
          "OnActiveSec"
          "OnBootSec"
          "OnStartupSec"
          "OnUnitActiveSec"
          "OnUnitInactiveSec"
        ]
        && !flag "Timer" "OnClockChange"
        && !flag "Timer" "OnTimezoneChange"
      ) "[Timer] needs at least one trigger, such as OnCalendar= or OnBootSec=";
      warnings = optional (
        flag "Timer" "Persistent" && !has "Timer" "OnCalendar"
      ) "[Timer] Persistent= only affects OnCalendar= triggers";
    };

    path = {
      errors = optional (
        !lib.any (has "Path") [
          "PathExists"
          "PathExistsGlob"
          "PathChanged"
          "PathModified"
          "DirectoryNotEmpty"
        ]
      ) "[Path] needs at least one path to watch, such as PathChanged=";
      warnings = [ ];
    };

    mount = {
      errors = optional (!has "Mount" "What") "[Mount] What= is required" ++ mountName "Mount" "mount";
      warnings = [ ];
    };
    automount = {
      errors = mountName "Automount" "automount";
      warnings = [ ];
    };
    swap = {
      errors =
        let
          what = one "Swap" "What" null;
          expected = "${escapePath what}.swap";
        in
        if what == null then
          [ "[Swap] What= is required" ]
        else
          optional (
            lib.hasPrefix "/" what && !lib.hasInfix "%" what && expected != name
          ) "[Swap] What=${what} requires the unit to be named `${expected}`";
      warnings = [ ];
    };
  };
in
rules.${type} or {
  errors = [ ];
  warnings = [ ];
}
