# Catch up with the systemd in the latest Nixpkgs, if it's a newer major version
# than the one in our lock files. Run this from the root of the repo.
#
# Prints a title and a description of what changed, or nothing if there was
# nothing to do.

const NIXPKGS = "https://flakehub.com/f/NixOS/nixpkgs/0.1"

def major []: string -> int {
  split row "." | first | into int
}

def replace-in [file: path, regex: string, replacement: string] {
  let old = open --raw $file | decode utf-8
  let new = $old | str replace --regex $regex $replacement
  if $new == $old {
    error make { msg: $"nothing to replace in ($file)" }
  }
  $new | save --force $file
}

# Add a version to generate.nix, then generate its schema and the README, which
# says what versions there are.
def add-schema [version: int] {
  let source = $"https://github.com/systemd/systemd/archive/refs/tags/v($version).tar.gz"
  let hash = ^nix store prefetch-file --unpack --json $source | from json | get hash

  replace-in schema/generate.nix '\n  \}\s*$' $"\n    \"($version)\" = \"($hash)\";\n  }\n"
  ^nix run ./schema
  # Flakes only see files that git knows about.
  ^git add --intent-to-add $"schema/systemd-($version).json"
}

def main [] {
  let latest = ^nix eval --refresh --raw $"($NIXPKGS)#systemd.version" | major
  let locked = ^nix eval --raw --inputs-from . nixpkgs#systemd.version | major
  let supported = $"schema/systemd-($latest).json" | path exists

  if $supported and $latest <= $locked {
    print --stderr $"Nixpkgs has systemd ($latest), which is what we test against"
    return
  }

  if not $supported {
    add-schema $latest
  }
  # In this order, since the others follow the root's lock file.
  for flake in [. ./examples ./schema ./tests] {
    ^nix flake update --flake $flake
  }

  let apply = $"lib: \(lib.forVersion ($latest)).internal.schema.missing"
  let missing = ^nix eval --json .#lib --apply $apply | from json

  print $"Support systemd ($latest)\n"
  print $"Nixpkgs now has systemd ($latest). This updates the lock files, so the tests run against it."
  if not $supported {
    print $"It also adds a schema for systemd ($latest), generated from its source, and updates the README."
  }
  if ($missing | is-not-empty) {
    print "\nThese parsing functions are new and need a validator in `lib/parsers.nix`:\n"
    $missing | each {|parser| print $"* `($parser)`" }
  }
  print "\nIf the `differential` check fails, systemd has changed how it reads some values, and the validators have to follow."
}
