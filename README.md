# systemd.nix

A Nix library for writing [systemd] units.
It catches invalid directives and values when Nix evaluates your config, before systemd ever sees them.

```nix
mkUnit "hello.service" {
  Service = {
    ExecStart = lib.getExe pkgs.hello;
    ProtectHoem = true;
    MemoryMax = "10MB";
  };
}
```

```
error: systemd.nix: hello.service is not valid (checked against systemd 263):
  - [Service] MemoryMax=: `10MB`: expected a size such as 512M or 1.5G (suffixes are K, M, G, T, P, E, not MB or MiB)
  - [Service] ProtectHoem=: unknown directive; did you mean `ProtectHome=`?
```

[NixOS] accepts both mistakes in `serviceConfig`.
systemd then logs a warning, ignores both lines, and runs your service with no memory limit and full access to `/home`.

## Usage

You define units in [modules], and `buildUnits` turns them into a package:

```nix
{
  inputs.systemd-nix.url = "..."; # wherever you keep this repo

  outputs = inputs: {
    packages.x86_64-linux.default = inputs.systemd-nix.lib.buildUnits {
      pkgs = inputs.systemd-nix.inputs.nixpkgs.legacyPackages.x86_64-linux;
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

It checks your units against the systemd in `pkgs`, then runs `systemd-analyze verify` on the result.

On NixOS, import the module and put the same options under `systemd-nix`:

```nix
{
  imports = [ inputs.systemd-nix.nixosModules.default ];

  systemd-nix.units."hello.service" = {
    Service.ExecStart = lib.getExe pkgs.hello;
    Install.WantedBy = "multi-user.target";
  };
}
```

The [examples](./examples) cover timers, sockets, templates, mounts, drop-ins, sandboxing, and user units.
They have a flake of their own, so build one with `nix build ./examples#backup`.
On macOS, that takes a Linux builder.

## Writing units

Sections and directives use [systemd's own names][directives].

* A list writes the directive once per element.
* An empty list writes an empty value, so `CapabilityBoundingSet = [ ]` drops every capability.
* `null` leaves the directive out.
* `%` specifiers work in strings. `Environment = { NAME = "value"; }` and `exec` escape them.

## Options

| Option                             | What it does                               |
| :--------------------------------- | :----------------------------------------- |
| `units."name.service"`             | Defines a unit                             |
| `dropIns."name.service".<drop-in>` | Adds settings to a unit defined elsewhere  |
| `user.units`, `user.dropIns`       | The same, for users' own systemd instances |
| `assertions`, `warnings`           | Your own checks, as in NixOS               |

Your modules can declare options of their own, and `mkForce`, `mkDefault`, and `mkIf` work on every directive.
When something is wrong, you get one report that covers every unit and names the file that set each bad value.

Some mistakes only show up when you look at all the units together.
These are errors:

* Two sockets that listen on the same address
* Units that wait for each other in a circle
* An alias that another unit already uses

A timer, socket, or path that starts a unit you haven't defined is a warning.

## Functions

| Function                            | Returns                                                   |
| :---------------------------------- | :-------------------------------------------------------- |
| `buildUnits { pkgs, modules, ... }` | A package of units                                        |
| `evalUnits { modules, ... }`        | The checked units as data, with nothing to build          |
| `mkUnit name settings`              | One unit's `text`, without modules                        |
| `checkUnit name settings`           | One unit's problems as data, without throwing             |
| `exec [ program arg ... ]`          | A command line with each argument quoted and escaped      |
| `escapePath path`                   | The unit name for a mount path                            |
| `forVersion 257`                    | This library for another systemd version, from 255 to 263 |

Modules also get this library as the `systemd` argument, so you can write `systemd.exec`.

## How it works

`schema/` holds the directives for each systemd version, generated from systemd's source.
`lib/parsers.nix` has a validator for each of systemd's parsing functions.
The `differential` check runs about 95,000 values through both those validators and `systemd-analyze verify`, and fails if they disagree for a reason not listed in `tests/divergences.nix`.
It only does this for the systemd version in Nixpkgs.

The tests have a flake of their own, so run them with `nix flake check ./tests`.

To add a version, put its hash in `schema/generate.nix` and run `nix run ./schema`.

## Limits

* It only checks units, not `.network` files or configs like `journald.conf`.
* It only partly checks a few values, such as mount options. `lib.schema.unchecked` lists them.

## License

[MIT](./LICENSE).
The files in `schema/` are generated from the source of systemd, which is mostly licensed under [LGPL-2.1-or-later][systemd-license].

[directives]: https://www.freedesktop.org/software/systemd/man/latest/systemd.directives.html
[modules]: https://nixos.org/manual/nixos/stable/#sec-writing-modules
[nixos]: https://nixos.org
[systemd]: https://systemd.io
[systemd-license]: https://github.com/systemd/systemd/blob/main/LICENSES/README.md
