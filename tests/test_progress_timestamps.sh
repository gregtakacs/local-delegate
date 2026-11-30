#!/bin/bash
# The progress reader (lib/progress.py) reads two event streams: opencode's (epoch milliseconds) and
# Claude Code's stream-json (ISO-8601 strings). A string once crashed every `delegate list` while a
# Claude worker ran (0.9.14). Both forms, and anything malformed, must give a time, never an exception.
set -u
here=$(cd "$(dirname "$0")/.." && pwd)
fail=0; check(){ if eval "$2"; then echo "ok   $1"; else echo "FAIL $1"; fail=1; fi; }
py(){ python3 -c "import sys,time,math; sys.path.insert(0,'$here/lib'); import progress as p; $1"; }
check "epoch milliseconds read as seconds" "py 'assert p.event_seconds(1764460000000)==1764460000.0'"
check "an ISO string with Z reads as its instant" "py 'assert abs(p.event_seconds(\"2026-11-30T01:23:45.678Z\")-1796001825.678)<0.001'"
check "an ISO string with an offset reads" "py 'assert abs(p.event_seconds(\"2026-11-30T01:23:45+00:00\")-1796001825)<0.001'"
for bad in None '"junk"' 'float("nan")' 'float("inf")' True '-5' '"x"*100' '[]' '{}'; do
  check "malformed ($bad) is now, not an exception" "py 'assert abs(p.event_seconds($bad)-time.time())<5'"
done
check "the reader's State fed a Claude event does not raise" "py 's=p.State(\"/tmp\"); s.add({\"type\":\"assistant\",\"timestamp\":\"2026-11-30T01:23:45Z\"})'"
[ $fail -eq 0 ] && echo "all passed" || { echo "FAILED"; exit 1; }
