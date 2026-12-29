# [ ❄️ ◁ ] systemd.nix

**systemd.nix** is a Nix library for generating [systemd] units in a more type-safe way than is currently available (though with some [gaps](#limits)).
It covers systemd versions 255 through 263.

This library is meant as a potential more robust replacement for the `systemd.services` family of options in [NixOS], although it also works just fine outside of NixOS.
It offers features not currently found in NixOS's systemd machinery.
Most notably, it catches invalid directives and values in your config at evaluation time and thus before they're ever handed over to systemd.
Take this invalid config handled by systemd.nix's `mkUnit` function:

```nix
mkUnit "hello.service" {
  Service = {
    ExecStart = lib.getExe pkgs.hello;
    ProtectHoem = true; # note the misspelled "Hoem"
    MemoryMax = "10MB"; # "MB" is not accepted by systemd
  };
}
```

This service config would error at evaluation time:

```
error: systemd.nix: hello.service is not valid (checked against systemd 263):
  - [Service] MemoryMax=: `10MB`: expected a size such as 512M or 1.5G (suffixes are K, M, G, T, P, E, not MB or MiB)
  - [Service] ProtectHoem=: unknown directive; did you mean `ProtectHome=`?
```

As it stands, [NixOS] accepts both mistakes in `serviceConfig` and then hands the configs off to systemd, which in turn logs only a warning, ignores both lines, and runs your service with no memory limit and full access to `/home`.
Improper config handling can thus have clear repercussions for security.

## Usage

In systemd.nix, you define units as [modules], while the `buildUnits` function turns them into a package:

```nix
{
  inputs = {
    nixpkgs.url = "https://flakehub.com/f/NixOS/nixpkgs/0.1";
    systemd-nix.url = "https://flakehub.com/f/lucperkins/systemd.nix/0.1";
  };

  outputs = inputs: {
    packages.x86_64-linux.default = inputs.systemd-nix.lib.buildUnits {
      pkgs = import inputs.nixpkgs { system = "x86_64-linux"; };
      modules = [
        ({ lib, pkgs, ... }: {
          units."hello.service" = {
            Service.ExecStart = lib.getExe pkgs.hello;
            Install.WantedBy = "multi-user.target";
          };
        })
      ];
    };
  };
}
```

At evaluation time, the `buildUnits` function checks your units against the systemd in `pkgs`, then runs `systemd-analyze verify` on the result at build time.

On NixOS, you can import the module and put the same options under `systemd-nix`:

```nix
{
  imports = [ inputs.systemd-nix.nixosModules.default ];

  systemd-nix.units."hello.service" = {
    Service.ExecStart = lib.getExe pkgs.hello;
    Install.WantedBy = "multi-user.target";
  };
}
```

The [examples](./examples) sub-flake provides buildable packages representing timers, sockets, templates, mounts, drop-ins, sandboxing, and user units (and others later).
It also has a full [NixOS configuration](./examples/nixos/configuration.nix), which you can try in a virtual machine with `nix run ./examples#nixos`.

## Writing units

In systemd.nix, sections and directives use [systemd's own names][directives].

* A list writes the directive once per element.
* An empty list writes an empty value, so `CapabilityBoundingSet = [ ]` drops every capability.
* `null` leaves the directive out.
* `%` specifiers work in strings. `Environment = { NAME = "value"; }` and `exec` escape them.

### Scripts

`script` writes a shell script and returns its path, for use in `ExecStart` or any other `Exec*` directive:

```nix
{ pkgs, systemd, ... }:

{
  units."dump.service".Service = {
    Type = "oneshot";
    StateDirectory = "dump";
    ExecStart = systemd.script {
      inherit pkgs;
      name = "dump";
      runtimeInputs = [ pkgs.postgresql ];
      text = ''
        pg_dumpall > "$STATE_DIRECTORY/all.sql"
      '';
    };
  };
}
```

It takes the same arguments as Nixpkgs's `writeShellApplication`, plus `pkgs`.
The build fails if [ShellCheck] finds a problem, and the script stops at the first command that fails.
Coreutils, findutils, grep, and sed are always available, and anything else goes in `runtimeInputs`.
To pass arguments, use `exec [ (script { ... }) "argument" ]`.

## Options

| Option                             | What it does                               |
| :--------------------------------- | :----------------------------------------- |
| `units."name.service"`             | Defines a unit                             |
| `dropIns."name.service".<drop-in>` | Adds settings to a unit defined elsewhere  |
| `user.units`, `user.dropIns`       | The same, for users' own systemd instances |
| `assertions`, `warnings`           | Your own checks, as in NixOS               |

Your modules can declare options of their own, and `mkForce`, `mkDefault`, and `mkIf` work on every directive.
When something is wrong, you get one report that covers every unit and names the file that set each bad value.

Some mistakes, however, only show up when all the units are considered together, such as these:

* Two sockets that listen on the same address
* Units that wait for each other in a circle
* An alias that's already used by another unit

If you define a timer, socket, or path that starts a unit that you haven't defined, a warning is issued.

## Functions

| Function                            | Returns                                                   |
| :---------------------------------- | :-------------------------------------------------------- |
| `buildUnits { pkgs, modules, ... }` | A package of units                                        |
| `evalUnits { modules, ... }`        | The checked units as data, with nothing to build          |
| `mkUnit name settings`              | One unit's `text`, without modules                        |
| `checkUnit name settings`           | One unit's problems as data, without throwing             |
| `exec [ program arg ... ]`          | A command line with each argument quoted and escaped      |
| `script { pkgs, name, text, ... }`  | The path of a [shell script](#scripts)                    |
| `escapePath path`                   | The unit name for a mount path                            |
| `forVersion 257`                    | This library for another systemd version, from 255 to 263 |

Modules also get this library as the `systemd` argument, so you can use, for example, `systemd.exec` or `systemd.mkUnit`.

## How it works

The sub-flake in `schema/` holds the directives for each supported systemd version as JSON, generated from that version's source.
`lib/parsers.nix` has a validator for each of the systemd parsing functions that those directives use.

The tests compare the validators with systemd itself:

* The `differential` check runs more than 120,000 combinations of directives and values through both the validators and `systemd-analyze verify`, and fails if they disagree for a reason not listed in `tests/divergences.nix`.
* The `conditions` check does the same for `Condition*=` and `Assert*=` values, which `systemd-analyze verify` doesn't look at.

Those checks use only one version of systemd, the one in the [Nixpkgs] that this repo pins.
Where other versions behave differently, the validators follow their source code.
The tests have a sub-flake of their own, and you can run them with `nix flake check ./tests`.

To add a version, put its hash in `schema/generate.nix` and run `nix run ./schema`.
That also generates this README from `README.md.j2`, so make any edits there and run `nix run ./schema#update-readme`.
A weekly CI job looks for a new systemd version in the latest Nixpkgs on [FlakeHub] and opens a pull request that adds it.

## Limits

* systemd.nix currently only checks units, not `.network` files or configs like `journald.conf`.
  I would gladly consider adding support for those on demand.
* It only partly checks a few values, such as mount options.
  That's because what counts as valid for some options, such as `bpf_delegate_attachments` and `mount_images`, depends on things that Nix can't see at evaluation time, like the kernel that the unit will run on.
  Those options are listed under `lib.schema.unchecked`.

## Related projects

* systemd.nix isn't affiliated with systemd or NixOS.
  I'm a long-time contributor to the Nix ecosystem who's just having fun, although I would welcome wider adoption.
  systemd.nix uses systemd's own directive names and checks their values at evaluation time.

## License

systemd.nix is under the [MIT](./LICENSE) license.
The files in `schema/` are generated from the source of systemd, which is mostly licensed under [LGPL-2.1-or-later][systemd-license].

[directives]: https://www.freedesktop.org/software/systemd/man/latest/systemd.directives.html
[flakehub]: https://flakehub.com/flake/NixOS/nixpkgs
[modules]: https://nixos.org/manual/nixos/stable/#sec-writing-modules
[nixos]: https://github.com/NixOS/nixpkgs/tree/master/nixos
[nixpkgs]: https://github.com/NixOS/nixpkgs
[shellcheck]: https://www.shellcheck.net
[systemd]: https://systemd.io
[systemd-license]: https://github.com/systemd/systemd/blob/main/LICENSES/README.md
