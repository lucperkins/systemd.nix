# The schemas in this directory, built from systemd's source: { "262" = drv; }
{ pkgs }:
pkgs.lib.mapAttrs
  (
    version: hash:
    pkgs.runCommand "systemd-${version}.json" { nativeBuildInputs = [ pkgs.nushell ]; } ''
      nu --no-config-file ${./generate.nu} ${
        pkgs.fetchFromGitHub {
          owner = "systemd";
          repo = "systemd";
          tag = "v${version}";
          inherit hash;
        }
      } ${version} > $out
    ''
  )
  {
    "255" = "sha256-Bis+e48cDucv2bgC8G7h5YDB7gsh+6wCW3o/OV7ivuE=";
    "256" = "sha256-myLIVnuOM9v1lQ07O9OZkSYiWxb59Rp2iF4vlPdbjeU=";
    "257" = "sha256-UMjBZatLmrjetHgCvaEFBOUHejWC7WILB4+UlWC7MbY=";
    "258" = "sha256-xtGZaVNsBNxkidgfVBu8xtvj0SxpY6OyJCUE+gq59qE=";
    "259" = "sha256-lJUX1sWRouhEEPZoA9UjjOy5IUZYGGV8pltAU0E4Dsg=";
    "260" = "sha256-tg3sqC+wRAqkHNwcWGttfvQbgmHoj8zk/tH8bcrRM7c=";
    "261" = "sha256-6IB1ZEQqQ0impwBhCaLZAEgMVkVFU61JDVlGotxNzGQ=";
    "262" = "sha256-oGzFW2dD8abLXBwDczr1hvl712s03CHTUqOz6uPfhmQ=";
    "263" = "sha256-qBJdW4UvAXhQA2oVX7/aNmh80pNTE2a465nwoxpHjps=";
  }
