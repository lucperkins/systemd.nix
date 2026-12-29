# Pure evaluation tests. Run on any platform.
{ lib, pkgs }:
let
  s = import ../lib { inherit lib; };
  conditionValues = import ./condition-values.nix;

  service = extra: {
    Service = {
      ExecStart = "/bin/x";
    }
    // extra;
  };
  errorsOf = name: settings: (s.checkUnit name settings).errors;
  # The text of a one-directive service, minus the boilerplate.
  line = n: v: (s.checkDirective "Service" n v).lines;

  evalModule =
    configs:
    (lib.evalModules {
      modules = [ { options.units = lib.mkOption { type = s.types.units; }; } ] ++ configs;
    }).config.units;

  # The report of evaluating modules, as data.
  inspect = modules: (lib.evalModules { modules = [ s.module ] ++ modules; }).config.problems;
  reportOf =
    modules:
    let
      p = inspect modules;
    in
    map (
      e:
      "${e.unit}: ${e.message}"
      + lib.optionalString (e.files != [ ]) " (${lib.concatStringsSep ", " e.files})"
    ) p.errors
    ++ map (m: "assertion: ${m}") p.assertions;
  problems = units: reportOf [ { inherit units; } ];

  tests = {
    testEveryParserHasAValidator = {
      expr = lib.genAttrs (map toString s.supportedVersions) (
        v: (s.forVersion (lib.toInt v)).internal.schema.missing
      );
      expected = lib.genAttrs (map toString s.supportedVersions) (_: [ ]);
    };

    testRendering = {
      expr =
        (s.mkUnit "hello.service" {
          Unit.After = [
            "network.target"
            "dbus.socket"
          ];
          Service = {
            Type = "oneshot";
            ExecStart = [
              "/bin/a"
              "/bin/b"
            ];
            PrivateTmp = true;
            User = null;
            CapabilityBoundingSet = [ ];
            Environment.GREETING = "100% \"hi\"";
          };
          Install.WantedBy = "multi-user.target";
          X-Mine.Anything = 1;
        }).text;
      expected = ''
        [Unit]
        After=network.target
        After=dbus.socket

        [Service]
        CapabilityBoundingSet=
        Environment="GREETING=100%% \"hi\""
        ExecStart=/bin/a
        ExecStart=/bin/b
        PrivateTmp=yes
        Type=oneshot

        [Install]
        WantedBy=multi-user.target

        [X-Mine]
        Anything=1
      '';
    };

    testExec = {
      expr = s.exec {
        argv = [
          "/bin/echo"
          "a b"
          "$HOME"
          "50%"
          ";"
          "q\"uote"
          ""
        ];
        ignoreFailure = true;
      };
      expected = ''-/bin/echo "a b" $$HOME 50%% ";" "q\"uote" ""'';
    };

    testScript = {
      expr =
        let
          path = s.script {
            inherit pkgs;
            name = "hi";
            text = "echo hi";
          };
        in
        {
          file = baseNameOf path;
          # A plain path, so it can go through `exec` unchanged.
          composes =
            s.exec [
              path
              "50%"
            ] == "${path} 50%%";
          rejected = errorsOf "a.service" (service {
            ExecStart = path;
          });
        };
      expected = {
        file = "hi";
        composes = true;
        rejected = [ ];
      };
    };

    testReportsEveryError = {
      expr = errorsOf "a.service" {
        Unit.Descriptoin = "x";
        Service = {
          ExecStart = "/bin/x";
          RestartSec = "banana";
          StartLimitBurst = "x";
          JobTimeoutSec = 5;
        };
      };
      expected = [
        "[Service] JobTimeoutSec=: belongs in [Unit], not [Service]"
        "[Service] RestartSec=: `banana`: expected a time span such as 30s, 1h 30min or infinity"
        "[Service] StartLimitBurst=: `x`: expected an integer from 0 to 4294967295"
        "[Unit] Descriptoin=: unknown directive; did you mean `Description=`?"
      ];
    };

    testConditions = {
      expr = errorsOf "a.service" (
        service { }
        // {
          Unit = {
            ConditionVirtualization = [
              "!container"
              "|vm"
              "bogus"
            ];
            ConditionArchitecture = "aarch64";
            AssertSecurity = "selinuxx";
            ConditionMemoryPressure = [
              "user.slice:50%/1min"
              "user.service:50%"
            ];
            ConditionControlGroupController = [
              "cpu memory"
              "cpu memry"
            ];
            ConditionKernelCommandLine = "anything=goes";
          };
        }
      );
      expected = [
        "[Unit] AssertSecurity=: `selinuxx`: expected one of selinux, smack, apparmor, audit, ima, tomoyo, uefi-secureboot, tpm2, cvm, measured-uki, measured-os"
        "[Unit] ConditionArchitecture=: `aarch64`: unknown architecture; did you mean `arm64`?"
        "[Unit] ConditionControlGroupController=: `cpu memry`: `memry`: expected one of cpu, cpuacct, cpuset, io, blkio, memory, devices, pids, bpf-firewall, bpf-devices, bpf-foreign, bpf-socket-bind, bpf-restrict-network-interfaces, bpf-bind-network-interface"
        "[Unit] ConditionMemoryPressure=: `user.service:50%`: expected the name of a slice unit"
        "[Unit] ConditionVirtualization=: `bogus`: unknown kind of virtualization"
      ];
    };
    # Nix's own integers are signed, and fail to evaluate when they overflow.
    testOverflow = {
      expr = errorsOf "a.service" (service {
        TimeoutStopSec = "584500y 100y";
        TimeoutStartSec = "584541y";
        RuntimeMaxSec = "99999999999999999999999";
        MemoryMax = "16E";
        MemoryHigh = "15E 1023P";
        LimitNOFILE = "18446744073709551615";
        LimitNPROC = "18446744073709551614";
        TasksMax = "0xffffffffffffffff";
      });
      expected = [
        "[Service] LimitNOFILE=: `18446744073709551615`: too large"
        "[Service] MemoryMax=: `16E`: too large"
        "[Service] RuntimeMaxSec=: `99999999999999999999999`: too long; write `infinity` for no limit"
        "[Service] TasksMax=: `0xffffffffffffffff`: too large"
        "[Service] TimeoutStopSec=: `584500y 100y`: too long; write `infinity` for no limit"
      ];
    };

    testSoftAboveHard = {
      expr = errorsOf "a.service" (service {
        LimitAS = "2G:1G";
        LimitCORE = "1024K:1M";
        LimitCPU = "2h:1h";
        LimitRTTIME = "2ms:1000";
        LimitNICE = "+5:+10";
        LimitNOFILE = "infinity:1024";
        LimitNPROC = "1024:infinity";
      });
      expected = map (l: "[Service] ${l}: the soft limit is higher than the hard limit") [
        "LimitAS=: `2G:1G`"
        "LimitCPU=: `2h:1h`"
        "LimitNICE=: `+5:+10`"
        "LimitNOFILE=: `infinity:1024`"
        "LimitRTTIME=: `2ms:1000`"
      ];
    };

    # Every condition and assert, in every version that has it.
    testConditionValues = {
      expr = lib.concatMap (
        version:
        let
          v = s.forVersion version;
          wrong =
            name: values: accept:
            lib.filter (value: ((v.checkDirective "Unit" name value).errors == [ ]) != accept) values;
        in
        lib.concatLists (
          lib.mapAttrsToList (
            name: values:
            lib.concatMap
              (
                directive:
                map (value: "${toString version}: ${directive}=${value}") (
                  wrong directive (values.good or [ ]) true
                  ++ wrong directive (values.bad or [ ] ++ values.silent or [ ]) false
                )
              )
              (
                lib.filter (d: v.schema.sections.Unit ? ${d}) [
                  "Condition${name}"
                  "Assert${name}"
                ]
              )
          ) conditionValues
        )
      ) s.supportedVersions;
      expected = [ ];
    };
    # Nothing is missing from condition-values.nix, and only free text and
    # patterns go without values that we reject.
    testConditionCoverage = {
      expr =
        let
          names = lib.unique (
            lib.concatMap (
              version:
              map (lib.removePrefix "condition:") (
                lib.filter (lib.hasPrefix "condition:") (lib.attrValues (s.forVersion version).schema.sections.Unit)
              )
            ) s.supportedVersions
          );
        in
        {
          missing = lib.filter (n: !(conditionValues ? ${n})) names;
          unknown = lib.filter (n: !(lib.elem n names)) (lib.attrNames conditionValues);
          onlyGood = lib.attrNames (lib.filterAttrs (_: v: !(v ? bad || v ? silent)) conditionValues);
        };
      expected = {
        missing = [ ];
        unknown = [ ];
        onlyGood = [
          "Host"
          "KernelCommandLine"
          "MachineTag"
        ];
      };
    };
    testCPUFeatureArchitecture = {
      expr =
        lib.concatMap
          (
            version:
            map
              (
                value:
                ((s.forVersion version).checkDirective "Unit" "AssertCPUFeature" value).errors == [ ]
                && ((s.forVersion version).checkDirective "Unit" "ConditionCPUFeature" value).errors == [ ]
              )
              [
                "x86-64.avx2"
                "arm64.sve"
                "arm64.avx2"
                "aarch64.sve"
                "riscv64.v"
              ]
          )
          [
            261
            262
          ];
      expected = [
        false
        false
        false
        false
        false
        true
        true
        false
        false
        false
      ];
    };
    testUncheckedConditions = {
      expr = lib.filter (lib.hasPrefix "condition:") (lib.attrNames s.schema.unchecked);
      expected = [ ];
    };

    testNewerDirective = {
      expr = (s.forVersion 255).checkUnit "a.service" (service {
        PrivatePIDs = true;
      });
      expected.errors = [
        "[Service] PrivatePIDs=: needs systemd 257 or later (validating against 255)"
      ];
    };

    # Accepted since systemd 263, and refused by it since then.
    testChangedIn263 = {
      expr =
        let
          ok =
            version: section: name: v:
            ((s.forVersion version).checkDirective section name v).errors == [ ];
        in
        map
          (
            args:
            map (version: ok version args.section args.name args.value) [
              262
              263
            ]
          )
          [
            {
              section = "Service";
              name = "RestrictAddressFamilies";
              value = "INET,INET6";
            }
            {
              section = "Socket";
              name = "SocketProtocol";
              value = "mptcp-auto";
            }
            {
              section = "Service";
              name = "StandardOutput";
              value = "broker-log";
            }
            {
              section = "Service";
              name = "CPUQuota";
              value = "050%";
            }
            {
              section = "Service";
              name = "StateDirectory";
              value = "foo:private/foo";
            }
            {
              section = "Unit";
              name = "Description";
              value = "a\tb";
            }
          ];
      expected = [
        [
          false
          true
        ]
        [
          false
          true
        ]
        [
          false
          true
        ]
        [
          true
          false
        ]
        [
          true
          false
        ]
        [
          true
          false
        ]
      ];
    };
    testNewIn263 = {
      expr = errorsOf "a.service" {
        Unit.Tags = [
          "company.role=web"
          "-bad"
        ];
        Service = {
          ExecStart = "/bin/x";
          IOUringFilter = "~openat opneat2";
        };
      };
      expected = [
        "[Service] IOUringFilter=: `~openat opneat2`: `opneat2`: unknown io_uring operation; did you mean `openat2`?"
        "[Unit] Tags=: `-bad`: expected a tag such as company.role=web, made up of letters, digits, `-`, `.` and `=`"
      ];
    };
    testBrokerAndTty = {
      expr = errorsOf "a.service" (service {
        StandardInput = "tty";
        StandardOutput = "broker";
      });
      expected = [
        "[Service] tty and broker cannot be combined in StandardInput=, StandardOutput= and StandardError="
      ];
    };

    # systemd joins these into one line, and so do we.
    testContinuationLines = {
      expr = line "ExecStart" ''
        /bin/x \
          --a \
          # comment
          "b c"
      '';
      expected = [ "/bin/x  --a  \"b c\"" ];
    };

    # Every way to get a second directive out of one value or name.
    testLineBreakInjection = {
      expr = map (u: (s.checkUnit "a.service" (service { } // u)).errors != [ ]) [
        { Unit.Description = "x\nOnFailure=evil.service"; }
        { Unit.Description = "x\\\\\nOnFailure=evil.service"; }
        { Unit.Description = "x\\\n# y\\\nz\nOnFailure=evil.service"; }
        { Unit.Description = "x\rOnFailure=evil.service"; }
        { Unit.Description = "x\\"; }
        { Unit.X-A = "x\nOnFailure=evil.service"; }
        { Unit."X-A=1\nOnFailure" = "evil.service"; }
        { X-Mine.A = "x\n[Service]\nUser=root"; }
        { X-Mine."A=1\n[Service]\nUser" = "root"; }
        { "X-A]\n[Service".User = "root"; }
      ];
      expected = lib.genList (_: true) 10;
    };

    testNewlineInjection = {
      expr = errorsOf "a.service" {
        Unit.Description = "x\n[Service]\nUser=root";
        Service.ExecStart = "/x";
      };
      expected = [
        "[Unit] Description=: `x\n[Service]\nUser=root`: contains a newline, which would end the directive"
      ];
    };
    testTrailingBackslash = {
      expr = lib.length (
        errorsOf "a.service" (service {
          SyslogIdentifier = "x\\";
        })
      );
      expected = 1;
    };
    testEscapedTrailingBackslash = {
      expr = errorsOf "a.service" (service {
        SyslogIdentifier = "x\\\\";
      });
      expected = [ ];
    };

    # Both found by checking the units systemd itself ships.
    testDefaultInstance = {
      expr = errorsOf "getty@.service" {
        Service.ExecStart = "/bin/x %i";
        Install.DefaultInstance = "tty1";
      };
      expected = [ ];
    };
    testListenSpecialInDev = {
      expr = errorsOf "rfkill.socket" { Socket.ListenSpecial = "/dev/rfkill"; };
      expected = [ ];
    };

    testScalarList = {
      expr = errorsOf "a.service" (service {
        Restart = [
          "no"
          "always"
        ];
      });
      expected = [
        "[Service] Restart=: takes a single value, but got a list of 2 (systemd would use only the last)"
      ];
    };

    testMountName = {
      expr = errorsOf "data.mount" {
        Mount = {
          What = "/dev/sda";
          Where = "/data/my-disk";
        };
      };
      expected = [
        "[Mount] Where=/data/my-disk requires the unit to be named `data-my\\x2ddisk.mount`"
      ];
    };
    testEscapePath = {
      expr = map s.escapePath [
        "/"
        "/a//b/"
        "/.hidden"
        "/a b"
      ];
      expected = [
        "-"
        "a-b"
        "\\x2ehidden"
        "a\\x20b"
      ];
    };

    testResetClearsEarlierCommands = {
      expr = errorsOf "a.service" {
        Service.ExecStart = [
          "/a"
          ""
          "/b"
        ];
      };
      expected = [ ];
    };
    testDropInMayBePartial = {
      expr = (s.mkDropIn "nginx.service" { Service.MemoryMax = "1G"; }).text;
      expected = "[Service]\nMemoryMax=1G\n";
    };
    testUnknownSpecifier = {
      expr = errorsOf "a.service" (service {
        SyslogIdentifier = "%Q";
      });
      expected = [
        "[Service] SyslogIdentifier=: `%Q`: `%Q` is not a specifier; write `%%` for a literal percent sign"
      ];
    };
    # Without it, units would point at packages that never get installed.
    testDerivationKeepsContext = {
      expr =
        builtins.hasContext
          (s.mkUnit "a.service" (service {
            ExecStart = lib.getExe pkgs.hello;
          })).text;
      expected = true;
    };

    testModuleMerging = {
      expr = evalModule [
        {
          units."a.service".Service = {
            ExecStart = "/bin/a";
            Environment.A = 1;
            MemoryMax = "1G";
          };
        }
        {
          units."a.service" = {
            Unit.After = "b.service";
            Service = {
              Environment.B = 2;
              MemoryMax = lib.mkForce "2G";
            };
          };
        }
        { units."a.service".Unit.After = [ "c.service" ]; }
      ];
      expected."a.service" = {
        # Same order nixpkgs gives any listOf option.
        Unit.After = [
          "c.service"
          "b.service"
        ];
        Service = {
          ExecStart = "/bin/a";
          Environment = {
            A = 1;
            B = 2;
          };
          MemoryMax = "2G";
        };
      };
    };
    # One report for everything, naming the file that set each value.
    testReport = {
      expr = reportOf [
        {
          _file = "/one.nix";
          units."a.service".Service = {
            ExecStart = "/bin/a";
            MemoryMax = "10MB";
            RestartSec = lib.mkDefault "banana";
          };
          user.units."b.service".Servce.ExecStart = "/bin/b";
        }
        {
          _file = "/two.nix";
          units = lib.mkIf true {
            "a.service" = lib.mkMerge [ { Service.ProtectHoem = true; } ];
          };
          dropIns."c.service".d.Service.TasksMax = "lots";
        }
        {
          _file = "/three.nix";
          units."a.service".Service.MemoryMax = lib.mkForce "20MB";
          assertions = [
            {
              assertion = false;
              message = "no";
            }
          ];
        }
      ];
      expected = [
        "a.service: [Service] MemoryMax=: `20MB`: expected a size such as 512M or 1.5G (suffixes are K, M, G, T, P, E, not MB or MiB) (/three.nix)"
        "a.service: [Service] ProtectHoem=: unknown directive; did you mean `ProtectHome=`? (/two.nix)"
        "a.service: [Service] RestartSec=: `banana`: expected a time span such as 30s, 1h 30min or infinity (/one.nix)"
        "c.service, drop-in d: [Service] TasksMax=: `lots`: expected a positive integer, a percentage or infinity (/two.nix)"
        "b.service (user): [Servce] is not a section of a service unit; did you mean `Service`? (/one.nix)"
        "assertion: no"
      ];
    };
    testUnitsThatClash = {
      expr = problems {
        "a.service" = service { ExecStart = "/a"; } // {
          Unit.After = "b.service";
          Install.Alias = "z.service";
        };
        "b.service" = service { ExecStart = "/b"; } // {
          Unit.After = "c.service";
          Install.Alias = "z.service c.service";
        };
        "c.service" = service { ExecStart = "/c"; } // {
          Unit.Before = "a.service";
          Unit.After = "a.service";
        };
        "d.service" = service { ExecStart = "/d"; } // {
          Unit.After = "a.service";
        };
        "a.socket".Socket.ListenStream = 80;
        "b.socket".Socket.ListenStream = [
          81
          80
        ];
      };
      expected = [
        "a.service: [Install] Alias=z.service is also claimed by b.service"
        "b.service: [Install] Alias=z.service is also claimed by a.service"
        "b.service: [Install] Alias=c.service is also the name of a unit"
        "a.socket: [Socket] ListenStream=80 is also used by b.socket"
        "b.socket: [Socket] ListenStream=80 is also used by a.socket"
        "a.service: ordering cycle: a.service after b.service after c.service after a.service"
      ];
    };
    testSharedSocketsAreFine = {
      expr = problems {
        "a.service" = service { };
        "b.service" = service { };
        "a.socket".Socket = {
          ListenStream = 80;
          ReusePort = true;
        };
        "b.socket".Socket = {
          ListenStream = 80;
          ReusePort = true;
        };
      };
      expected = [ ];
    };
    testMissingTrigger = {
      expr =
        (inspect [
          {
            units = {
              "a.timer".Timer.OnCalendar = "daily";
              "b@x.timer".Timer.OnCalendar = "daily";
              "b@.service" = service { };
              "c.socket".Socket = {
                ListenStream = 1;
                Accept = true;
              };
              "c@.service" = service { };
            };
          }
        ]).warnings;
      expected = [ "a.timer: starts a.service, which is not defined here" ];
    };
    # Unlike the module, the option types throw by themselves.
    testTypesThrow = {
      expr =
        map
          (
            value:
            (builtins.tryEval (
              builtins.deepSeq (evalModule [ { units."a.service".Service.RestartSec = value; } ]) null
            )).success
          )
          [
            "5s"
            "banana"
          ];
      expected = [
        true
        false
      ];
    };
  };

  # Compare only the attributes named in `expected` for attribute-set results.
  narrow =
    t:
    t
    // {
      expr =
        if lib.isAttrs t.expected && lib.isAttrs t.expr && t.expected ? errors then
          { inherit (t.expr) errors; }
        else
          t.expr;
    };
  failures = lib.debug.runTests (lib.mapAttrs (_: narrow) tests);
in
if failures == [ ] then
  pkgs.runCommand "eval-tests" { }
    "echo ${toString (lib.length (lib.attrNames tests))} tests passed > $out"
else
  throw "eval tests failed:\n${lib.generators.toPretty { } failures}"
