"""Generate a directive schema from a systemd source tree.

usage: generate.py SYSTEMD_SOURCE VERSION > systemd-VERSION.json

Everything here is read out of systemd's own source: which directives exist in
which section, which C function parses each one, and the vocabularies (enums,
specifiers, signals, system calls) those functions accept. The Nix side maps
each parser function to a validator (see lib/parsers.nix).
"""

import json
import re
import sys
from pathlib import Path

src = Path(sys.argv[1]) / "src"
version = sys.argv[2]


def read(path):
    return (src / path).read_text()


# --- Directives ------------------------------------------------------------

GROUPS = {"EXEC": "exec", "KILL": "kill", "CGROUP": "cgroup"}


def directive_table():
    text = read("core/load-fragment-gperf.gperf.in")
    text = re.sub(r"\{#.*?#\}", "", text, flags=re.S)

    groups, sections = {}, {}
    group = None
    # For `{% if HAVE_X %} a {% else %} b {% endif %}` keep `a`: we describe a
    # fully featured build, and `b` only says "compiled without X".
    skipping = False

    for line in text.splitlines():
        line = line.strip()
        if m := re.match(r"\{%-? macro (\w+?)_CONTEXT_CONFIG_ITEMS", line):
            group = groups.setdefault(GROUPS[m[1]], {})
        elif re.match(r"\{%-? endmacro", line):
            group = None
        elif re.match(r"\{%-? else", line):
            skipping = True
        elif re.match(r"\{%-? endif", line):
            skipping = False
        elif m := re.match(r"\{\{ (\w+?)_CONTEXT_CONFIG_ITEMS\('(\w+)'\) \}\}", line):
            section = sections.setdefault(m[2], {"include": [], "directives": {}})
            section["include"].append(GROUPS[m[1]])
        elif skipping:
            continue
        elif m := re.match(r"(\{\{type\}\}|\w+)\.(\w+),\s*(\w+),\s*(\w+)", line):
            owner, name, parser, ltype = m.groups()
            parser = parser.removeprefix("config_parse_")
            if parser == "NULL":
                parser = "install"
            elif parser == "warn_compat":
                parser = "removed"
            elif parser == "rlimit":
                parser = f"rlimit:{ltype.removeprefix('RLIMIT_')}"
            if owner == "{{type}}":
                assert group is not None, line
                group[name] = parser
            else:
                section = sections.setdefault(owner, {"include": [], "directives": {}})
                section["directives"][name] = parser

    return groups, sections


# --- Vocabularies ----------------------------------------------------------

c_files = [
    f for d in ("core", "shared", "basic") for f in sorted((src / d).glob("*.[ch]"))
]
c_source = "\n".join(f.read_text() for f in c_files)

string_tables = {
    m[1]: re.findall(r'\]\s*=\s*"([^"]*)"', m[2])
    for m in re.finditer(
        r"static const char\s*\*\s*const (\w+)_table\[[^\]]*\] = \{(.*?)\};",
        c_source,
        flags=re.S,
    )
}
boolean_tables = set(
    re.findall(r"DEFINE_STRING_TABLE_LOOKUP\w*_WITH_BOOLEAN\w*\((\w+)", c_source)
)


def enums():
    out = {}
    for parser, table in re.findall(
        r"DEFINE_CONFIG_PARSE_ENUM\w*\(config_parse_(\w+),\s*(\w+)", c_source
    ):
        if table in string_tables:
            out[parser] = {
                "values": string_tables[table],
                "boolean": table in boolean_tables,
            }
    # Parsed by hand-written functions, but still plain string tables.
    for parser, table in {
        "device_policy": "cgroup_device_policy",
        "kill_mode": "kill_mode",
        "emergency_action": "emergency_action",
        "managed_oom_mode": "managed_oom_mode",
        "exec_input": "exec_input",
        "exec_output": "exec_output",
        "protect_hostname": "protect_hostname",
        "exec_io_class": "ioprio_class",
        "exec_cpu_sched_policy": "sched_policy",
        "log_level": "log_level",
        "log_facility": "log_facility_unshifted",
        "io_uring_filter": "io_uring_op",
    }.items():
        if table in string_tables:
            out.setdefault(
                parser,
                {"values": string_tables[table], "boolean": table in boolean_tables},
            )
    return out


def specifiers():
    body = read("core/unit-printf.c")
    body = body[body.index("int unit_full_printf_full") :]
    body = body[: body.index("\n}")]
    found = set(re.findall(r"\{ '(.)',", body))
    header = read("shared/specifier.h")
    for macro in re.findall(r"COMMON_\w+_SPECIFIERS", body):
        define = re.search(
            rf"#define {macro}\b(?:.*\\\n)*.*", header
        )
        found |= set(re.findall(r"\{ '(.)',", define[0]))
    return "".join(sorted(found))


def signals():
    table = re.search(r"static_signal_table\[\] = \{(.*?)\};", c_source, re.S)
    return re.findall(r'\]\s*=\s*"(\w+)"', table[1])


def syscalls():
    # Moved around between releases.
    [path] = src.rglob("syscall-list.txt")
    return path.read_text().split()


def exit_statuses():
    body = read("shared/exit-status.c")
    body = body[body.index("exit_status_mappings[") :]
    body = body[: body.index("\n};")]
    return re.findall(r'\{ "(\w+)",', body)


groups, sections = directive_table()
json.dump(
    {
        "version": int(version),
        "groups": groups,
        "sections": sections,
        "enums": enums(),
        "specifiers": specifiers(),
        "exitStatuses": exit_statuses(),
        "signals": signals(),
        "syscallGroups": re.findall(
            r'^\s+\.name = "(@[\w-]+)"', read("shared/seccomp-util.c"), re.M
        ),
        "syscalls": syscalls(),
    },
    sys.stdout,
    indent=1,
    sort_keys=True,
)
print()
