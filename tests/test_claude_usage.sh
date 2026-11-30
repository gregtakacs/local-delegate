#!/bin/bash
# Step 3 of the Claude worker design (A.4): every round row gains `worker` (the tier) and, for
# Claude rounds, tokens_in / tokens_out / tokens_cache / cost_usd; `delegate usage [--week]` prints
# the Claude workers' spend by day, task and slice. The ledger is read back from files a worker's
# round produced, so the reader clamps what it reads: a hostile or damaged row never crashes it,
# counts as a negative spend, or turns a cap on its head.
# No docker, no network: rows come from the real round builder and hand-made lines.
set -u
here=$(cd "$(dirname "$0")/.." && pwd)
T=$(mktemp -d); trap 'rm -rf "$T"' EXIT
fail=0; check(){ if eval "$2"; then echo "ok   $1"; else echo "FAIL $1"; fail=1; fi; }
L=$T/ledger.jsonl
DL() { env -i HOME="$T/home" PATH=/usr/bin:/bin:/usr/local/bin DELEGATE_CONFIG="$T/none.env" DELEGATE_STATE="$T/state" \
  DELEGATE_LEDGER="${LEDGER:-$L}" DELEGATE_BASE_URLS=http://127.0.0.1:9/v1 DELEGATE_MODEL=m "$here/bin/delegate" "$@"; }
mkdir -p "$T/home" "$T/state"

# ---------------------------------------------------- 1. the row builder, real code -------
python3 -I - "$here" > "$T/rows.out" 2>&1 <<'PY'
import importlib.util, json, sys
sys.path.insert(0, sys.argv[1] + "/lib")
import ledger
rep_claude = {"id": "t-1", "round": 1, "status": "done", "tokens_in": 215, "tokens_out": 262,
              "tokens_cache": 12900, "cost_usd": 0.0421, "steps": 4}
rep_local = {"id": "t-2", "round": 1, "status": "done", "steps": 3}
c = ledger.build_round_row(rep_claude, {"worker": "sonnet", "task_id": "t-1"})
l = ledger.build_round_row(rep_local, {"task_id": "t-2"})
h = ledger.build_round_row(rep_local, {"task_id": "t-3", "effort": "hard"})
print("claude", c["worker"], c["tokens_in"], c["tokens_out"], c["tokens_cache"], c["cost_usd"])
print("local", l["worker"], l["tokens_in"], l["tokens_out"], l["tokens_cache"], l["cost_usd"])
print("hard", h["worker"])
print("order", list(c) == list(ledger.ROUND_KEYS), "ts-last", list(c)[-1] == "ts")
bad = ledger.build_round_row({"tokens_in": "x", "tokens_out": -4, "tokens_cache": True, "cost_usd": float("nan")}, {"worker": "opus"})
print("bad", bad["tokens_in"], bad["tokens_out"], bad["tokens_cache"], bad["cost_usd"])
inf = ledger.build_round_row({"cost_usd": 1e300}, {"worker": "opus"})
print("inf", inf["cost_usd"])
wk = ledger.build_round_row({}, {"worker": "gpt-evil"})
print("worker-unknown", wk["worker"])
PY
check "a Claude round row carries its tier and its usage" 'grep -qx "claude sonnet 215 262 12900 0.0421" "$T/rows.out"'
check "a local round row has the keys, null usage, worker local" 'grep -qx "local local None None None None" "$T/rows.out"'
check "a --hard local round is worker local-hard" 'grep -qx "hard local-hard" "$T/rows.out"'
check "the key order is the schema's, ts still last" 'grep -qx "order True ts-last True" "$T/rows.out"'
check "hostile usage values land null, never as a number" 'grep -qx "bad None None None None" "$T/rows.out"'
check "an absurd cost lands null" 'grep -qx "inf None" "$T/rows.out"'
check "an unknown worker label is not stored as written" '! grep -q "gpt-evil" "$T/rows.out"'

# ---------------------------------- 2. delegate usage: by day, task and slice -------------
today=$(date -u +%Y-%m-%d); yday=$(date -u -d "yesterday" +%Y-%m-%d); old=$(date -u -d "20 days ago" +%Y-%m-%d)
row() { # DAY TASK CHAIN WORKER COST TOKENS_IN — a round row as this build writes it
  printf '{"kind":"round","schema":4,"task_id":"%s","chain":%s,"worker":"%s","round":1,"status":"done","tokens_in":%s,"tokens_out":10,"tokens_cache":100,"cost_usd":%s,"ts":"%sT12:00:00Z","round_end":"%sT12:00:00Z"}\n' \
    "$2" "$( [ "$3" = - ] && echo null || echo "\"$3\"")" "$4" "$6" "$5" "$1" "$1"; }
{ row "$today" t-a ch1 sonnet 0.50 100; row "$today" t-a ch1 sonnet 0.25 50; row "$today" t-b ch1 opus 1.00 200
  row "$yday" t-c ch2 opus 2.00 300; row "$old" t-d ch2 sonnet 4.00 400; row "$today" t-e - sonnet 0.10 10
  row "$today" t-l ch1 local null 0
  printf '{"kind":"round","schema":4,"task_id":"t-m","worker":"sonnet","cost_usd":1.0,"status":"done"}\n'   # no ts at all
} > "$L"
DL usage > "$T/u.out" 2>&1; rc=$?
check "usage: exits 0" '[ $rc -eq 0 ]'
check "usage: the all-time total counts every Claude round with a ts" 'grep -qE "^total +\\$?8\\.85" "$T/u.out" || grep -qE "total.*8\\.85" "$T/u.out"'
check "usage: local rounds are not Claude spend" '! grep -q "t-l" "$T/u.out"'
check "usage: by day, today's spend is the sum of today's rounds" 'grep -E "^$today" "$T/u.out" | grep -q "1\\.85"'
check "usage: by task, t-a's two rounds add up" 'grep -E "t-a" "$T/u.out" | grep -q "0\\.75"'
check "usage: by slice, ch1 and ch2 are separate lines" 'grep -qE "ch1.*1\\.75" "$T/u.out" && grep -qE "ch2.*6\\.00" "$T/u.out"'
check "usage: a round without a chain is its own line, labelled" 'grep -qE "^ *-? *\\(no chain\\)|\\(no chain\\)" "$T/u.out"'
check "usage: a row with no date is counted apart, not lost" 'grep -qi "undated" "$T/u.out"'
DL usage --week > "$T/w.out" 2>&1; rc=$?
check "usage --week: exits 0 and leaves the 20-day-old round out" '[ $rc -eq 0 ] && ! grep -q "t-d" "$T/w.out" && grep -q "t-c" "$T/w.out"'
check "usage --week: the total is the week's (today + yesterday)" 'grep -qE "total.*3\\.85" "$T/w.out"'
DL usage --json > "$T/u.json" 2>&1
check "usage --json: valid JSON with the totals and the three breakdowns" 'python3 -I -c "
import json,sys
d=json.load(open(sys.argv[1]))
assert abs(d[\"total_usd\"]-8.85)<1e-9, d[\"total_usd\"]
assert set(d)>={\"total_usd\",\"days\",\"tasks\",\"slices\",\"since\"}
assert abs(sum(x[\"usd\"] for x in d[\"days\"].values())+d[\"undated_usd\"]-d[\"total_usd\"])<1e-9
" "$T/u.json"'
DL usage --since "$yday" > "$T/s.out" 2>&1
check "usage --since DATE: that day and later" 'grep -q "t-c" "$T/s.out" && ! grep -q "t-d" "$T/s.out"'
DL usage --since notadate > "$T/s.out" 2>&1; rc=$?
check "usage --since: a bad date is refused in words" '[ $rc -ne 0 ] && grep -qi "YYYY-MM-DD" "$T/s.out"'
DL usage --nope > "$T/s.out" 2>&1; rc=$?
check "usage: an unknown flag is refused with the usage line" '[ $rc -ne 0 ] && grep -q "delegate usage" "$T/s.out"'

# hostile rows: usage clamps what it reads
{ row "$today" t-h1 ch9 sonnet -5.00 1; row "$today" t-h2 ch9 sonnet 1e300 1
  printf '{"kind":"round","schema":4,"task_id":"t-h3","chain":"ch9","worker":"sonnet","cost_usd":"free","ts":"%sT00:00:00Z"}\n' "$today"
  printf '{"kind":"round","schema":4,"task_id":"t-h4","chain":"ch9","worker":"sonnet","cost_usd":true,"ts":"%sT00:00:00Z"}\n' "$today"
  printf '{"kind":"round","schema":4,"task_id":["x"],"chain":{"a":1},"worker":"sonnet","cost_usd":0.5,"ts":"%sT00:00:00Z"}\n' "$today"
  printf '{"kind":"round","schema":4,"task_id":"t-h6","worker":"sonnet","cost_usd":0.5,"ts":12345}\n'
  printf 'not json at all\n[1,2]\n{"kind":"round","schema":99,"worker":"sonnet","cost_usd":100}\n{"kind":"telemetry","cost_usd":100}\n'
  row "$today" t-ok ch9 opus 0.20 5
  printf '{"kind":"round","schema":4,"task_id":"t-h7","chain":"ch9","worker":"sonnet","cost_usd":0.30,"ts":"%sT00:00:00Z"' "$today"   # killed mid-write
} > "$T/hostile.jsonl"
LEDGER=$T/hostile.jsonl DL usage --json > "$T/h.json" 2>&1; rc=$?
check "hostile ledger: no crash, valid JSON" '[ $rc -eq 0 ] && python3 -I -c "import json,sys;json.load(open(sys.argv[1]))" "$T/h.json"'
check "hostile ledger: negative, absurd, string and boolean costs count as 0; the good row counts" 'python3 -I -c "
import json,sys
d=json.load(open(sys.argv[1]))
assert abs(d[\"total_usd\"]-1.2)<1e-9, d[\"total_usd\"]
" "$T/h.json"'
check "hostile ledger: rows of a newer schema or unknown kind are skipped, not summed" 'python3 -I -c "
import json,sys
d=json.load(open(sys.argv[1])); assert d[\"total_usd\"] < 50
" "$T/h.json"'
check "hostile ledger: a non-string task or chain is labelled, not a crash" 'LEDGER=$T/hostile.jsonl DL usage > "$T/h.txt" 2>&1 && grep -q "total" "$T/h.txt"'
: > "$T/empty.jsonl"
LEDGER=$T/empty.jsonl DL usage > "$T/e.out" 2>&1; rc=$?
check "an empty ledger: exit 0 and a plain zero" '[ $rc -eq 0 ] && grep -qE "0\\.00" "$T/e.out"'
LEDGER=$T/missing.jsonl DL usage > "$T/e.out" 2>&1; rc=$?
check "a missing ledger: exit 0 and a plain zero" '[ $rc -eq 0 ] && grep -qE "0\\.00" "$T/e.out"'
LEDGER=off DL usage > "$T/e.out" 2>&1; rc=$?
check "the ledger off: exit 0, says so" '[ $rc -eq 0 ] && grep -qi "off" "$T/e.out"'

# ----------------------------- 3. a real Claude round writes its row (end to end) ---------
# the same rig as test_claude_worker: a stub claude replays a recorded stream
mkdir -p "$T/bin" "$T/keys" "$T/wt"
printf 'sk-ant-oat01-FAKEFAKEFAKE-test_token_0123456789abcdef\n' > "$T/keys/claude"; chmod 600 "$T/keys/claude"
printf 'k\n' > "$T/keys/api"; chmod 600 "$T/keys/api"
printf '#!/bin/sh\n[ "$1" = --version ] && echo 2.0.0-stub\nexit 0\n' > "$T/bin/opencode"
printf '#!/bin/sh\n[ "$1" = --version ] && echo 2.0.0-stub\ncat > /dev/null\necho hi > hello.txt\ncat "%s/ok.jsonl"\n' "$here/tests/fixtures/claude" > "$T/bin/claude"
chmod +x "$T/bin/opencode" "$T/bin/claude"
R=$T/src/app; mkdir -p "$R"; git -C "$R" init -q -b main
git -C "$R" -c user.name=t -c user.email=t@example.invalid commit -q --allow-empty -m init
printf '# Task\nWrite hello.txt.\n' > "$T/spec.md"
: > "$L"
env -i HOME="$T/home" PATH="$T/bin:/usr/bin:/bin" DELEGATE_CONFIG="$T/none.env" DELEGATE_STATE="$T/state" DELEGATE_WORKTREES="$T/wt" \
  DELEGATE_CACHE="$T/cache" DELEGATE_GRANTS_DIR="$T/grants" DELEGATE_LEDGER="$L" DELEGATE_PROGRESS=0 DELEGATE_PRUNE_DAYS=0 \
  DELEGATE_RUNNER=native DELEGATE_EGRESS=open DELEGATE_BASE_URLS=http://127.0.0.1:9/v1 DELEGATE_API_KEY_FILE="$T/keys/api" DELEGATE_MODEL=m \
  DELEGATE_CLAUDE_SONNET=claude-sonnet-stub DELEGATE_CLAUDE_TOKEN_FILE="$T/keys/claude" \
  GIT_AUTHOR_NAME=t GIT_AUTHOR_EMAIL=t@example.invalid GIT_COMMITTER_NAME=t GIT_COMMITTER_EMAIL=t@example.invalid \
  "$here/bin/delegate" run "$T/spec.md" --repo "$R" --name usage-e2e --worker sonnet > "$T/run.out" 2>&1
check "e2e: the round ran" 'grep -q "worker said: done" "$T/run.out" || { tail -5 "$T/run.out"; false; }'
check "e2e: its ledger row says sonnet, with the stream's usage and cost" 'python3 -I -c "
import json,sys
rows=[json.loads(l) for l in open(sys.argv[1])]
r=[x for x in rows if x[\"kind\"]==\"round\"][0]
assert (r[\"worker\"],r[\"tokens_in\"],r[\"tokens_out\"],r[\"tokens_cache\"],r[\"cost_usd\"])==(\"sonnet\",215,262,12900,0.0421), r
" "$L"'
check "e2e: the timeline row has steps read from the stream" 'python3 -I -c "
import json,sys
rows=[json.loads(l) for l in open(sys.argv[1])]
t=[x for x in rows if x[\"kind\"]==\"timeline\"][0]
assert len(t[\"steps\"])==4, len(t[\"steps\"])
" "$L"'
LEDGER=$L DL usage > "$T/u2.out" 2>&1
check "e2e: delegate usage shows that round's spend" 'grep -q "0\\.04" "$T/u2.out" && grep -q "usage-e2e" "$T/u2.out"'

echo
[ "$fail" = 0 ] && echo "all passed" || { echo "FAILED"; exit 1; }
