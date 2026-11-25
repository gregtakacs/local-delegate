#!/bin/bash
# WHO started a task or a chain. A fresh `delegate run` records the caller in its meta.env (flat
# CALLER_* keys), a fresh `delegate chain` run in its state file (a nested "caller" object): kind
# (claude-code / opencode / shell), the harness session, the Claude Remote Control session driving
# it, the caller's project name, its working directory, the instant. `delegate report`,
# `delegate chain PLAN --status` and the state JSON (`taskstate.py json`) show it; a resume never
# rewrites it, and a state from before the field still reads — as `unknown`. No docker, no model,
# no network: the capture is a function extracted from bin/delegate with sed (the way of
# tests/test_orchestrator.sh), the readers run on fabricated state (the way of tests/test_top.sh),
# the chain side on a fake delegate (the way of tests/test_chain.sh).
set -u
here=$(cd "$(dirname "$0")/.." && pwd)
T=$(mktemp -d); trap 'rm -rf "$T"' EXIT
export HOME=$T/home XDG_CACHE_HOME=$T/cache XDG_CONFIG_HOME=$T/xdg-config XDG_STATE_HOME=$T/xdg-state
export DELEGATE_STATE=$T/state DELEGATE_WORKTREES=$T/wtrees DELEGATE_CACHE=$T/cache/delegate
export DELEGATE_CONFIG=$T/config.env DELEGATE_LEDGER=$T/led/events.jsonl
export DELEGATE_PRUNE_DAYS=0 DELEGATE_PROGRESS=0
mkdir -p "$HOME" "$DELEGATE_STATE" "$DELEGATE_WORKTREES" "$T/led" "$XDG_CACHE_HOME/claude-agent-progress"
printf 'DELEGATE_RUNNER=native\n' > "$DELEGATE_CONFIG"          # what an installed config says
D() { "$here/bin/delegate" "$@"; }
ts() { python3 "$here/lib/taskstate.py" "$@"; }
lit() { grep -Fq -- "$1" "$here/bin/delegate"; }                # a literal line of bin/delegate
fail=0; check(){ if eval "$2"; then echo "ok   $1"; else echo "FAIL $1"; fail=1; fi; }

# ------------------------------------------------------- 1. the capture, in bash ---------
# Extracted, not run: `delegate run` checks its config and probes its endpoint long before it
# names a caller, and this suite has neither. cap.sh holds the helpers; caprun.sh cds first, so
# the directory the record names is the one the case asks for.
shp=$(sed -n '/^caller_shape() {/,/^}/p'   "$here/bin/delegate")
fns=$(sed -n '/^caller_capture() {/,/^}/p' "$here/bin/delegate")
emi=$(sed -n '/^caller_emit() {/,/^}/p'    "$here/bin/delegate")
brf=$(sed -n '/^caller_brief() {/,/^}/p'   "$here/bin/delegate")
check "caller_shape, caller_capture, caller_emit and caller_brief are defined in bin/delegate" \
  '[ -n "$shp" ] && [ -n "$fns" ] && [ -n "$emi" ] && [ -n "$brf" ]'
{ echo "$shp"; echo; echo "$fns"; echo; echo "$emi"; } > "$T/cap.sh"
cat > "$T/caprun.sh" <<'R'
set -euo pipefail
cd "$CAP_CWD"
. "$CAP_LIB"
caller_capture
R
mkdir -p "$T/work" "$T/work/with space"
cap1() { # [VAR=value ...] -> the capture's KEY<TAB>VALUE lines, in a bare environment
  env -i PATH="$PATH" HOME="$T/home" CAP_LIB="$T/cap.sh" CAP_CWD="$T/work" "$@" bash "$T/caprun.sh"; }
cf() { local k=$1; shift; cap1 "$@" | sed -n "s/^${k}	//p"; }   # one field of one case
keys() { cap1 "$@" | cut -f1 | sort | paste -sd' ' -; }       # the fields one case recorded
CC="CLAUDECODE=1 CLAUDE_CODE_ENTRYPOINT=cli CLAUDE_CODE_SESSION_ID=1e061308-50b0-409a"

check "a plain shell: kind shell, its cwd, the instant — and nothing else" \
  '[ "$(cf CALLER_KIND)" = shell ] && [ "$(cf CALLER_CWD)" = "$T/work" ] && [ -n "$(cf CALLER_STARTED_AT)" ] && [ "$(keys)" = "CALLER_CWD CALLER_KIND CALLER_STARTED_AT" ]'
check "Claude Code: kind, entrypoint, session, project, cwd, instant" \
  '[ "$(cf CALLER_KIND $CC CODEHUB_PROJECT=demo)" = claude-code ] && [ "$(cf CALLER_ENTRYPOINT $CC)" = cli ] && [ "$(cf CALLER_SESSION $CC)" = 1e061308-50b0-409a ] && [ "$(cf CALLER_PROJECT $CC CODEHUB_PROJECT=demo)" = demo ] && [ "$(cf CALLER_CWD $CC)" = "$T/work" ]'
check "a vscode entrypoint records too" \
  '[ "$(cf CALLER_ENTRYPOINT CLAUDECODE=1 CLAUDE_CODE_ENTRYPOINT=claude-vscode CLAUDE_CODE_SESSION_ID=c1)" = claude-vscode ]'
check "the Remote Control session, when the caller has one" \
  '[ "$(cf CALLER_REMOTE_SESSION $CC CLAUDE_CODE_BRIDGE_SESSION_ID=br_5-2)" = br_5-2 ]'
check "OpenCode: kind opencode, its session, no entrypoint" \
  '[ "$(cf CALLER_KIND OPENCODE_SESSION_ID=ses_AbC123)" = opencode ] && [ "$(cf CALLER_SESSION OPENCODE_SESSION_ID=ses_AbC123)" = ses_AbC123 ] && [ -z "$(cf CALLER_ENTRYPOINT OPENCODE_SESSION_ID=ses_AbC123)" ]'
check "both harnesses speak: Claude Code, the inner one, wins" \
  '[ "$(cf CALLER_KIND $CC OPENCODE_SESSION_ID=ses_x)" = claude-code ] && [ "$(cf CALLER_SESSION $CC OPENCODE_SESSION_ID=ses_x)" = 1e061308-50b0-409a ]'
check "CLAUDECODE without a session id: the kind is known, the session is not" \
  '[ "$(cf CALLER_KIND CLAUDECODE=1)" = claude-code ] && [ -z "$(cf CALLER_SESSION CLAUDECODE=1)" ]'
check "a session id with no CLAUDECODE is not a Claude Code start: shell, no session" \
  '[ "$(cf CALLER_KIND CLAUDE_CODE_SESSION_ID=cc-1)" = shell ] && [ -z "$(cf CALLER_SESSION CLAUDE_CODE_SESSION_ID=cc-1)" ]'
check "CODEHUB_PROJECT is recorded whatever the kind (a shell caller has a project too)" \
  '[ "$(cf CALLER_PROJECT CODEHUB_PROJECT=my-proj)" = my-proj ]'
check "an empty variable records nothing" \
  '[ -z "$(cf CALLER_SESSION CLAUDECODE=1 CLAUDE_CODE_SESSION_ID=)" ] && [ -z "$(cf CALLER_ENTRYPOINT CLAUDECODE=1 CLAUDE_CODE_ENTRYPOINT=)" ] && [ -z "$(cf CALLER_PROJECT CODEHUB_PROJECT=)" ] && [ -z "$(cf CALLER_REMOTE_SESSION CLAUDECODE=1 CLAUDE_CODE_BRIDGE_SESSION_ID=)" ]'
check "started_at is an ISO-8601 instant" \
  'cap1 | sed -n "s/^CALLER_STARTED_AT	//p" | grep -qE "^[0-9]{4}-[0-9]{2}-[0-9]{2}T[0-9]{2}:[0-9]{2}:[0-9]{2}([+-][0-9]{2}:?[0-9]{2}|Z)$"'
check "a cwd with a space records intact" \
  '[ "$(env -i PATH="$PATH" HOME="$T/home" CAP_LIB="$T/cap.sh" "CAP_CWD=$T/work/with space" bash "$T/caprun.sh" | sed -n "s/^CALLER_CWD	//p")" = "$T/work/with space" ]'
check "a 128-character id is at the limit and records; 129 over it does not" \
  '[ "$(cf CALLER_SESSION CLAUDECODE=1 "CLAUDE_CODE_SESSION_ID=$(printf "x%.0s" $(seq 1 128))")" = "$(printf "x%.0s" $(seq 1 128))" ] && [ -z "$(cf CALLER_SESSION CLAUDECODE=1 "CLAUDE_CODE_SESSION_ID=$(printf "x%.0s" $(seq 1 129))")" ]'
check "the record is only ever the seven known fields, whatever the environment" \
  '[ "$(keys $CC CLAUDE_CODE_BRIDGE_SESSION_ID=br1 CODEHUB_PROJECT=p)" = "CALLER_CWD CALLER_ENTRYPOINT CALLER_KIND CALLER_PROJECT CALLER_REMOTE_SESSION CALLER_SESSION CALLER_STARTED_AT" ]'

# Hostile values: the field is dropped and the record goes on without it. Asserted per field (the
# value would otherwise sit exactly there), for each of the four variables the caller can name.
rej() { # CALLER_KEY ENV-PAIR -> 0 when the capture left that pair out, and still knew the kind
  local key=$1 pair=$2 out
  out=$(cap1 CLAUDECODE=1 CLAUDE_CODE_ENTRYPOINT=ok CLAUDE_CODE_SESSION_ID=ok \
             CLAUDE_CODE_BRIDGE_SESSION_ID=ok CODEHUB_PROJECT=ok "$pair" 2>/dev/null) || return 1
  printf '%s\n' "$out" | grep -q "^$key	" && return 1
  [ "$(printf '%s\n' "$out" | sed -n 's/^CALLER_KIND	//p')" = claude-code ]
}
for bad in 'a b' 'x;rm -rf /' '$(id)' 'a\b' 'tab	x' 'nl
x' 'trail
' '..' '.' '/etc/passwd' '../x' 'a/b' '.hidden' 'a"b' "a'b" '*' '$HOME' '`id`' 'CALLER_CWD=/'; do
  for pair in "CALLER_SESSION CLAUDE_CODE_SESSION_ID" "CALLER_ENTRYPOINT CLAUDE_CODE_ENTRYPOINT" \
              "CALLER_REMOTE_SESSION CLAUDE_CODE_BRIDGE_SESSION_ID" "CALLER_PROJECT CODEHUB_PROJECT"; do
    key=${pair%% *}; var=${pair#* }
    # a leading dash is not a plain NAME (an entrypoint, a project); an id's token shape allows one
    case $bad in (-*) case $var in (CLAUDE_CODE_SESSION_ID|CLAUDE_CODE_BRIDGE_SESSION_ID) continue ;; esac ;; esac
    label="$var=${bad:0:14}"; label=${label//$'\n'/\\n}; label=${label//$'\t'/\\t}
    [ "$key" = CALLER_SESSION ] && printf '%s\0' "$bad" >> "$T/badlist"
    if rej "$key" "$var=$bad"; then echo "ok   not recorded: $label"; else echo "FAIL not recorded: $label"; fail=1; fi
  done
done
for bad in '-lead' '-x' '---'; do                                  # NAMES only, as above
  for pair in "CALLER_ENTRYPOINT CLAUDE_CODE_ENTRYPOINT" "CALLER_PROJECT CODEHUB_PROJECT"; do
    key=${pair%% *}; var=${pair#* }
    if rej "$key" "$var=$bad"; then echo "ok   not recorded: $var=$bad"; else echo "FAIL not recorded: $var=$bad"; fail=1; fi
  done
done
check "a session id may begin with a dash: that is the token shape the record is specified by" \
  '[ "$(cf CALLER_SESSION CLAUDECODE=1 CLAUDE_CODE_SESSION_ID=-lead)" = -lead ]'

# Nothing else about the caller is ever read: a token, a socket, a base url, a config path, a
# launch hash — the record carries the fields above and nothing that smells like them.
sec() { local out; out=$(cap1 CLAUDECODE=1 CLAUDE_CODE_SESSION_ID=cc-9 CODEHUB_PROJECT=ok \
    OPENAI_API_KEY=sekrit-key ANTHROPIC_AUTH_TOKEN=sekrit-token OPENAI_BASE_URL=https://sekrit.example \
    CLAUDE_CODE_MSG_SOCKET=/tmp/sekrit.sock DELEGATE_CONFIG=/sekrit/config.env DELEGATE_STATE=/sekrit/state \
    DELEGATE_LAUNCH_SHA256=sekritlaunch XDG_CACHE_HOME=/sekrit/cache HOME=/sekrit/home) || return 1
  case $out in (*sekrit*) return 1 ;; esac
  [ "$(printf '%s\n' "$out" | cut -f1 | sort | paste -sd' ' -)" = "CALLER_CWD CALLER_KIND CALLER_PROJECT CALLER_SESSION CALLER_STARTED_AT" ] && [ -n "$out" ]; }
check "no other environment value is read: api keys, tokens, sockets, urls, delegate's own paths" sec
# The whole surface between the caller's environment and the record, as a set: six names.
printf '%s\n' '${CLAUDECODE' '${CLAUDE_CODE_BRIDGE_SESSION_ID' '${CLAUDE_CODE_ENTRYPOINT' \
        '${CLAUDE_CODE_SESSION_ID' '${CODEHUB_PROJECT' '${OPENCODE_SESSION_ID' | sort -u > "$T/allowed-env"
grep -oE '\$\{[A-Z_]+' <<<"$fns" | sort -u > "$T/read-env"
check "the capture reads exactly those six environment variables by name, and nothing else" \
  'cmp -s "$T/read-env" "$T/allowed-env"'

# ------------------------------------------- 2. the write, and the readers of the record --
# The write side is cmd_run's own loop, replayed on a fabricated task dir: a real `delegate run`
# needs a config, an endpoint and a runner, none of which this suite has or pretends to have.
check "cmd_run writes the caller with the same loop this test replays" \
  'lit "done < <(caller_capture)" && lit "\"\$ck\" \"\$cv\"" && lit "%s=%q\n"'
mline=$(grep -n 'done < <(caller_capture)' "$here/bin/delegate" | cut -d: -f1)
menv=$(grep -n '} > "\$TASK_DIR/meta.env"' "$here/bin/delegate" | cut -d: -f1)
check "…inside the one meta.env write block every other task field goes into" \
  '[ -n "$mline" ] && [ -n "$menv" ] && [ "$mline" -lt "$menv" ] && [ $((menv - mline)) -le 12 ]'
cat > "$T/mkmeta.sh" <<'M'
set -euo pipefail
. "$CAP_LIB"
cd "$CAP_CWD"                                     # the directory the record will name
d=$1; id=$2
mkdir -p "$d/rounds/1"
{ printf 'ID=%q\nSLUG=%q\nREPO=%q\nWORKTREE=%q\nBRANCH=%q\nHERE=0\nRAW=0\n' "$id" "$id" /tmp/repo "/tmp/wt/$id" "delegate/$id"
  while IFS=$'\t' read -r ck cv; do [ -n "$ck" ] && printf '%s=%q\n' "$ck" "$cv"; done < <(caller_capture)
} > "$d/meta.env"
printf '# delegate report — %s — round 1\n\nSTATUS (harness): **done**\n' "$id" > "$d/rounds/1/report.md"
M
cat > "$T/jcaller.py" <<'P'
import json, sys
c = json.load(sys.stdin).get("caller")
print("none" if not c else (c.get(sys.argv[1]) or "absent"))
P
mk() { # ID [VAR=value ...] -> a task whose meta.env carries the caller of this environment
  local id=$1; shift
  env -i PATH="$PATH" HOME="$T/home" CAP_LIB="$T/cap.sh" CAP_CWD="$T/work" "$@" \
    bash "$T/mkmeta.sh" "$DELEGATE_STATE/$id" "$id"; }
j() { ts json "$1" | python3 "$T/jcaller.py" "$2"; }            # one caller field of one task

mk t-cc $CC CODEHUB_PROJECT=demo
mk t-oc OPENCODE_SESSION_ID=ses_AbC123
mk t-sh
mk t-sp $CC; sed -i "s|^CALLER_CWD=.*|CALLER_CWD=$T/work/with\\ space|" "$DELEGATE_STATE/t-sp/meta.env"
check "the record lands flat, under the seven CALLER_* keys, and carries nothing secret" \
  'grep -q "^CALLER_KIND=" "$DELEGATE_STATE/t-cc/meta.env" && grep -q "^CALLER_SESSION=" "$DELEGATE_STATE/t-cc/meta.env" && grep -q "^CALLER_STARTED_AT=" "$DELEGATE_STATE/t-cc/meta.env" && ! grep -qiE "api_key|token|socket" "$DELEGATE_STATE/t-cc/meta.env"'
check "the state JSON carries it as one object: kind, session, project, cwd intact" \
  '[ "$(j t-cc kind)" = claude-code ] && [ "$(j t-cc session)" = 1e061308-50b0-409a ] && [ "$(j t-cc project)" = demo ] && [ "$(j t-cc cwd)" = "$T/work" ] && [ "$(j t-cc started_at)" != absent ]'
check "an OpenCode task reads back as opencode, with no project and no entrypoint" \
  '[ "$(j t-oc kind)" = opencode ] && [ "$(j t-oc session)" = ses_AbC123 ] && [ "$(j t-oc project)" = absent ] && [ "$(j t-oc entrypoint)" = absent ]'
check "a shell task records kind, cwd and instant only" \
  '[ "$(j t-sh kind)" = shell ] && [ "$(j t-sh session)" = absent ] && [ "$(j t-sh cwd)" = "$T/work" ] && [ "$(j t-sh started_at)" != absent ]'
check "a cwd with a space survives the %q write and the JSON reader" \
  '[ "$(j t-sp cwd)" = "$T/work/with space" ]'
check "the record is one key of the state dict, added to the rest as it was" \
  'ts json t-cc | grep -q "\"id\": \"t-cc\"" && ts json t-cc | grep -q "\"worktree\": \"/tmp/wt/t-cc\"" && ts json t-cc | grep -q "\"branch\": \"delegate/t-cc\""'

# ------------------------------------- 3. old state, and state a reader cannot trust ------
old=$DELEGATE_STATE/t-old; mkdir -p "$old/rounds/1"
printf 'ID=%q\nSLUG=%q\nREPO=%q\nWORKTREE=/tmp/wt/t-old\nBRANCH=delegate/t-old\nHERE=0\nRAW=0\n' t-old > "$old/meta.env"
printf '# delegate report — t-old — round 1\n' > "$old/rounds/1/report.md"
check "a task from before the record still reads, and its caller is unknown" \
  '[ "$(j t-old kind)" = none ] && ts status t-old >/dev/null && D report t-old >"'$T/rep-old'" 2>&1 && grep -q "^caller: unknown$" "$T/rep-old"'
tamper() { # ID KEY VALUE [mk-env ...] -> a fabricated task's meta.env, one CALLER_* line hand-written
                  # (hand-written the way meta.env is written: %q-quoted, so a hostile value stays data)
  local id=$1 key=$2 val=$3 d=$DELEGATE_STATE/$1; shift 3
  mk "$id" ${1+"$@"}
  { grep -v "^$key=" "$d/meta.env"; printf '%s=%q\n' "$key" "$val"; } > "$d/m2" && mv "$d/m2" "$d/meta.env"; }
tamper t-bad-s CALLER_SESSION 'a b; rm -rf /' $CC CODEHUB_PROJECT=demo
check "a hostile CALLER_SESSION in the file is dropped on read, the rest of the record kept" \
  '[ "$(j t-bad-s session)" = absent ] && [ "$(j t-bad-s kind)" = claude-code ] && [ "$(j t-bad-s entrypoint)" = cli ] && [ "$(j t-bad-s project)" = demo ]'
tamper t-bad-p CALLER_PROJECT '../../etc/passwd' $CC CODEHUB_PROJECT=demo
check "a hostile CALLER_PROJECT in the file is dropped on read" \
  '[ "$(j t-bad-p project)" = absent ] && [ "$(j t-bad-p kind)" = claude-code ]'
tamper t-bad-k CALLER_KIND ';rm -rf /' $CC CODEHUB_PROJECT=demo
check "an unknown kind voids the whole record: a tampered file says nothing about the caller" \
  '[ "$(j t-bad-k kind)" = none ] && [ "$(j t-bad-k session)" = none ]'
# a shell task whose file carries a session anyway: the reader knows a shell has none
tamper t-forge CALLER_SESSION 'ses_forged'
check "a shell caller has no session, whatever its meta.env carries" \
  '[ "$(j t-forge kind)" = shell ] && [ "$(j t-forge session)" = absent ]'
grep -v '^CALLER_STARTED_AT=' "$DELEGATE_STATE/t-cc/meta.env" > "$DELEGATE_STATE/t-cc/m2" && mv "$DELEGATE_STATE/t-cc/m2" "$DELEGATE_STATE/t-cc/meta.env"
check "a record with one field missing reads as far as it goes (absent means unknown)" \
  '[ "$(j t-cc started_at)" = absent ] && [ "$(j t-cc session)" = 1e061308-50b0-409a ]'


# ------------------------------------- 4. the chain, end to end -------------------------
# The chain's own path: lib/chain.py records the caller in its state file when the run starts
# fresh, never when a resume picks a stalled chain back up, and --status prints it back. A fake
# delegate plays the worker, the way of tests/test_chain.sh.
export DELEGATE_CHAIN_BIN=$T/fake-delegate SCRIPT=$T/script
mkdir -p $SCRIPT
cat > $T/fake-delegate <<'F'
#!/bin/bash
# fake: `run SPEC --name N ...` writes one round report, its status the N-th line of
# $SCRIPT/<name>; `finish ID` writes the report a dead harness owes; the rest is noise.
cmd=$1; shift
if [ "$cmd" = run ]; then
  repo=""
  while [ $# -gt 0 ]; do case "$1" in --name) name=$2; shift 2;; --repo) repo=$2; shift 2;; *) shift;; esac; done
  id="$(basename "$repo")-$name"
elif [ "$cmd" = finish ]; then
  id=$1
  d=$DELEGATE_STATE/$id/rounds; n=$(ls $d 2>/dev/null | sort -n | tail -1); [ -n "$n" ] || exit 0
  st=$(sed -n "${n}p" "$SCRIPT/$name"); st=${st:-done}
  printf '{"status":"%s","verify_rc":0}\n' "$st" > $d/$n/report.json; exit 0
elif [ "$cmd" = _repo-git ]; then echo "1 file changed"; exit 0
else exit 0; fi
d=$DELEGATE_STATE/$id/rounds; mkdir -p "$d"; n=$(( $(ls $d | wc -l) + 1 )); mkdir -p "$d/$n"
st=$(sed -n "${n}p" "$SCRIPT/$name"); st=${st:-done}
printf '{"status":"%s","verify_rc":0}\n' "$st" > "$d/$n/report.json"
F
chmod +x $T/fake-delegate
mkdir -p $T/crepo/docs && git -C $T/crepo init -q -b main \
  && touch $T/crepo/docs/a.md $T/crepo/docs/b.md && git -C $T/crepo add -A \
  && git -C $T/crepo -c user.name=t -c user.email=t@t commit -qm i
cplan() { # NAME -> a two-step plan over the fake repo, at $T/cplan-NAME.json
  printf '{"name":"%s","repo":"%s","base":"main","retries":1,"escalate":false,"steps":[{"name":"a","spec":"docs/a.md","verify":"true"},{"name":"b","spec":"docs/b.md","verify":"true"}]}\n' \
    "$1" $T/crepo > "$T/cplan-$1.json"; }
# whatever harness this test itself happens to run under, the chain sees the environment a case asks for
scrub=(-u CLAUDECODE -u CLAUDE_CODE_ENTRYPOINT -u CLAUDE_CODE_SESSION_ID
       -u CLAUDE_CODE_BRIDGE_SESSION_ID -u OPENCODE_SESSION_ID -u CODEHUB_PROJECT)
chainrun() { # NAME [VAR=value ...] -> a fresh-or-resumed chain run from $T/work; exit code returned
  local name=$1; shift; local rc=0
  ( cd "$T/work" && env "${scrub[@]}" "$@" python3 "$here/lib/chain.py" "$T/cplan-$name.json" \
      >"$T/chain.out" 2>&1 ) || rc=$?
  return $rc; }
cstate() { python3 -c 'import json,sys
c = json.load(open(sys.argv[1])).get("caller")
print("\n".join(f"{k}={v}" for k, v in sorted((c or {}).items())))' "$DELEGATE_STATE/chains/$1.json"; }
cstatus() { ( cd "$T/work" && python3 "$here/lib/chain.py" "$T/cplan-$1.json" --status ) 2>&1; }

printf 'blocked\ndone\n' > $SCRIPT/a; printf 'done\n' > $SCRIPT/b
cplan tcaller
check "a chain whose first step is blocked stops, as it did before the caller existed" \
  'chainrun tcaller CLAUDECODE=1 CLAUDE_CODE_ENTRYPOINT=sdk-ts CLAUDE_CODE_SESSION_ID=cc-chain-1 \
     CLAUDE_CODE_BRIDGE_SESSION_ID=br_9 CODEHUB_PROJECT=demo; [ $? = 3 ]'
check "the fresh chain recorded who started it: kind, session, bridge, project, cwd" \
  '[ "$(cstate tcaller | sed -n "s/^kind=//p")" = claude-code ] \
     && [ "$(cstate tcaller | sed -n "s/^session=//p")" = cc-chain-1 ] \
     && [ "$(cstate tcaller | sed -n "s/^remote_session=//p")" = br_9 ] \
     && [ "$(cstate tcaller | sed -n "s/^project=//p")" = demo ] \
     && [ "$(cstate tcaller | sed -n "s/^entrypoint=//p")" = sdk-ts ] \
     && [ "$(cstate tcaller | sed -n "s/^cwd=//p")" = "$T/work" ] \
     && cstate tcaller | grep -q "^started_at=[0-9]\{4\}-"'
caller0=$(cstate tcaller)
check "delegate chain --status names the caller on a line of its own" \
  'cstatus tcaller | grep -q "^  caller: claude-code entrypoint=sdk-ts session=cc-chain-1 remote_session=br_9 project=demo cwd=$T/work started_at="'

# the orchestrator answers the blocked step outside the chain (`delegate continue`, round 2 done),
# and re-runs it with no harness in the environment at all
mkdir -p $DELEGATE_STATE/crepo-a/rounds/2
printf '{"status":"done","verify_rc":0}\n' > $DELEGATE_STATE/crepo-a/rounds/2/report.json
chainrun tcaller; rc=$?
check "the resumed chain finishes" '[ '$rc' = 0 ]'
check "a resume keeps the caller of the run that started it, not of this shell" \
  "[ \"\$(cstate tcaller)\" = \"\$caller0\" ]"
check "…and --status still says Claude Code, after a plain-shell resume" \
  'cstatus tcaller | grep -q "^  caller: claude-code entrypoint=sdk-ts session=cc-chain-1"'

# a chain state from before the field: reads as unknown, resumes as unknown, adopts nothing
cplan told; printf 'done\n' > $SCRIPT/b
mkdir -p $DELEGATE_STATE/crepo-a/rounds/1
printf '{"status":"done","verify_rc":0}\n' > $DELEGATE_STATE/crepo-a/rounds/1/report.json
python3 - "$DELEGATE_STATE/chains" <<'P'
import json, os, sys, time
os.makedirs(sys.argv[1], exist_ok=True)
json.dump({"name": "told", "started": time.time(), "plan": "gone",
           "steps": {"a": {"status": "done", "rounds": 1}}},
          open(os.path.join(sys.argv[1], "told.json"), "w"))
P
check "a chain state from before the record reads, and its caller is unknown" \
  'cstatus told | grep -q "^  caller: unknown$"'
chainrun told CLAUDECODE=1 CLAUDE_CODE_SESSION_ID=cc-later; rc=$?
check "a resumed chain from before the record does not adopt the resuming shell as its caller" \
  '[ '$rc' = 0 ] && cstatus told | grep -q "^  caller: unknown$"'

# a plain shell caller: kind, cwd and the instant; a project only when it names one
cplan tshell
chainrun tshell CODEHUB_PROJECT=cli-box; rc=$?
check "a plain shell chain run exits clean" '[ '$rc' = 0 ]'
check "a shell chain records kind shell, its project and cwd, and no session" \
  '[ "$(cstate tshell | sed -n "s/^kind=//p")" = shell ] \
     && [ "$(cstate tshell | sed -n "s/^project=//p")" = cli-box ] \
     && [ "$(cstate tshell | sed -n "s/^cwd=//p")" = "$T/work" ] \
     && ! cstate tshell | grep -q "^session=" \
     && ! cstate tshell | grep -q "^entrypoint="'

# --------------------------------- 5. the python mirror of the capture ------------------
# lib/taskstate.py's caller_record is what the chain and every reader use. It must read the same
# environment the bash capture reads and accept and reject the same shapes. PYCWD and PYSTART stand
# in for what the capture gets from pwd and `date -Is`, so a record can be pinned and compared.
pyrec() { # [VAR=value ...] -> the mirror's record as KEY=VALUE lines
  env -i PATH="$PATH" HOME="$T/home" REPO="$here" "$@" python3 -c '
import os, sys
sys.path.insert(0, os.environ["REPO"] + "/lib")
import taskstate
rec = taskstate.caller_record(os.environ, cwd=os.environ.get("PYCWD"),
                              started_at=os.environ.get("PYSTART") or None)
print("\n".join(f"{taskstate.CALLER_ENV[k]}={v}" for k, v in sorted(rec.items())))'; }
PYPIN=(PYCWD="$T/work" PYSTART=2026-01-01T00:00:00+00:00)   # the capture's own values, fixed
py() { local k=$1; shift; pyrec "${PYPIN[@]}" "$@" | sed -n "s/^${k}=//p"; }
pykeys() { pyrec "${PYPIN[@]}" "$@" | cut -d= -f1 | sort | paste -sd' ' -; }
check "the mirror records the same Claude Code caller as the capture" \
  '[ "$(py CALLER_KIND $CC CODEHUB_PROJECT=demo)" = claude-code ] \
     && [ "$(py CALLER_SESSION $CC)" = 1e061308-50b0-409a ] \
     && [ "$(py CALLER_ENTRYPOINT $CC)" = cli ] \
     && [ "$(py CALLER_PROJECT $CC CODEHUB_PROJECT=demo)" = demo ] \
     && [ "$(py CALLER_CWD $CC)" = "$T/work" ]'
check "…field for field: the mirror records exactly the keys the capture records" \
  '[ "$(pykeys $CC CODEHUB_PROJECT=demo)" = "$(keys $CC CODEHUB_PROJECT=demo)" ] \
     && [ "$(pykeys OPENCODE_SESSION_ID=ses_AbC123)" = "$(keys OPENCODE_SESSION_ID=ses_AbC123)" ] \
     && [ "$(pykeys)" = "$(keys)" ]'
check "the mirror gives Claude Code the same precedence" \
  '[ "$(py CALLER_KIND $CC OPENCODE_SESSION_ID=ses_x)" = claude-code ] \
     && [ "$(py CALLER_SESSION $CC OPENCODE_SESSION_ID=ses_x)" = 1e061308-50b0-409a ]'
check "the mirror strips a shell caller's session, whatever the environment claims" \
  '[ "$(py CALLER_KIND CLAUDE_CODE_SESSION_ID=cc-1)" = shell ] \
     && [ -z "$(py CALLER_SESSION CLAUDE_CODE_SESSION_ID=cc-1)" ]'
check "the mirror keeps a project whatever the kind" \
  '[ "$(py CALLER_PROJECT CODEHUB_PROJECT=my-proj)" = my-proj ]'
check "the mirror drops a relative cwd and keeps the rest of the record" \
  'pyrec PYCWD=rel/cwd "${PYPIN[@]:1}" | grep -q "^CALLER_KIND=shell$" \
     && ! pyrec PYCWD=rel/cwd "${PYPIN[@]:1}" | grep -q "^CALLER_CWD="'
check "the mirror drops a started_at that is not an instant" \
  '! pyrec PYCWD="$T/work" PYSTART=not-a-time | grep -q "^CALLER_STARTED_AT="'

# The same hostile values section 1 fed the capture (it logged them, NUL-separated, to
# $T/badlist), fed through the mirror: the same field, the same rejection, the same record without.
pyrej() { # CALLER_KEY ENV=VALUE -> 0 when the mirror left that pair out, and still knew the kind
  local key=$1 pair=$2 out
  out=$(pyrec PYCWD="$T/work" CLAUDECODE=1 CLAUDE_CODE_ENTRYPOINT=ok CLAUDE_CODE_SESSION_ID=ok \
             CLAUDE_CODE_BRIDGE_SESSION_ID=ok CODEHUB_PROJECT=ok "$pair" 2>/dev/null) || return 1
  printf '%s\n' "$out" | grep -q "^$key=" && return 1
  [ "$(printf '%s\n' "$out" | sed -n 's/^CALLER_KIND=//p')" = claude-code ]
}
check "the hostile values reach the mirror through a list the capture itself wrote" \
  '[ -s "$T/badlist" ]'
badn=0
while IFS= read -r -d '' bad; do
  for pair in "CALLER_SESSION CLAUDE_CODE_SESSION_ID" "CALLER_ENTRYPOINT CLAUDE_CODE_ENTRYPOINT" \
              "CALLER_REMOTE_SESSION CLAUDE_CODE_BRIDGE_SESSION_ID" "CALLER_PROJECT CODEHUB_PROJECT"; do
    key=${pair%% *}; var=${pair#* }
    case $bad in (-*) case $var in (CLAUDE_CODE_SESSION_ID|CLAUDE_CODE_BRIDGE_SESSION_ID) continue ;; esac ;; esac
    badn=$((badn + 1))
    label="$var=${bad:0:14}"; label=${label//$'\n'/\\n}; label=${label//$'\t'/\\t}
    if pyrej "$key" "$var=$bad"; then :; else echo "FAIL mirror rejects: $label"; fail=1; fi
  done
done < "$T/badlist"
echo "ok   the mirror rejected the same $badn hostile values, field by field"

# The one line every reader prints, from a record read back out of state.
lineof() { python3 -c "import json,sys
sys.path.insert(0, '$here/lib')
import taskstate
print(taskstate.caller_line(json.loads(sys.stdin.read()).get('caller')))"; }
check "a record read back renders whole: kind, its session, its cwd, its instant" \
  'ts json t-oc | lineof | grep -q "^opencode session=ses_AbC123 cwd=$T/work started_at="'
check "a caller the state does not know renders as unknown" \
  'ts json t-old | lineof | grep -qx "unknown"'
check "a hostile field read out of state never reaches the printed line" \
  'out=$(ts json t-bad-s | lineof) && case $out in (*"rm -rf"*) false ;; esac && [ "${out%% *}" = claude-code ]'
check "delegate report says who started the task, in the order the fields are stored" \
  'D report t-cc | grep -q "^caller: claude-code entrypoint=cli session=1e061308-50b0-409a project=demo cwd=$T/work"'
check "…and says unknown for a task from before the record" \
  'D report t-old | grep -qx "caller: unknown"'

if [ "$fail" = 0 ]; then echo "PASS: caller"; else echo "FAIL: caller"; exit 1; fi
