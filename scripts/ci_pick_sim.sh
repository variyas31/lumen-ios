#!/usr/bin/env bash
# Prints the UDID of the newest-runtime available iOS simulator matching the first pattern that matches.
# A pattern ending in * matches by prefix. Usage: ci_pick_sim.sh "iPhone 17" "iPhone 16"
set -euo pipefail
xcrun simctl list devices available -j > /tmp/sims.json
python3 - "$@" <<'PY'
import json, re, sys
d = json.load(open("/tmp/sims.json"))
for pat in sys.argv[1:]:
    best = None
    for rt, devs in d["devices"].items():
        if "iOS" not in rt: continue
        ver = tuple(int(x) for x in re.findall(r"\d+", rt.split("iOS")[-1]))
        for dev in devs:
            n = dev["name"]
            if n == pat or (pat.endswith("*") and n.startswith(pat[:-1])):
                if best is None or ver > best[0]: best = (ver, dev["udid"], n, rt)
    if best:
        print(f"picked {best[2]} on {best[3]}", file=sys.stderr); print(best[1]); sys.exit(0)
print("no simulator matched: " + ", ".join(sys.argv[1:]), file=sys.stderr); sys.exit(1)
PY
