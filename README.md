# systemd.nix

A Nix library for writing [systemd] units.
It catches invalid directives and values when Nix evaluates your config, before systemd ever sees them.

```nix
mkUnit "hello.service" {
  Service = {
    ExecStart = "/bin/hello";
    ProtectHoem = true;
    MemoryMax = "10MB";
  };
}
```

```
error: systemd.nix: hello.service is not valid (checked against systemd 262):
  - [Service] MemoryMax=: `10MB`: expected a size such as 512M or 1.5G (suffixes are K, M, G, T, P, E, not MB or MiB)
  - [Service] ProtectHoem=: unknown directive; did you mean `ProtectHome=`?
```

[NixOS] accepts both mistakes in `serviceConfig`.
systemd then logs a warning, ignores both lines, and runs your service with no memory limit and full access to `/home`.

## Usage

Build a package of units:

```nix
{
  inputs.systemd-nix.url = "..."; # wherever you keep this repo

  outputs = inputs: {
    packages.x86_64-linux.default =
      let
        pkgs = inputs.systemd-nix.inputs.nixpkgs.legacyPackages.x86_64-linux;
        systemd = inputs.systemd-nix.lib.forSystemd pkgs.systemd;
      in
      systemd.buildUnits {
        inherit pkgs;
        units."hello.service" = {
          Service.ExecStart = pkgs.lib.getExe pkgs.hello;
          Install.WantedBy = "multi-user.target";
        };
      };
  };
}
```

Or use the NixOS module:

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
Build one with `nix build .#example-backup`.
On macOS, that takes a Linux builder.

## Writing units

Sections and directives use [systemd's own names][directives].

* A list writes the directive once per element.
* An empty list writes an empty value, so `CapabilityBoundingSet = [ ]` drops every capability.
* `null` leaves the directive out.
* `%` specifiers work in strings. `Environment = { NAME = "value"; }` and `exec` escape them.

## Functions

| Function                                   | Returns                                                           |
| :----------------------------------------- | :---------------------------------------------------------------- |
| `mkUnit name settings`                     | A unit's `text`, or an error that lists every problem             |
| `mkDropIn name settings`                   | The same, for a drop-in                                           |
| `checkUnit name settings`                  | The problems as data, without throwing                            |
| `buildUnits { pkgs, units, dropIns, ... }` | A package of units that `systemd-analyze verify` has also checked |
| `exec [ program arg ... ]`                 | A command line with each argument quoted and escaped              |
| `escapePath path`                          | The unit name for a mount path                                    |
| `forSystemd package`, `forVersion 257`     | This library for another systemd version, from 255 to 262         |

## How it works

`schema/` holds the directives for each systemd version, generated from systemd's source.
`lib/parsers.nix` has a validator for each of systemd's parsing functions.
The `differential` check runs about 90,000 values through both those validators and `systemd-analyze verify`, and fails if they disagree for a reason not listed in `tests/divergences.nix`.
It only does this for the systemd version in Nixpkgs.

To add a version, put its hash in `flake.nix` and run `nix run`.

## Limits

* It only checks units, not `.network` files or configs like `journald.conf`.
* It only partly checks a few values, such as mount options. `lib.schema.unchecked` lists them.

[directives]: https://www.freedesktop.org/software/systemd/man/latest/systemd.directives.html
[nixos]: https://nixos.org
[systemd]: https://systemd.io
