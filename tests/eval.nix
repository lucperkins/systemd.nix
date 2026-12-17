# Pure evaluation tests. Run on any platform.
{ pkgs, mkLib }:
let
  inherit (pkgs) lib;
  s = mkLib { inherit lib; };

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

    testNewerDirective = {
      expr = (s.forVersion 255).checkUnit "a.service" (service {
        PrivatePIDs = true;
      });
      expected.errors = [
        "[Service] PrivatePIDs=: needs systemd 257 or later (validating against 255)"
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
    testDerivationKeepsContext = {
      expr =
        builtins.hasContext
          (s.mkUnit "a.service" (service {
            ExecStart = pkgs.lib.getExe pkgs.hello;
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
    testModuleRejects = {
      expr =
        (builtins.tryEval (
          builtins.deepSeq (evalModule [
            { units."a.service".Service.RestartSec = "banana"; }
          ]) null
        )).success;
      expected = false;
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
