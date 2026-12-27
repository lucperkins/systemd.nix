# Everything here is read out of systemd's own source: which directives exist in
# which section, which C function parses each one, and the vocabularies (enums,
# specifiers, signals, system calls) those functions accept. The Nix side maps
# each parser function to a validator (see lib/parsers.nix).

def read []: path -> string {
  open --raw $in | decode utf-8
}

# Every match of a regex's only capture group, which must be named `x`.
def find-all [regex: string]: string -> list<string> {
  parse --regex $regex | get x
}

# The text from the first `start` up to the `end` that follows it.
def between [start: string, end: string]: string -> string {
  split row --number 2 $start | get 1 | split row --number 2 $end | first
}

# A record from rows of `key` and `value`, sorted by key. The last row wins.
def to-sorted-record []: list<any> -> record {
  reduce --fold {} {|row, acc| $acc | upsert ([$row.key] | into cell-path) $row.value } | sort
}

# --- Directives ------------------------------------------------------------

const GROUPS = { EXEC: exec, KILL: kill, CGROUP: cgroup }

def parser-name [parser: string, ltype: string]: nothing -> string {
  match ($parser | str replace --regex '^config_parse_' '') {
    "NULL" => "install"
    "warn_compat" => "removed"
    "rlimit" => $"rlimit:($ltype | str replace --regex '^RLIMIT_' '')"
    $name => $name
  }
}

def directive-table [src: path]: nothing -> record {
  let lines = $src
    | path join core/load-fragment-gperf.gperf.in
    | read
    | str replace --all --regex '(?s)\{#.*?#\}' ''
    | lines
    | str trim

  mut groups = []
  mut includes = []
  mut directives = []
  mut group = ""
  # For `{% if HAVE_X %} a {% else %} b {% endif %}` keep `a`: we describe a
  # fully featured build, and `b` only says "compiled without X".
  mut skipping = false

  for line in $lines {
    let macro = $line | parse --regex '^\{%-? macro (?<name>\w+?)_CONTEXT_CONFIG_ITEMS'
    let include = $line | parse --regex r#'^\{\{ (?<name>\w+?)_CONTEXT_CONFIG_ITEMS\('(?<section>\w+)'\) \}\}'#

    if ($macro | is-not-empty) {
      $group = $GROUPS | get $macro.0.name
      $groups ++= [$group]
    } else if $line =~ '^\{%-? endmacro' {
      $group = ""
    } else if $line =~ '^\{%-? else' {
      $skipping = true
    } else if $line =~ '^\{%-? endif' {
      $skipping = false
    } else if ($include | is-not-empty) {
      $includes ++= [{ section: $include.0.section, group: ($GROUPS | get $include.0.name) }]
    } else if not $skipping {
      let found = $line | parse --regex '^(?<owner>\{\{type\}\}|\w+)\.(?<key>\w+),\s*(?<parser>\w+),\s*(?<ltype>\w+)'
      if ($found | is-not-empty) {
        let directive = $found | first
        let in_group = $directive.owner == "{{type}}"
        if $in_group and $group == "" {
          error make { msg: $"directive outside of a macro: ($line)" }
        }
        $directives ++= [{
          in_group: $in_group
          owner: (if $in_group { $group } else { $directive.owner })
          key: $directive.key
          value: (parser-name $directive.parser $directive.ltype)
        }]
      }
    }
  }

  let includes = $includes
  let directives = $directives
  let section_names = $includes.section ++ ($directives | where not in_group | get owner) | uniq

  {
    groups: ($groups | uniq | each {|name|
      { key: $name, value: ($directives | where in_group and owner == $name | to-sorted-record) }
    } | to-sorted-record)
    sections: ($section_names | each {|name|
      {
        key: $name
        value: {
          directives: ($directives | where not in_group and owner == $name | to-sorted-record)
          include: ($includes | where section == $name | get group)
        }
      }
    } | to-sorted-record)
  }
}

# --- Vocabularies ----------------------------------------------------------

# Parsed by hand-written functions, but still plain string tables.
const HAND_WRITTEN = {
  device_policy: cgroup_device_policy
  kill_mode: kill_mode
  emergency_action: emergency_action
  managed_oom_mode: managed_oom_mode
  exec_input: exec_input
  exec_output: exec_output
  protect_hostname: protect_hostname
  exec_io_class: ioprio_class
  exec_cpu_sched_policy: sched_policy
  log_level: log_level
  log_facility: log_facility_unshifted
  io_uring_filter: io_uring_op
}

# The strings in every `static const char *const NAME_table[]`, by NAME.
def string-tables [c_source: string]: nothing -> record {
  $c_source
  | parse --regex '(?s)static const char\s*\*\s*const (?<key>\w+)_table\[[^\]]*\] = \{(?<body>.*?)\};'
  | each {|table| { key: $table.key, value: ($table.body | find-all '\]\s*=\s*"(?<x>[^"]*)"') } }
  | to-sorted-record
}

# What Condition...= and Assert...= compare names with.
def conditions [src: path, tables: record]: nothing -> record {
  let virt = $src | path join basic/virt.c | read
  {
    architectures: $tables.architecture
    cgroupControllers: $tables.cgroup_controller
    cpuFeatures: {
      arm64: ($virt | find-all '\{ HWCAP\w+,\s*"(?<x>\w+)"')
      x86: ($virt | find-all '\{\s*\d+, "(?<x>\w+)"')
    }
    security: ($src
      | path join shared/condition.c
      | read
      | between "static int condition_test_security(" "\n}"
      | find-all 'streq\(c->parameter, "(?<x>[\w-]+)"\)')
    virtualizations: $tables.virtualization
  }
}

def enums [c_source: string, tables: record]: nothing -> record {
  let booleans = $c_source | find-all 'DEFINE_STRING_TABLE_LOOKUP\w*_WITH_BOOLEAN\w*\((?<x>\w+)'
  let generated = $c_source
    | parse --regex 'DEFINE_CONFIG_PARSE_ENUM\w*\(config_parse_(?<parser>\w+),\s*(?<table>\w+)'

  # The generated ones come last, so they win.
  $HAND_WRITTEN
  | transpose parser table
  | append $generated
  | where table in $tables
  | each {|enum|
    {
      key: $enum.parser
      value: { boolean: ($enum.table in $booleans), values: ($tables | get $enum.table) }
    }
  }
  | to-sorted-record
}

def specifiers [src: path]: nothing -> string {
  let body = $src | path join core/unit-printf.c | read | between "int unit_full_printf_full" "\n}"
  let header = $src | path join shared/specifier.h | read
  let shared = $body
    | find-all '(?<x>COMMON_\w+_SPECIFIERS)'
    | each {|macro| $header | find-all ('(?<x>#define ' + $macro + '\b(?:.*\\\n)*.*)') | first }

  [$body ...$shared] | each { find-all r#'\{ '(?<x>.)','# } | flatten | uniq | sort | str join
}

def signals [c_source: string]: nothing -> list<string> {
  $c_source
  | find-all '(?s)static_signal_table\[\] = \{(?<x>.*?)\};'
  | first
  | find-all '\]\s*=\s*"(?<x>\w+)"'
}

def syscalls [src: path]: nothing -> list<string> {
  # Moved around between releases.
  let found = glob $"($src)/**/syscall-list.txt"
  if ($found | length) != 1 {
    error make { msg: $"expected one syscall-list.txt, found ($found | length)" }
  }
  let current = $found | first | read | split row --regex '\s+' | where $it != ""

  # That list only has what Linux has today. The filter groups also name calls
  # it has removed, such as uselib(), which libseccomp still knows. It doesn't
  # know these two, so systemd ignores them, even in its own groups.
  let grouped = $src
    | path join shared/seccomp-util.c
    | read
    | between "syscall_filter_sets[" "\n};"
    | find-all '"(?<x>\w+)\\0"'
    | where $it not-in [fstatat newfstat]

  $current ++ $grouped | uniq | sort
}

def exit-statuses [src: path]: nothing -> list<string> {
  $src
  | path join shared/exit-status.c
  | read
  | between "exit_status_mappings[" "\n};"
  | find-all '\{ "(?<x>\w+)",'
}

# Generate a directive schema, as JSON, from a systemd source tree.
def main [
  source: path # systemd's source tree
  version: int # its major version
]: nothing -> string {
  let src = $source | path join src
  let c_source = [core shared basic]
    | each {|dir| glob $"($src)/($dir)/*.[ch]" | sort }
    | flatten
    | each { read }
    | str join "\n"
  let table = directive-table $src
  let tables = string-tables $c_source

  {
    conditions: (conditions $src $tables)
    enums: (enums $c_source $tables)
    exitStatuses: (exit-statuses $src)
    groups: $table.groups
    sections: $table.sections
    signals: (signals $c_source)
    specifiers: (specifiers $src)
    syscallGroups: ($src | path join shared/seccomp-util.c | read | find-all '(?m)^\s+\.name = "(?<x>@[\w-]+)"')
    syscalls: (syscalls $src)
    version: $version
  }
  | to json --indent 1
}
