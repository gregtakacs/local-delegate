#!/bin/bash
# Part B of the Claude worker design: who works on a step. The tiers (local, local-hard, sonnet,
# opus), `--worker`, the plan's "worker"/"why", the dial (`delegate budget frugal|balanced|fast`),
# the escalation ladders, the weekly cap and `delegate chain --check`'s refusal of `local` on a step
# whose `why` names a security order. The owner steers with ONE dial; an explicit tier is never
# moved by it; the cap is the ledger's figure. A fake `delegate` (the test_chain pattern) records
# what the chain asked of it; no docker, no network, no model, no real home.
set -u
here=$(cd "$(dirname "$0")/.." && pwd)
T=$(mktemp -d); trap 'rm -rf "$T"' EXIT
fail=0; check(){ if eval "$2"; then echo "ok   $1"; else echo "FAIL $1"; fail=1; fi; }
R=$here/lib/route.py
today=$(date -u +%Y-%m-%d); old=$(date -u -d "20 days ago" +%Y-%m-%d)
mkdir -p "$T/home"
printf 'sk-ant-oat01-FAKEFAKEFAKE-test_token_0123456789abcdef\n' > "$T/tok"; chmod 600 "$T/tok"
# a ledger with $spent dollars of Claude spend this week (and 100 dollars 20 days ago, which never counts)
mkled() { # SPENT
  { printf '{"kind":"round","schema":4,"task_id":"t-1","chain":"c","worker":"sonnet","cost_usd":%s,"ts":"%sT10:00:00Z"}\n' "$1" "$today"
    printf '{"kind":"round","schema":4,"task_id":"t-0","chain":"c","worker":"opus","cost_usd":100,"ts":"%sT10:00:00Z"}\n' "$old"
    printf '{"kind":"round","schema":4,"task_id":"t-L","chain":"c","worker":"local","cost_usd":null,"ts":"%sT10:00:00Z"}\n' "$today"; } > "$T/ledger.jsonl"; }
mkled 0
# start WORKER [ENV...]: route.py start in a clean environment
start() { local w=$1; shift
  env -i HOME="$T/home" PATH=/usr/bin:/bin DELEGATE_LEDGER="$T/ledger.jsonl" "$@" python3 -I "$R" start --worker "$w" 2> "$T/err" ; }
CL=(DELEGATE_CLAUDE_TOKEN_FILE="$T/tok" DELEGATE_CLAUDE_SONNET=m-sonnet DELEGATE_CLAUDE_OPUS=m-opus)

# --------------------------------------------- 1. the start tier: the dial decides auto only
check "auto, default dial (balanced): local" '[ "$(start auto "${CL[@]}" | cut -f1)" = local ]'
check "auto, frugal: local" '[ "$(start auto "${CL[@]}" DELEGATE_BUDGET=frugal | cut -f1)" = local ]'
check "auto, fast: sonnet" '[ "$(start auto "${CL[@]}" DELEGATE_BUDGET=fast | cut -f1)" = sonnet ]'
check "the reason names the dial" 'start auto "${CL[@]}" DELEGATE_BUDGET=fast | cut -f2 | grep -q "dial fast"'
check "auto, fast, but Claude not configured: local, and it says why" '[ "$(start auto DELEGATE_BUDGET=fast | cut -f1)" = local ] && start auto DELEGATE_BUDGET=fast | cut -f2 | grep -q "not configured"'
check "auto, fast, no token file: local (a model id alone is not a worker)" '[ "$(start auto DELEGATE_CLAUDE_SONNET=m DELEGATE_BUDGET=fast | cut -f1)" = local ]'
check "auto + xhigh on a local start: local-hard" '[ "$(env -i HOME=$T/home PATH=/usr/bin:/bin DELEGATE_LEDGER=$T/ledger.jsonl python3 -I $R start --worker auto --xhigh | cut -f1)" = local-hard ]'
for d in frugal balanced fast; do
  for w in local local-hard sonnet opus; do
    check "explicit $w is $w under $d (the dial never moves it)" '[ "$(start $w "${CL[@]}" DELEGATE_BUDGET=$d | cut -f1)" = $w ]'
  done
done
check "explicit sonnet with Claude unconfigured is refused in words" 'start sonnet; [ $? -eq 2 ] && grep -q "not configured" "$T/err"'
check "an unknown worker is refused" 'start gpt "${CL[@]}"; [ $? -eq 2 ] && grep -q "worker must be" "$T/err"'
check "an unknown dial is refused in words, naming the command that sets it" 'start auto "${CL[@]}" DELEGATE_BUDGET=turbo; [ $? -eq 2 ] && grep -q "delegate budget" "$T/err"'
check "the dial is case-insensitive" '[ "$(start auto "${CL[@]}" DELEGATE_BUDGET=FAST | cut -f1)" = sonnet ]'

# ---------------------------------------------------------------- 2. the weekly cap ------
mkled 4.00
check "cap unset: spend is irrelevant" '[ "$(start auto "${CL[@]}" DELEGATE_BUDGET=fast | cut -f1)" = sonnet ]'
check "under the cap: normal" '[ "$(start auto "${CL[@]}" DELEGATE_BUDGET=fast DELEGATE_CLAUDE_WEEKLY_USD=5 | cut -f1)" = sonnet ]'
check "the old (20-day) spend never counts toward the week" '[ "$(start auto "${CL[@]}" DELEGATE_BUDGET=fast DELEGATE_CLAUDE_WEEKLY_USD=50 | cut -f1)" = sonnet ]'
check "at the cap: auto resolves to local whatever the dial" '[ "$(start auto "${CL[@]}" DELEGATE_BUDGET=fast DELEGATE_CLAUDE_WEEKLY_USD=4 | cut -f1)" = local ]'
check "...and says it was the cap, with the figures" 'start auto "${CL[@]}" DELEGATE_BUDGET=fast DELEGATE_CLAUDE_WEEKLY_USD=4 | cut -f2 | grep -q "cap.*4.00"'
check "at the cap: an explicit sonnet/opus step stops (exit 3), spend and cap in words" 'start opus "${CL[@]}" DELEGATE_CLAUDE_WEEKLY_USD=3.5; [ $? -eq 3 ] && grep -q "4.00" "$T/err" && grep -q "3.50" "$T/err" && grep -qi "budget" "$T/err"'
check "at the cap: an explicit local step is untouched" '[ "$(start local "${CL[@]}" DELEGATE_CLAUDE_WEEKLY_USD=1 | cut -f1)" = local ]'
for bad in abc 0 -3 nan inf 1e400 "5 dollars"; do
  check "a bad cap '$bad' is refused in words" 'start auto "${CL[@]}" DELEGATE_CLAUDE_WEEKLY_USD="$bad"; [ $? -eq 2 ] && grep -q "DELEGATE_CLAUDE_WEEKLY_USD" "$T/err"'
done
check "an empty cap means none" '[ "$(start auto "${CL[@]}" DELEGATE_BUDGET=fast DELEGATE_CLAUDE_WEEKLY_USD= | cut -f1)" = sonnet ]'
check "the ledger off: a cap cannot be checked, spend counts as 0, nothing breaks" '[ "$(start auto "${CL[@]}" DELEGATE_BUDGET=fast DELEGATE_CLAUDE_WEEKLY_USD=1 DELEGATE_LEDGER=off | cut -f1)" = sonnet ]'
printf 'garbage\n[1]\n{"kind":"round","schema":4,"worker":"sonnet","cost_usd":-100,"ts":"%sT00:00:00Z"}\n' "$today" > "$T/ledger.jsonl"
check "a hostile ledger cannot lower the spend below zero or crash the resolution" '[ "$(start auto "${CL[@]}" DELEGATE_BUDGET=fast DELEGATE_CLAUDE_WEEKLY_USD=1 | cut -f1)" = sonnet ]'
mkled 0

# --------------------------------------------------------- 3. `delegate budget` ---------
CFG=$T/config.env
DB() { env -i HOME="$T/home" PATH=/usr/bin:/bin DELEGATE_CONFIG="$CFG" DELEGATE_STATE="$T/state" DELEGATE_LEDGER="$T/ledger.jsonl" \
  "$here/bin/delegate" budget "$@"; }
check "budget: no config and no argument prints the default" '[ "$(DB 2>&1)" = "balanced" ] || DB 2>&1 | grep -q "balanced"'
printf '# my settings\nDELEGATE_MODEL=m-x\nDELEGATE_BASE_URLS="http://example.invalid/v1"\n' > "$CFG"; chmod 600 "$CFG"
DB fast > "$T/b.out" 2>&1; rc=$?
check "budget fast: exits 0 and says so" '[ $rc -eq 0 ] && grep -q "fast" "$T/b.out"'
check "budget fast: the config line is written, the rest untouched" 'grep -qx "DELEGATE_BUDGET=fast" "$CFG" && grep -qx "DELEGATE_MODEL=m-x" "$CFG" && grep -q "^# my settings" "$CFG" && grep -q "example.invalid" "$CFG"'
DB frugal >/dev/null 2>&1
check "budget frugal: replaces the line, never adds a second" '[ "$(grep -c "^DELEGATE_BUDGET=" "$CFG")" = 1 ] && grep -qx "DELEGATE_BUDGET=frugal" "$CFG"'
check "budget (no argument) prints the dial now set" 'DB 2>&1 | grep -q "frugal"'
printf '#DELEGATE_BUDGET=fast\nDELEGATE_BUDGET="balanced"  # x\n' > "$CFG"
DB fast >/dev/null 2>&1
check "budget: a commented example line is left alone, the live (quoted) line is replaced" 'grep -qx "#DELEGATE_BUDGET=fast" "$CFG" && [ "$(grep -c "^DELEGATE_BUDGET=" "$CFG")" = 1 ] && grep -qx "DELEGATE_BUDGET=fast" "$CFG"'
cp "$CFG" "$T/cfg.before"
DB turbo > "$T/b.out" 2>&1; rc=$?
check "budget turbo: refused in words, config unchanged" '[ $rc -ne 0 ] && grep -q "frugal.*balanced.*fast" "$T/b.out" && cmp -s "$CFG" "$T/cfg.before"'
DB fast extra > "$T/b.out" 2>&1; rc=$?
check "budget: two arguments refused" '[ $rc -ne 0 ]'
rm -f "$CFG"; DB balanced >/dev/null 2>&1
check "budget: no config file yet: created, mode 600" '[ -f "$CFG" ] && [ "$(stat -c %a "$CFG")" = 600 ] && grep -qx "DELEGATE_BUDGET=balanced" "$CFG"'
printf 'DELEGATE_BUDGET=turbo\n' > "$CFG"
DB > "$T/b.out" 2>&1; rc=$?
check "budget: a bad value already in the config is reported in words, and `delegate budget balanced` fixes it" '[ $rc -ne 0 ] && grep -q "turbo" "$T/b.out" && DB balanced >/dev/null 2>&1 && grep -qx "DELEGATE_BUDGET=balanced" "$CFG"'

# ----------------------------------------------------------------- 4. chain plans -------
export DELEGATE_STATE=$T/state DELEGATE_CHAIN_BIN=$T/fake-delegate SCRIPT=$T/script HOME=$T/home
mkdir -p "$DELEGATE_STATE" "$SCRIPT" "$T/repo/docs"
git -C "$T/repo" init -q -b main && touch "$T/repo/docs/a.md" "$T/repo/docs/b.md" && git -C "$T/repo" add -A \
  && git -C "$T/repo" -c user.name=t -c user.email=t@t commit -qm i
cat > "$T/fake-delegate" <<'F'
#!/bin/bash
# fake: records every call; statuses from $SCRIPT/<step> (one per round, default done)
cmd=$1; shift
echo "$cmd $*" >> "$DELEGATE_STATE/calls.log"
if [ "$cmd" = run ]; then
  while [ $# -gt 0 ]; do case "$1" in --name) name=$2; shift 2;; *) shift;; esac; done; id="repo-$name"
elif [ "$cmd" = continue ]; then id=$1; name=${id#repo-}
else exit 0; fi
d=$DELEGATE_STATE/$id/rounds; mkdir -p $d; n=$(( $(ls $d | wc -l) + 1 )); mkdir $d/$n
st=$(sed -n "${n}p" "$SCRIPT/$name" 2>/dev/null); st=${st:-done}
printf '{"status":"%s","verify_rc":%s}\n' "$st" "$([ "$st" = done-but-verify-failed ] && echo 1 || echo 0)" > $d/$n/report.json
echo "boom" > $d/$n/verify.log
F
chmod +x "$T/fake-delegate"
CHE=(env DELEGATE_LEDGER="$T/ledger.jsonl" DELEGATE_CLAUDE_TOKEN_FILE="$T/tok" DELEGATE_CLAUDE_SONNET=m-sonnet DELEGATE_CLAUDE_OPUS=m-opus DELEGATE_MODEL=m-n DELEGATE_MODEL_HARD=m-h)
plan() { # JSON-STEPS-FRAGMENT EXTRA-PLAN-KEYS -> $T/plan.json
  printf '{"name":"t","repo":"%s","base":"main","retries":0%s,"steps":[%s]}' "$T/repo" "${2:+,$2}" "$1" > "$T/plan.json"; }
A='{"name":"a","spec":"docs/a.md","verify":"true"}'
fresh() { rm -rf "$DELEGATE_STATE"; mkdir -p "$DELEGATE_STATE"; : > "$DELEGATE_STATE/calls.log"; }
chain() { "${CHE[@]}" "$@" python3 -I "$here/lib/chain.py" "$T/plan.json" > "$T/chain.out" 2> "$T/chain.err"; }
calls() { cat "$DELEGATE_STATE/calls.log" | sed 's# --repo [^ ]*##; s# --verify .*##; s# /[^ ]*/spec[^ ]*##; s#/[^ ]*chain-retry.md##'; }

# a. the default plan and dial (balanced): local -> local-hard -> one sonnet round -> stop
fresh; plan "$A"; printf 'done-but-verify-failed\ndone-but-verify-failed\ndone-but-verify-failed\n' > "$SCRIPT/a"
chain DELEGATE_BUDGET=balanced; rc=$?
check "balanced: a step that keeps failing stops (exit 3)" '[ $rc -eq 3 ]'
check "balanced: the step started local (no --worker on the run)" '! grep "^run " "$DELEGATE_STATE/calls.log" | grep -q -- "--worker"'
check "balanced: failing after its retries it climbs to the hard model" 'grep "^continue " "$DELEGATE_STATE/calls.log" | sed -n 1p | grep -q -- "--hard"'
check "balanced: then one sonnet round" 'grep "^continue " "$DELEGATE_STATE/calls.log" | sed -n 2p | grep -q -- "--worker sonnet"'
check "balanced: and then it stops: two continues, never opus" '[ "$(grep -c "^continue " "$DELEGATE_STATE/calls.log")" = 2 ] && ! grep -q -- "--worker opus" "$DELEGATE_STATE/calls.log"'
check "balanced: the stop says which tiers were tried" 'grep -q "sonnet" "$T/chain.err"'
check "the chain prints, per step, the tier it resolved to and why" 'grep -q "step 1/1 a: worker local" "$T/chain.err" && grep -q "dial balanced" "$T/chain.err"'

# b. frugal: local -> local-hard -> stop
fresh; plan "$A"; printf 'done-but-verify-failed\ndone-but-verify-failed\n' > "$SCRIPT/a"
chain DELEGATE_BUDGET=frugal; rc=$?
check "frugal: stops after the hard model, never a Claude round" '[ $rc -eq 3 ] && [ "$(grep -c "^continue " "$DELEGATE_STATE/calls.log")" = 1 ] && ! grep -q -- "--worker" "$DELEGATE_STATE/calls.log"'

# c. fast: sonnet -> opus -> stop
fresh; plan "$A"; printf 'done-but-verify-failed\ndone-but-verify-failed\ndone-but-verify-failed\n' > "$SCRIPT/a"
chain DELEGATE_BUDGET=fast; rc=$?
check "fast: the step starts on sonnet" '[ $rc -eq 3 ] && grep "^run " "$DELEGATE_STATE/calls.log" | grep -q -- "--worker sonnet"'
check "fast: failing, one round on opus, then stop" '[ "$(grep -c "^continue " "$DELEGATE_STATE/calls.log")" = 1 ] && grep "^continue " "$DELEGATE_STATE/calls.log" | grep -q -- "--worker opus"'
check "fast: the hard-level worker is never part of the Claude ladder" '! grep -q -- "--hard" "$DELEGATE_STATE/calls.log"'
fresh; plan "$A" '"retries":1'; printf 'done-but-verify-failed\ndone\n' > "$SCRIPT/a"
chain DELEGATE_BUDGET=fast; rc=$?
check "fast: a step that is accepted on sonnet never reaches opus" '[ $rc -eq 0 ] && ! grep -q -- "--worker opus" "$DELEGATE_STATE/calls.log" && grep -q "worker sonnet" "$T/chain.out"'
check "the summary prints the dial and the tier each step ran on" 'grep -q "dial: fast" "$T/chain.out" && grep -q "sonnet" "$T/chain.out"'

# d. an explicit tier is never changed by the dial, and has no rung above it
for d in frugal balanced fast; do
  fresh; plan '{"name":"a","spec":"docs/a.md","verify":"true","worker":"opus","why":"auth boundary: a standing order"}'
  printf 'done-but-verify-failed\ndone-but-verify-failed\n' > "$SCRIPT/a"
  chain DELEGATE_BUDGET=$d; rc=$?
  check "explicit opus under $d: runs on opus, one round, stops (no escalation, no dial)" '[ $rc -eq 3 ] && grep "^run " "$DELEGATE_STATE/calls.log" | grep -q -- "--worker opus" && ! grep -q "^continue" "$DELEGATE_STATE/calls.log"'
done
check "the standing order's why is printed with the tier" 'grep -q "auth boundary" "$T/chain.err"'
fresh; plan '{"name":"a","spec":"docs/a.md","verify":"true","worker":"local"}'; printf 'done-but-verify-failed\ndone-but-verify-failed\n' > "$SCRIPT/a"
chain DELEGATE_BUDGET=balanced; rc=$?
check "explicit local keeps today's escalation (the hard model) and never reaches sonnet, even under balanced" '[ $rc -eq 3 ] && grep "^continue " "$DELEGATE_STATE/calls.log" | grep -q -- "--hard" && ! grep -q -- "--worker" "$DELEGATE_STATE/calls.log"'
fresh; plan "$A" '"worker":"sonnet"'; printf 'done\n' > "$SCRIPT/a"; chain DELEGATE_BUDGET=frugal
check "a plan-level worker is every step's default" 'grep "^run " "$DELEGATE_STATE/calls.log" | grep -q -- "--worker sonnet"'
fresh; plan '{"name":"a","spec":"docs/a.md","verify":"true","worker":"auto"}' '"worker":"opus","escalate":false'; printf 'done-but-verify-failed\n' > "$SCRIPT/a"; chain DELEGATE_BUDGET=balanced; rc=$?
check "a step's own worker beats the plan's; the plan's escalate:false stops every ladder" '[ $rc -eq 3 ] && ! grep -q "^run .*--worker opus" "$DELEGATE_STATE/calls.log" && ! grep -q "^continue" "$DELEGATE_STATE/calls.log"'

# e. Claude not configured: balanced behaves exactly as before (hard model, then stop)
fresh; plan "$A"; printf 'done-but-verify-failed\ndone-but-verify-failed\ndone-but-verify-failed\n' > "$SCRIPT/a"
env DELEGATE_LEDGER="$T/ledger.jsonl" DELEGATE_MODEL=m-n DELEGATE_MODEL_HARD=m-h DELEGATE_BUDGET=balanced python3 -I "$here/lib/chain.py" "$T/plan.json" > "$T/chain.out" 2> "$T/chain.err"; rc=$?
check "balanced, Claude not configured: local, the hard model, stop; no Claude round" '[ $rc -eq 3 ] && [ "$(grep -c "^continue " "$DELEGATE_STATE/calls.log")" = 1 ] && ! grep -q -- "--worker" "$DELEGATE_STATE/calls.log"'

# f. the weekly cap in a chain
mkled 6.00
fresh; plan '{"name":"a","spec":"docs/a.md","verify":"true","worker":"opus","why":"signing"}'; printf 'done\n' > "$SCRIPT/a"
chain DELEGATE_BUDGET=fast DELEGATE_CLAUDE_WEEKLY_USD=5; rc=$?
check "cap reached, explicit opus step: the chain stops (exit 3) before running it" '[ $rc -eq 3 ] && ! grep -q "^run" "$DELEGATE_STATE/calls.log"'
check "...with the spend and the cap in words, and the status budget" 'grep -q "6.00" "$T/chain.err" && grep -q "5.00" "$T/chain.err" && grep -qi "budget" "$T/chain.err"'
check "...the step's state says budget (a later run resumes it)" 'grep -q "\"budget\"" "$DELEGATE_STATE"/chain-t*.json 2>/dev/null || grep -rq "\"budget\"" "$DELEGATE_STATE" --include="*.json"'
fresh; plan "$A"; printf 'done\n' > "$SCRIPT/a"
chain DELEGATE_BUDGET=fast DELEGATE_CLAUDE_WEEKLY_USD=5; rc=$?
check "cap reached, auto step under fast: it runs local instead" '[ $rc -eq 0 ] && ! grep -q -- "--worker" "$DELEGATE_STATE/calls.log" && grep -q "cap" "$T/chain.err"'
mkled 4.00
fresh; plan "$A"; printf 'done-but-verify-failed\ndone-but-verify-failed\ndone-but-verify-failed\n' > "$SCRIPT/a"
chain DELEGATE_BUDGET=balanced DELEGATE_CLAUDE_WEEKLY_USD=5; rc=$?
check "balanced, under the cap: the sonnet rung is climbed" 'grep -q -- "--worker sonnet" "$DELEGATE_STATE/calls.log"'
mkled 6.00
fresh; plan "$A"; printf 'done-but-verify-failed\ndone-but-verify-failed\ndone-but-verify-failed\n' > "$SCRIPT/a"
chain DELEGATE_BUDGET=balanced DELEGATE_CLAUDE_WEEKLY_USD=5; rc=$?
check "balanced, cap reached: the sonnet rung is not climbed, the chain stops in words" '[ $rc -eq 3 ] && ! grep -q -- "--worker sonnet" "$DELEGATE_STATE/calls.log" && grep -qi "budget\|cap" "$T/chain.err"'
mkled 0

# g. chain --check: the lint, the standing orders, the printout
check_plan() { "${CHE[@]}" "$@" python3 -I "$here/lib/chain.py" "$T/plan.json" --check > "$T/check.out" 2>&1; }
plan '{"name":"a","spec":"docs/a.md","verify":"true","worker":"local","why":"security: token handling"}'
check_plan DELEGATE_BUDGET=balanced; rc=$?
check "--check refuses local on a step whose why names a security order" '[ $rc -eq 2 ] && grep -q "step a" "$T/check.out" && grep -qi "security" "$T/check.out" && grep -qi "sonnet or opus\|opus" "$T/check.out"'
plan '{"name":"a","spec":"docs/a.md","verify":"true","worker":"local-hard","why":"crypto signing of releases"}'
check_plan DELEGATE_BUDGET=balanced; rc=$?
check "--check refuses local-hard there too (it is still the self-hosted worker)" '[ $rc -eq 2 ]'
plan '{"name":"a","spec":"docs/a.md","verify":"true","why":"permissions on the sandbox"}'
check_plan DELEGATE_BUDGET=fast; rc=$?
check "--check refuses auto on a step bound by a security order (auto may resolve to local)" '[ $rc -eq 2 ] && grep -q "step a" "$T/check.out"'
plan '{"name":"a","spec":"docs/a.md","verify":"true","worker":"opus","why":"security: token handling"}'
check_plan DELEGATE_BUDGET=balanced; rc=$?
check "--check accepts opus there" '[ $rc -eq 0 ]'
plan '{"name":"a","spec":"docs/a.md","verify":"true","worker":"sonnet","why":"auth"}'
check_plan DELEGATE_BUDGET=balanced; rc=$?
check "--check accepts sonnet there (the order says Claude, not which)" '[ $rc -eq 0 ]'
plan '{"name":"a","spec":"docs/a.md","verify":"true","worker":"local","why":"pattern-following refactor"}'
check_plan DELEGATE_BUDGET=balanced; rc=$?
check "--check accepts local with an ordinary why" '[ $rc -eq 0 ]'
plan '{"name":"a","spec":"docs/a.md","verify":"true","worker":"local","why":"a tokenizer rewrite"}'
check_plan DELEGATE_BUDGET=balanced; rc=$?
check "the security words are whole words: 'tokenizer' is not 'token'" '[ $rc -eq 0 ]'
plan '{"name":"a","spec":"docs/a.md","verify":"true","worker":"gpt"}'
check_plan DELEGATE_BUDGET=balanced; rc=$?
check "--check refuses an unknown worker, naming the step" '[ $rc -eq 2 ] && grep -q "step a" "$T/check.out" && grep -q "worker" "$T/check.out"'
plan '{"name":"a","spec":"docs/a.md","verify":"true","worker":"opus","why":["x"]}'
check_plan DELEGATE_BUDGET=balanced; rc=$?
check "--check refuses a why that is not a string" '[ $rc -eq 2 ] && grep -q "why" "$T/check.out"'
plan "$A" '"worker":"turbo"'
check_plan DELEGATE_BUDGET=balanced; rc=$?
check "--check refuses an unknown plan-level worker" '[ $rc -eq 2 ]'
plan "$A,"'{"name":"b","spec":"docs/b.md","verify":"true","worker":"opus","why":"signing"}'
check_plan DELEGATE_BUDGET=fast; rc=$?
check "--check prints each step's resolved tier, its reason, and the dial" '[ $rc -eq 0 ] && grep -q "dial: fast" "$T/check.out" && grep -qE "^ +worker: sonnet \(dial fast" "$T/check.out" && grep -qE "^ +worker: opus \(explicit.*signing" "$T/check.out"'
check_plan DELEGATE_BUDGET=turbo; rc=$?
check "--check with a bad dial in the environment refuses in words" '[ $rc -eq 2 ] && grep -q "delegate budget" "$T/check.out"'
check_plan DELEGATE_BUDGET=balanced DELEGATE_CLAUDE_WEEKLY_USD=oops; rc=$?
check "--check with a bad cap refuses in words" '[ $rc -eq 2 ] && grep -q "DELEGATE_CLAUDE_WEEKLY_USD" "$T/check.out"'

# ------------------------- 5. delegate run / continue: --worker, the dial, a tier change --
mkdir -p "$T/bin" "$T/keys" "$T/wt"
printf 'k\n' > "$T/keys/api"; chmod 600 "$T/keys/api"
# the local worker needs an endpoint that answers /models (a stub; no model behind it)
cat > "$T/stub-api.py" <<'PY'
import json, sys
from http.server import BaseHTTPRequestHandler, HTTPServer
class H(BaseHTTPRequestHandler):
    def log_message(self, *a): pass
    def do_GET(self):
        b = json.dumps({"object": "list", "data": [{"id": "m", "object": "model"}]}).encode()
        self.send_response(200); self.send_header("Content-Type", "application/json")
        self.send_header("Content-Length", str(len(b))); self.end_headers(); self.wfile.write(b)
s = HTTPServer(("127.0.0.1", 0), H)
open(sys.argv[1], "w").write(str(s.server_port))
s.serve_forever()
PY
python3 -I "$T/stub-api.py" "$T/port" & APIPID=$!
trap 'kill $APIPID 2>/dev/null; rm -rf "$T"' EXIT
for _ in $(seq 50); do [ -s "$T/port" ] && break; sleep 0.1; done
printf '#!/bin/sh\n[ "$1" = --version ] && echo 2.0.0-stub\necho OPENCODE >> "$STUB_LOG"\nexit 0\n' > "$T/bin/opencode"
printf '#!/bin/sh\n[ "$1" = --version ] && echo 2.0.0-stub\necho "claude $*" >> "$STUB_LOG"\ncat > /dev/null\necho hi > hello.txt\ncat "%s/tests/fixtures/claude/ok.jsonl"\n' "$here" > "$T/bin/claude"
chmod +x "$T/bin/opencode" "$T/bin/claude"
export STUB_LOG=$T/stub.log
git -C "$T/repo" -c user.name=t -c user.email=t@t commit -q --allow-empty -m two
printf '# Task\nWrite hello.txt.\n' > "$T/spec.md"
DLE=(env -i HOME="$T/home" PATH="$T/bin:/usr/bin:/bin" DELEGATE_CONFIG="$T/none.env" DELEGATE_WORKTREES="$T/wt" DELEGATE_CACHE="$T/cache"
  DELEGATE_GRANTS_DIR="$T/grants" DELEGATE_LEDGER="$T/led2.jsonl" DELEGATE_PROGRESS=0 DELEGATE_PRUNE_DAYS=0 DELEGATE_RUNNER=native
  DELEGATE_EGRESS=open DELEGATE_BASE_URLS="http://127.0.0.1:$(cat "$T/port")/v1" DELEGATE_API_KEY_FILE="$T/keys/api" DELEGATE_MODEL=m-local DELEGATE_MODEL_HARD=m-hard
  DELEGATE_CLAUDE_SONNET=claude-sonnet-stub DELEGATE_CLAUDE_OPUS=claude-opus-stub DELEGATE_CLAUDE_TOKEN_FILE="$T/tok" STUB_LOG="$STUB_LOG"
  GIT_AUTHOR_NAME=t GIT_AUTHOR_EMAIL=t@t GIT_COMMITTER_NAME=t GIT_COMMITTER_EMAIL=t@t)
drun() { rm -rf "$T/st" "$T/wt"; mkdir -p "$T/st" "$T/wt"; : > "$STUB_LOG"; "${DLE[@]}" DELEGATE_STATE="$T/st" "$@" > "$T/d.out" 2>&1; }
drun DELEGATE_BUDGET=fast "$here/bin/delegate" run "$T/spec.md" --repo "$T/repo" --name rt1 --verify true; rc=$?
check "delegate run with no --worker follows the dial: fast -> sonnet" '[ $rc -eq 0 ] && grep -q "^claude" "$STUB_LOG" && grep -q "WORKER=sonnet" "$T/st"/*/meta.env'
drun DELEGATE_BUDGET=balanced "$here/bin/delegate" run "$T/spec.md" --repo "$T/repo" --name rt2 --verify true; rc=$?
check "delegate run with no --worker, balanced: local as always (opencode ran, claude did not)" '[ $rc -eq 0 ] && grep -q OPENCODE "$STUB_LOG" && ! grep -q "^claude" "$STUB_LOG" && grep -q "WORKER=local" "$T/st"/*/meta.env'
drun DELEGATE_BUDGET=frugal "$here/bin/delegate" run "$T/spec.md" --repo "$T/repo" --name rt3 --verify true --worker opus; rc=$?
check "delegate run --worker opus under frugal: opus (an explicit tier ignores the dial)" '[ $rc -eq 0 ] && grep -q "claude-opus-stub" "$STUB_LOG" && grep -q "WORKER=opus" "$T/st"/*/meta.env'
drun DELEGATE_BUDGET=frugal "$here/bin/delegate" run "$T/spec.md" --repo "$T/repo" --name rt4 --verify true --worker local-hard; rc=$?
check "delegate run --worker local-hard: the hard level (EFFORT=hard), the local worker" '[ $rc -eq 0 ] && grep -q "EFFORT=hard" "$T/st"/*/meta.env && grep -q OPENCODE "$STUB_LOG"'
mkled 3.00; cp "$T/ledger.jsonl" "$T/led2.jsonl"
drun DELEGATE_BUDGET=fast DELEGATE_CLAUDE_WEEKLY_USD=1 "$here/bin/delegate" run "$T/spec.md" --repo "$T/repo" --name rt6 --verify true --worker opus; rc=$?
check "delegate run --worker opus at the cap: refused in words (budget), nothing ran" '[ $rc -ne 0 ] && grep -qi "budget" "$T/d.out" && grep -q "3.00" "$T/d.out" && [ ! -s "$STUB_LOG" ] && [ -z "$(ls "$T/st" 2>/dev/null)" ]'
drun DELEGATE_BUDGET=fast DELEGATE_CLAUDE_WEEKLY_USD=1 "$here/bin/delegate" run "$T/spec.md" --repo "$T/repo" --name rt7 --verify true; rc=$?
check "delegate run (auto) at the cap under fast: local" '[ $rc -eq 0 ] && grep -q OPENCODE "$STUB_LOG" && ! grep -q "^claude" "$STUB_LOG"'
: > "$T/led2.jsonl"
drun DELEGATE_BUDGET=turbo "$here/bin/delegate" run "$T/spec.md" --repo "$T/repo" --name rt8 --verify true; rc=$?
check "delegate run with a bad dial: refused in words, nothing ran" '[ $rc -ne 0 ] && grep -q "delegate budget" "$T/d.out" && [ ! -s "$STUB_LOG" ]'
drun DELEGATE_BUDGET=balanced "$here/bin/delegate" run "$T/spec.md" --repo "$T/repo" --name rt9 --verify true --worker gpt; rc=$?
check "delegate run --worker gpt: refused" '[ $rc -ne 0 ] && grep -qi "worker" "$T/d.out"'

# a tier change in a retry: continue --worker TIER (what the chain's escalation uses)
drun DELEGATE_BUDGET=balanced "$here/bin/delegate" run "$T/spec.md" --repo "$T/repo" --name sw1 --verify true; id=$(ls "$T/st" | head -1)
: > "$STUB_LOG"
"${DLE[@]}" DELEGATE_STATE="$T/st" "$here/bin/delegate" continue "$id" -m "try again" --worker sonnet > "$T/d.out" 2>&1; rc=$?
check "continue --worker sonnet on a local task: the next round is a Claude round" '[ $rc -eq 0 ] && grep -q "^claude" "$STUB_LOG" && grep -q "WORKER=sonnet" "$T/st/$id/meta.env"'
check "...with a fresh Claude session (an opencode session id means nothing to it)" '! grep -q -- "--resume" "$STUB_LOG" && grep -q "^SESSION=11111111" "$T/st/$id/meta.env"'
check "...and the fresh worker is given the specification, not only the feedback" 'grep -q "Write hello.txt" "$T/st/$id/rounds/2/prompt.md" && grep -q "try again" "$T/st/$id/rounds/2/prompt.md"'
: > "$STUB_LOG"
"${DLE[@]}" DELEGATE_STATE="$T/st" "$here/bin/delegate" continue "$id" -m "once more" --worker opus > "$T/d.out" 2>&1; rc=$?
check "sonnet -> opus keeps the session (a Claude session is model-agnostic)" '[ $rc -eq 0 ] && grep -q -- "--resume 11111111" "$STUB_LOG" && grep -q "claude-opus-stub" "$STUB_LOG" && grep -q "WORKER=opus" "$T/st/$id/meta.env"'
"${DLE[@]}" DELEGATE_STATE="$T/st" "$here/bin/delegate" continue "$id" -m "x" --worker local > "$T/d.out" 2>&1; rc=$?
check "back to the local worker from a Claude task works, with a fresh session and the spec again" '[ $rc -eq 0 ] && grep -q "WORKER=local" "$T/st/$id/meta.env" && grep -q OPENCODE "$STUB_LOG"'

# ------------------------------------------------------- 6. doctor and the report ------
"${DLE[@]}" DELEGATE_STATE="$T/st" DELEGATE_BUDGET=fast DELEGATE_CLAUDE_WEEKLY_USD=7 "$here/bin/delegate" doctor > "$T/doc.out" 2>&1
check "doctor prints the dial, the cap and the Claude worker's state" 'grep -qi "budget: *fast" "$T/doc.out" && grep -q "7" "$T/doc.out" && grep -qi "claude" "$T/doc.out"'
check "doctor prints the token's age and never the token" 'grep -qi "day" "$T/doc.out" && ! grep -q "FAKEFAKE" "$T/doc.out"'
rid=$(ls "$T/st" | head -1)
check "the report's first lines carry the worker and the dial" 'sed -n 1,6p "$T/st/$rid/rounds/1/report.md" | grep -q "dial: balanced"'

echo
[ "$fail" = 0 ] && echo "all passed" || { echo "FAILED"; exit 1; }
