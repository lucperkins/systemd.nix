# Values for every condition that takes a string, without the `Condition` or
# `Assert` in front.
#
#   good    we accept it, and so does systemd
#   bad     we reject it, and so does systemd
#   silent  we reject it, but systemd takes it as a condition that isn't met
#
# eval.nix tests our side of that, conditions.nix systemd's.
{
  ACPower = {
    good = [
      "yes"
      "off"
      "1"
      "!true"
      "| ! no"
    ];
    bad = [
      "maybe"
      "2"
      "!"
      "|"
    ];
  };
  Architecture = {
    good = [
      "x86-64"
      "!arm64"
      "|riscv64"
      "native"
    ];
    silent = [
      "aarch64"
      "amd64"
      "x86_64"
      "bogus"
      "arm64 x86"
    ];
  };
  # With an architecture in front: testCPUFeatureArchitecture in eval.nix
  CPUFeature = {
    good = [
      "avx2"
      "AVX2"
      "!fpu"
    ];
    silent = [
      "avx3"
      "avx512f"
    ];
  };
  CPUPressure = {
    good = [
      "10%"
      "10%/1min"
    ];
    bad = [
      "101%"
      "10%/2min"
    ];
  };
  CPUs = {
    good = [
      "4"
      ">=4"
      ">= 4"
      "<>4"
      "==4"
      "!=4"
      "!4"
    ];
    bad = [
      "$=4"
      ">="
      "=>4"
      "-1"
      "four"
      "4.5"
      "4 5"
      "4294967296"
    ];
  };
  Capability = {
    good = [
      "CAP_NET_ADMIN"
      "cap_net_admin"
      "!CAP_SYS_ADMIN"
      "12"
      "62"
    ];
    bad = [
      "NET_ADMIN"
      "CAP_NET_ADMN"
      "63"
      "99"
    ];
  };
  ControlGroupController = {
    good = [
      "v1"
      "v2"
      "!cpu"
      "cpu memory"
    ];
    silent = [
      "v3"
      "memry"
      "cpu memry"
    ];
  };
  Credential = {
    good = [
      "my.credential"
      "!other"
    ];
    silent = [
      "a/b"
      ".."
      "a:b"
    ];
  };
  Environment = {
    good = [
      "FOO"
      "!FOO"
      "FOO=bar"
      "FOO="
      "FOO=a b"
    ];
    silent = [
      "=bar"
      "2FOO"
      "FOO BAR"
    ];
  };
  Firmware = {
    good = [
      "uefi"
      "!uefi"
      "device-tree"
      "device-tree-compatible(x)"
      "smbios-field(board_name = \"Custom Board\")"
      "smbios-field(board_name=x)"
      "smbios-field(board_name $= x*)"
    ];
    bad = [
      "smbios-field(board_name)"
      "smbios-field(board_name = )"
      "smbios-field(board_name<=)"
      "smbios-field(board_name = a b)"
      "smbios-field(board_name = 'x)"
      "smbios-field(board_name = x"
      "smbios-field(a/b = x)"
      "smbios-field(. = x)"
    ];
    silent = [
      "UEFI"
      "bios"
      "device-tree-compatible()"
      "device-tree-compatible(x"
    ];
  };
  FirstBoot = {
    good = [
      "yes"
      "no"
      "!1"
    ];
    bad = [
      "maybe"
      "2"
    ];
  };
  Fraction = {
    good = [
      "10%"
      "!10%"
      "my-rollout 12.5%"
      "0%"
      "100%"
    ];
    bad = [
      "10"
      "my-rollout"
      "101%"
      "a b 10%"
      "10% my-rollout"
    ];
  };
  Group = {
    good = [
      "root"
      "!wheel"
      "0"
      "1000"
    ];
    silent = [
      "a:b"
      "a/b"
      "01"
    ];
  };
  Host = {
    good = [
      "myhost"
      "!web-*"
      "0123456789abcdef0123456789abcdef"
    ];
  };
  IOPressure = {
    good = [
      "10%"
      "10%/5min"
    ];
    bad = [
      "101%"
      "10%/2min"
    ];
  };
  KernelCommandLine = {
    good = [
      "quiet"
      "!systemd.unit=rescue.target"
      "a=b c"
    ];
  };
  KernelModuleLoaded = {
    good = [
      "kvm"
      "!snd-hda-intel"
    ];
    silent = [
      "a/b"
      "kvm.ko"
      "."
    ];
  };
  KernelVersion = {
    good = [
      ">=5"
      ">= 5"
      ">=5 <100"
      "6.*"
      "$=6.*"
      "!$=6.*"
      "\">= 5\" \"<100\""
      "!<4"
    ];
    bad = [
      ">="
      ">=5 <"
      ">=5 < 100"
      ">=5 ''"
      "''"
      "\"unbalanced"
    ];
  };
  MachineTag = {
    good = [
      "web"
      "!db-*"
    ];
  };
  Memory = {
    good = [
      "4G"
      ">=4G"
      ">= 4G"
      "<1.5T"
      "1G 512M"
      "15E"
      "18446744073709551615"
    ];
    bad = [
      "4GB"
      "4GiB"
      "512M 1G"
      "10%"
      "infinity"
      ">="
      "$=4G"
      "16E"
      "15.5E"
      "18446744073709551616"
    ];
  };
  MemoryPressure = {
    good = [
      "10%"
      "10%%"
      "10.55%"
      "10%/1min"
      "10% / 1min"
      "10%/"
      ":10%"
      "system.slice:10%/10sec"
    ];
    bad = [
      "10%/2min"
      "101%"
      "10"
      "/1min"
      "system.service:10%"
    ];
  };
  OSRelease = {
    good = [
      "ID=nixos"
      "ID=nixos VERSION_ID>=26.05"
      "\"NAME=Some OS\""
      "ID!=debian"
      "ID$=nix*"
      "ID=>x"
    ];
    bad = [
      "ID"
      "ID="
      "ID<="
      "ID>="
      "ID=="
      "ID<>"
      "ID$="
      "ID =nixos"
      "ID= nixos"
      "=nixos"
      "2ID=nixos"
      "\"ID=nixos"
      "\"ID= nixos\""
    ];
  };
  Security = {
    good = [
      "selinux"
      "!tpm2"
      "uefi-secureboot"
    ];
    silent = [
      "selinuxx"
      "SELinux"
      "secureboot"
    ];
  };
  User = {
    good = [
      "root"
      "!nobody"
      "0"
      "1000"
      "@system"
    ];
    silent = [
      "a:b"
      "a/b"
    ];
  };
  Version = {
    good = [
      ">=5"
      "systemd >=5"
      "systemd>=250"
      "glibc >=2.30"
      "kernel>=5"
      "systemd >= 5"
    ];
    bad = [
      ">="
      "systemd >="
      "systemd >=5 <"
      "glibc>=2 <"
      "systemd \"unbalanced"
    ];
  };
  Virtualization = {
    good = [
      "yes"
      "no"
      "vm"
      "!container"
      "private-users"
      "|kvm"
      "systemd-nspawn"
    ];
    silent = [
      "bogus"
      "none"
      "nspawn"
      "virtualbox"
    ];
  };
}
