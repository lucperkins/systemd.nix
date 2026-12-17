# systemd.nix

Generate systemd units from Nix, with every directive and value checked against systemd's own grammar while Nix evaluates.

```nix
systemd.lib.mkUnit "hello.service" {
  Unit.After = "network";
  Service = {
    ExecStrat = "/bin/hello";
    MemoryMax = "10MB";
    SystemCallFilter = "@sytem-service";
  };
}
```

```
error: systemd.nix: hello.service is not valid (checked against systemd 262):
  - [Service] ExecStrat=: unknown directive; did you mean `ExecStart=`?
  - [Service] MemoryMax=: `10MB`: expected a size such as 512M or 1.5G (suffixes are K, M, G, T, P, E, not MB or MiB)
  - [Service] SystemCallFilter=: `@sytem-service`: unknown system call group; did you mean `@system-service`?
  - [Unit] After=: `network`: expected a unit name with a type suffix, such as `network.service`
```

NixOS accepts the three `[Service]` mistakes, and systemd ignores each of them when it loads the unit. It accepts the last one too when written as `unitConfig.After`, and there systemd doesn't even log a warning.

## How it compares with NixOS

| | NixOS `systemd.services` | systemd.nix |
|---|---|---|
| Unknown directives | accepted | rejected, with a suggestion |
| Service values | `Type=` and `Restart=` only | checked for nearly every directive |
| Directive in the wrong section | accepted | rejected, naming the right section |
| Directive too new for your systemd | accepted | rejected, naming the version it needs |
| List given to a single-value directive | written out; the last one wins | rejected |
| Newlines in values | written out, corrupting the unit | rejected |
| Rules across directives | a few | ported from systemd's own load-time checks |
| `systemd-analyze verify` at build time | no | yes, in `buildUnits` |
| Works without NixOS | no | yes |

## Usage

```nix
inputs.systemd-nix.url = "...";
```

`lib` validates against the newest supported systemd. Use `lib.forVersion 257` or `lib.forSystemd pkgs.systemd` to pick another. Versions 255 to 262 are supported.

### Settings

Sections and directives have the names they have in `man systemd.directives`.

- `null` omits a directive.
- A list assigns a directive once per element. `[ ]` assigns it the empty value, which is how you say "no capabilities": `CapabilityBoundingSet = [ ]`.
- `Environment` also takes an attribute set, whose values are passed through literally.
- A string may span lines the way it can in a unit file, with a `\` at the end of each line but the last. It's written as the single line systemd reads.
- Strings are otherwise written as they are, so `%` specifiers work. Use `lib.escapeSpecifiers` for text that isn't yours.

### Functions

| | |
|---|---|
| `mkUnit name settings` | A validated `{ name, text, install, settings }`, or an error listing every problem |
| `mkDropIn name settings` | The same for a drop-in, which need not be a complete unit |
| `checkUnit name settings` | `{ errors, warnings, ... }` as data; never throws for an invalid unit |
| `buildUnits { pkgs, units, dropIns, scope, verify }` | A package with `lib/systemd/{system,user}`, including `.wants` links, checked by `systemd-analyze verify` |
| `exec [ program arg ... ]` | A command line in which no argument is interpreted by systemd |
| `escapePath path` | The name systemd requires for a mount unit: `systemd-escape --path` |
| `types.units`, `types.settings` | Module system types; errors name the file that set the bad value |

### Examples

Each file in [`examples`](./examples) is a package:

| | |
|---|---|
| `nix build .#example-backup` | Dump, upload and prune services, run by two timers |
| `nix build .#example-hardened` | A web server and a metrics exporter sharing sandbox settings |
| `nix build .#example-socket-activation` | An echo service per connection, and a proxy that starts a backend on demand |
| `nix build .#example-worker-pool` | A queue and three template instances, with a target and a slice |
| `nix build .#example-mount` | A disk mounted on first use, and two services that need it |
| `nix build .#example-drop-in` | Overrides for nginx, Redis and PostgreSQL units defined elsewhere |
| `nix build .#example-user` | Syncthing and an SSH agent in the user's systemd instance |

They contain Linux units, so building them on macOS takes a Linux builder.

### NixOS

```nix
{
  imports = [ systemd-nix.nixosModules.default ];

  systemd-nix.units."hello.service" = {
    Service.ExecStart = lib.getExe pkgs.hello;
    Install.WantedBy = "multi-user.target";
  };
}
```

Units are validated against the systemd your configuration uses, then passed to NixOS's `systemd.units`.

## How it works

`schema/generate.py` reads systemd's source for the table of directives, the function that parses each one, and the names those functions accept. The result is committed as JSON, one file per version. `lib/parsers.nix` has one validator for each parser function.

To add a version, add its hash to `flake.nix` and run `nix run`. The `eval` check fails if the new version has a parser with no validator.

The `differential` check runs about 88,000 directive and value pairs through both these validators and `systemd-analyze verify`, and fails on any disagreement not explained in `tests/divergences.nix`. It covers the systemd version in nixpkgs. Other versions share the validators, but are not compared with their own systemd.

## Limits

- Only units are covered, not networkd files or daemon configuration such as `journald.conf`.
- A few values are only partly checked, such as mount options. `lib.schema.unchecked` lists them with reasons.
- Values containing `%` specifiers are checked only as far as possible without knowing what they expand to.
