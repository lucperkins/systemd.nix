"""Run systemd-analyze verify over generated cases and compare verdicts."""

import json
import os
import re
import subprocess
import sys
from collections import defaultdict
from pathlib import Path

cases_path, unit_dir, report_path, upstream = sys.argv[1:]
cases = json.loads(Path(cases_path).read_text())
units = Path(unit_dir)
units.mkdir()

for i, case in enumerate(cases):
    (units / f"t{i}.{case['ext']}").write_text(
        f"[{case['section']}]\n{case['name']}={case['value']}\n"
    )

complaints = defaultdict(list)
env = os.environ | {
    "SYSTEMD_UNIT_PATH": f"{units}:{upstream}",
    "SYSTEMD_LOG_LEVEL": "warning",
}
BATCH = 500
seen_output = False
for start in range(0, len(cases), BATCH):
    names = [
        f"{units}/t{i}.{cases[i]['ext']}"
        for i in range(start, min(start + BATCH, len(cases)))
    ]
    run = subprocess.run(
        ["bash", "-c", 'analyze "$@"', "analyze", "verify", "--man=no", "--generators=no",
         "--recursive-errors=no", *names],
        env=env, capture_output=True, text=True, errors="replace",
    )
    for line in run.stderr.splitlines():
        if m := re.search(r"/t(\d+)\.\w+:\d+: (.*)", line):
            complaints[int(m[1])].append(m[2])
            seen_output = True

if not seen_output:
    print(run.stderr[:2000], file=sys.stderr)
    raise SystemExit("systemd-analyze reported nothing at all; the test is broken")

bad, excused = [], 0
for i, case in enumerate(cases):
    theirs = complaints.get(i)
    # A warning of ours agrees with any complaint of theirs.
    if bool(case["error"]) == bool(theirs) or (theirs and case["warning"]):
        continue
    if case["excuse"]:
        excused += 1
        continue
    kind = "TOO STRICT " if case["error"] else "TOO LENIENT"
    why = case["error"] or theirs[0]
    bad.append(f"{kind} {case['parser']}: {case['name']}={case['value']}   -- {why}")

summary = (
    f"{len(cases)} cases: {len(bad)} disagreements, {excused} documented divergences"
)
Path(report_path).write_text("\n".join([*bad, summary]) + "\n")
print(summary)
raise SystemExit(1 if bad else 0)
