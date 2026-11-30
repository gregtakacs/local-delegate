#!/bin/bash
# The Claude worker's launch and its token (docs/specs/claude-worker-design.md A.1/A.2).
# A step may run on `sonnet` or `opus`: Claude Code headless, in the same runner, handed a
# long-lived inference token through ONE door. These tests are the hostile cases first:
#   - the token comes only from the file DELEGATE_CLAUDE_TOKEN_FILE, and a missing, unreadable,
#     empty, group/world-readable, multi-line or oddly shaped one fails the round in words
#     BEFORE a worktree, a container or the CLI exists;
#   - it reaches the CLI only as the CLAUDE_CODE_OAUTH_TOKEN environment variable, set by the
#     entrypoint inside the box (or the native launcher), never on any command line (the docker
#     argv, the CLI's argv, /proc/*/cmdline), never in the verify run's environment;
#   - a worker that echoes it anyway (stream, stderr, a tool result) never gets it into
#     events.jsonl, stderr.log, the report or the ledger: the harness scrubs it.
# The real `claude` never runs: a stub on PATH replays recorded stream-json fixtures
# (tests/fixtures/claude). No docker daemon, no network, no real account, no real home.
set -u
here=$(cd "$(dirname "$0")/.." && pwd)
T=$(mktemp -d)
cleanup() { chmod -R u+rwx "$T" 2>/dev/null; rm -rf "$T"; }
trap cleanup EXIT
umask 022
fail=0; check(){ if eval "$2"; then echo "ok   $1"; else echo "FAIL $1"; fail=1; fi; }
FX=$here/tests/fixtures/claude
mkdir -p "$T/home" "$T/bin" "$T/keys" "$T/state" "$T/wt" "$T/logs"

# The fake token: the shape of a real one, nothing real. Every leak check greps for TOKEN.
TOKEN='sk-ant-oat01-FAKEFAKEFAKE-test_token_0123456789abcdef'
printf '%s\n' "$TOKEN" > "$T/keys/claude"; chmod 600 "$T/keys/claude"
printf 'x-key\n' > "$T/keys/api"; chmod 600 "$T/keys/api"

# ------------------------------------------------------------------ the stubs ----------
# stub opencode: only here so need_config's PATH check passes; a claude task never runs it.
printf '#!/bin/sh\n[ "$1" = --version ] && echo 2.0.0-stub\necho OPENCODE-RAN >> "$STUB_LOG_DIR/opencode.ran"\nexit 0\n' > "$T/bin/opencode"
# stub claude: records its argv, whether the token was in its environment (never the token), its
# stdin, then replays a fixture and does the file work the fixture describes. STUB_LEAK=1 plays
# the hostile worker: it prints the token in its stream, its stderr and a tool result.
cat > "$T/bin/claude" <<'SH'
#!/bin/bash
[ "${1:-}" = --version ] && { echo "0.0.0-stub (Claude Code)"; exit 0; }
d=$STUB_LOG_DIR; n=$(( $(cat "$d/claude.n" 2>/dev/null || echo 0) + 1 )); echo "$n" > "$d/claude.n"
printf '%s\n' "$@" > "$d/claude.argv.$n"
{ tr '\0' ' ' < /proc/$$/cmdline; echo; tr '\0' ' ' < /proc/$PPID/cmdline; echo; } > "$d/claude.cmdline.$n"
if [ -n "${CLAUDE_CODE_OAUTH_TOKEN:-}" ]; then echo "token-in-env len=${#CLAUDE_CODE_OAUTH_TOKEN}" > "$d/claude.env.$n"
else echo "no-token-in-env" > "$d/claude.env.$n"; fi
echo "HOME=$HOME" >> "$d/claude.env.$n"
echo "PWD=$PWD" >> "$d/claude.env.$n"
cat > "$d/claude.stdin.$n"
echo hi > hello.txt
fx=${STUB_FIXTURE:-ok.jsonl}
if [ "${STUB_LEAK:-0}" = 1 ]; then
  tok=$CLAUDE_CODE_OAUTH_TOKEN
  python3 -I - "$STUB_FIXTURES/$fx" "$tok" <<'PY'
import json, sys
fx, tok = sys.argv[1:3]
for line in open(fx):
    e = json.loads(line)
    if e.get("type") == "user":
        e["message"]["content"][0]["content"] += " leaked:" + tok
    if e.get("type") == "assistant":
        for b in e["message"]["content"]:
            if b.get("type") == "text":
                b["text"] += "\nmy token is " + tok
    if e.get("type") == "result":
        e["result"] += " " + tok
    print(json.dumps(e))
PY
  echo "stderr says $tok" >&2
else
  cat "$STUB_FIXTURES/$fx"
fi
exit "${STUB_RC:-0}"
SH
chmod +x "$T/bin/opencode" "$T/bin/claude"
export STUB_LOG_DIR=$T/logs STUB_FIXTURES=$FX

base_env=(HOME="$T/home" PATH="$T/bin:/usr/local/bin:/usr/bin:/bin"
  XDG_CONFIG_HOME="$T/home/.config" XDG_STATE_HOME="$T/home/.local/state"
  XDG_CACHE_HOME="$T/home/.cache" XDG_DATA_HOME="$T/home/.local/share"
  DELEGATE_CONFIG="$T/config.env" DELEGATE_STATE="$T/state" DELEGATE_WORKTREES="$T/wt"
  DELEGATE_CACHE="$T/cache" DELEGATE_GRANTS_DIR="$T/grants" DELEGATE_LEDGER="$T/ledger.jsonl"
  DELEGATE_PROGRESS=0 DELEGATE_PRUNE_DAYS=0 DELEGATE_PROBE_TIMEOUT=2 DELEGATE_RUNNER=native
  GIT_AUTHOR_NAME=t GIT_AUTHOR_EMAIL=t@example.invalid GIT_COMMITTER_NAME=t GIT_COMMITTER_EMAIL=t@example.invalid
  DELEGATE_EGRESS=open STUB_LOG_DIR="$T/logs" STUB_FIXTURES="$FX"
  DELEGATE_BASE_URLS=http://127.0.0.1:9/v1 DELEGATE_API_KEY_FILE="$T/keys/api" DELEGATE_MODEL=m-local
  DELEGATE_CLAUDE_SONNET=claude-sonnet-stub DELEGATE_CLAUDE_OPUS=claude-opus-stub)
D() { env -i "${base_env[@]}" "$@"; }
dl() { D "$@" "$here/bin/delegate" "${DL_ARGS[@]}"; }
run() { # ENV... -- ARGS... : delegate with extra env, output to $T/out
  local envs=(); while [ "$1" != -- ]; do envs+=("$1"); shift; done; shift
  D "${envs[@]}" "$here/bin/delegate" "$@" > "$T/out" 2>&1; }

R=$T/src/app; mkdir -p "$R"
git -C "$R" init -q -b main
git -C "$R" -c user.name=t -c user.email=t@example.invalid commit -q --allow-empty -m init
printf '# Task\nWrite hello.txt.\n' > "$T/spec.md"
nowork() { [ ! -e "$T/logs/claude.n" ] && [ -z "$(ls -A "$T/wt" 2>/dev/null)" ] && [ -z "$(ls -A "$T/state" 2>/dev/null)" ]; }

# --------------------------------------- 1. the token file: every bad shape fails in words
# Each case: nothing ran (no stub claude call, no worktree, no task), the message names the
# variable and the problem, and never contains the file's contents.
bad_token() { # LABEL WANT-WORDS ENV... -- (the file is prepared by the caller)
  local label=$1 want=$2; shift 2
  rm -f "$T/logs/claude.n"; rm -rf "$T/wt" "$T/state"; mkdir -p "$T/wt" "$T/state"
  run "$@" -- run "$T/spec.md" --repo "$R" --name tok --worker sonnet; local rc=$?
  check "$label: the round is refused (exit nonzero)" '[ $rc -ne 0 ]'
  check "$label: it says so in words ($want)" 'grep -qi -- "$want" "$T/out"'
  check "$label: it names DELEGATE_CLAUDE_TOKEN_FILE" 'grep -q DELEGATE_CLAUDE_TOKEN_FILE "$T/out"'
  check "$label: nothing ran (no CLI call, no worktree, no task)" 'nowork'
  check "$label: the output never holds the file's contents" '! grep -qF -- "FAKEFAKE" "$T/out" && ! grep -qF -- "$TOKEN" "$T/out"'
}
bad_token "unset" "not set"
bad_token "missing file" "does not exist" DELEGATE_CLAUDE_TOKEN_FILE="$T/keys/nope"
: > "$T/keys/empty"; chmod 600 "$T/keys/empty"
bad_token "empty file" "empty" DELEGATE_CLAUDE_TOKEN_FILE="$T/keys/empty"
printf ' \n\t\n' > "$T/keys/blank"; chmod 600 "$T/keys/blank"
bad_token "whitespace-only file" "empty" DELEGATE_CLAUDE_TOKEN_FILE="$T/keys/blank"
cp "$T/keys/claude" "$T/keys/open"; chmod 644 "$T/keys/open"
bad_token "world-readable file" "mode" DELEGATE_CLAUDE_TOKEN_FILE="$T/keys/open"
cp "$T/keys/claude" "$T/keys/grp"; chmod 640 "$T/keys/grp"
bad_token "group-readable file" "mode" DELEGATE_CLAUDE_TOKEN_FILE="$T/keys/grp"
mkdir -p "$T/keys/adir"; chmod 700 "$T/keys/adir"
bad_token "a directory" "regular file" DELEGATE_CLAUDE_TOKEN_FILE="$T/keys/adir"
printf '%s\nsecond-line\n' "$TOKEN" > "$T/keys/two"; chmod 600 "$T/keys/two"
bad_token "two lines" "one line" DELEGATE_CLAUDE_TOKEN_FILE="$T/keys/two"
printf 'has a space\n' > "$T/keys/sp"; chmod 600 "$T/keys/sp"
bad_token "a value with spaces" "does not look like a token" DELEGATE_CLAUDE_TOKEN_FILE="$T/keys/sp"
printf 'tok\001en-with-control-bytes-12345\n' > "$T/keys/ctl"; chmod 600 "$T/keys/ctl"
bad_token "control characters" "does not look like a token" DELEGATE_CLAUDE_TOKEN_FILE="$T/keys/ctl"
head -c 9000 /dev/zero | tr '\0' 'a' > "$T/keys/huge"; chmod 600 "$T/keys/huge"
bad_token "a huge file" "too long" DELEGATE_CLAUDE_TOKEN_FILE="$T/keys/huge"
printf 'ab\n' > "$T/keys/short"; chmod 600 "$T/keys/short"
bad_token "a too-short value" "does not look like a token" DELEGATE_CLAUDE_TOKEN_FILE="$T/keys/short"
ln -s "$T/keys/claude" "$T/keys/link"
rm -f "$T/logs/claude.n"
if [ "$(id -u)" != 0 ]; then
  cp "$T/keys/claude" "$T/keys/noread"; chmod 000 "$T/keys/noread"
  bad_token "unreadable file" "not readable" DELEGATE_CLAUDE_TOKEN_FILE="$T/keys/noread"
fi
# the model id is config, never code: unset means a refusal in words, before anything runs
rm -f "$T/logs/claude.n"; rm -rf "$T/wt" "$T/state"; mkdir -p "$T/wt" "$T/state"
run DELEGATE_CLAUDE_TOKEN_FILE="$T/keys/claude" DELEGATE_CLAUDE_SONNET= -- run "$T/spec.md" --repo "$R" --name nomodel --worker sonnet; rc=$?
check "no sonnet model id: refused in words naming DELEGATE_CLAUDE_SONNET" '[ $rc -ne 0 ] && grep -q DELEGATE_CLAUDE_SONNET "$T/out" && nowork'
run DELEGATE_CLAUDE_TOKEN_FILE="$T/keys/claude" -- run "$T/spec.md" --repo "$R" --name nowk --worker gpt; rc=$?
check "an unknown tier is refused" '[ $rc -ne 0 ] && grep -qi "worker" "$T/out"'
# the local worker never needs the token: the opencode path is untouched
rm -f "$T/logs/claude.n" "$T/logs/opencode.ran"; rm -rf "$T/wt" "$T/state"; mkdir -p "$T/wt" "$T/state"

# ------------------------------------------ 2. a round end to end, native runner --------
rm -rf "$T/wt" "$T/state" "$T/logs/"claude.* ; mkdir -p "$T/wt" "$T/state"; : > "$T/ledger.jsonl"
run DELEGATE_CLAUDE_TOKEN_FILE="$T/keys/claude" -- run "$T/spec.md" --repo "$R" --name hello \
  --worker sonnet --verify 'test -z "${CLAUDE_CODE_OAUTH_TOKEN:-}" && test -s hello.txt'; rc=$?
check "a sonnet round runs (exit 0)" '[ $rc -eq 0 ] || { tail -8 "$T/out"; false; }'
check "the CLI ran exactly once (a finished round is not nudged)" '[ "$(cat "$T/logs/claude.n" 2>/dev/null)" = 1 ]'
check "opencode did not run" '[ ! -e "$T/logs/opencode.ran" ]'
A=$T/logs/claude.argv.1
check "argv: headless stream-json, verbose" 'grep -qx -- "-p" "$A" && grep -qx -- "--output-format" "$A" && grep -qx stream-json "$A" && grep -qx -- "--verbose" "$A"'
check "argv: the configured model id" 'grep -qx -- "--model" "$A" && grep -qx claude-sonnet-stub "$A"'
check "argv: permissions skipped (the box is the sandbox)" 'grep -qx -- "--dangerously-skip-permissions" "$A"'
check "argv: the rendered rules file is appended" 'grep -qx -- "--append-system-prompt-file" "$A" && grep -q "worker-rules.md$" "$A"'
check "argv: no --resume on the first round" '! grep -qx -- "--resume" "$A"'
check "the token was in the CLI's environment (and only the length is logged)" 'grep -q "^token-in-env len=${#TOKEN}$" "$T/logs/claude.env.1"'
check "the token is on no command line (the CLI's, its parent's)" '! grep -qF -- "FAKEFAKE" "$T/logs/claude.argv.1" "$T/logs/claude.cmdline.1"'
check "the prompt arrived on stdin" 'grep -q "delegated task" "$T/logs/claude.stdin.1"'
check "the CLI ran in the task worktree, with a per-task HOME" 'grep -q "^PWD=$T/wt/" "$T/logs/claude.env.1" && ! grep -q "^HOME=$T/home$" "$T/logs/claude.env.1"'
check "the verify run never saw the token" 'grep -q "Verify (harness).*exit 0" "$T/out"'
tdir=$(ls -d "$T/state/"*/ | head -1)
check "the session id was recorded for --resume" 'grep -q "SESSION=11111111-2222-4333-8444-555555555555" "$tdir/meta.env"'

check "the round's report says done, read from the stream, with the usage line" 'grep -q "worker said: done" "$T/out" && grep -q "usage: tokens in 215" "$T/out"'
check "the round committed the worker's file" 'git -C "$R" log --all --oneline | grep -q "round 1"'
# the next round resumes the same session
printf 'fix the thing\n' > "$T/fb.md"
D DELEGATE_CLAUDE_TOKEN_FILE="$T/keys/claude" "$here/bin/delegate" continue "$(basename "$tdir")" "$T/fb.md" > "$T/out" 2>&1; rc=$?
check "continue runs a second round" '[ $rc -eq 0 ] || { tail -5 "$T/out"; false; }'
check "continue resumes the recorded session" 'grep -qx -- "--resume" "$T/logs/claude.argv.2" && grep -qx 11111111-2222-4333-8444-555555555555 "$T/logs/claude.argv.2"'
check "continue passes the token the same way" 'grep -q "^token-in-env" "$T/logs/claude.env.2"'
check "continue: the model id is still the task's (sonnet)" 'grep -qx claude-sonnet-stub "$T/logs/claude.argv.2"'

# ---------------------------------------------- 3. a hostile worker echoes the token ----
rm -rf "$T/wt" "$T/state" "$T/logs/"claude.* ; mkdir -p "$T/wt" "$T/state"; : > "$T/ledger.jsonl"
run DELEGATE_CLAUDE_TOKEN_FILE="$T/keys/claude" STUB_LEAK=1 -- run "$T/spec.md" --repo "$R" --name leak --worker opus; rc=$?
check "the leaking round still completes" '[ $rc -eq 0 ] || { tail -5 "$T/out"; false; }'
check "opus resolves to the opus model id" 'grep -qx claude-opus-stub "$T/logs/claude.argv.1"'
leakdir=$(ls -d "$T/state/"*/ | head -1)
check "the token is not in events.jsonl" '! grep -rqF -- "FAKEFAKE" "$leakdir/rounds/1/events.jsonl"'
check "the token is not in stderr.log" '! grep -rqF -- "FAKEFAKE" "$leakdir/rounds/1/stderr.log"'
check "the scrub left a visible marker (the leak is noted, not silently hidden)" 'grep -q "redacted" "$leakdir/rounds/1/events.jsonl"'
check "the token is not in the report (md or json) or the stdout" '! grep -rqF -- "FAKEFAKE" "$leakdir/rounds/1/report.md" "$leakdir/rounds/1/report.json" "$T/out"'
check "the token is not anywhere in the task state, the worktrees or the ledger" '! grep -rqF -- "FAKEFAKE" "$T/state" "$T/wt" "$T/ledger.jsonl" 2>/dev/null'
check "the token is not in the worker's HOME" '! grep -rqF -- "FAKEFAKE" "$leakdir/home" 2>/dev/null'

# ---------------------------------------------- 4. the docker runner's command line -----
# A stub docker logs its argv; the real run_worker_docker builds it. The token file is mounted
# read-only at the documented path and named by an env flag; the token itself is on no line.
cat > "$T/bin/docker" <<'SH'
#!/bin/bash
{ printf docker; printf ' %q' "$@"; printf '\n'; } >> "$STUB_LOG_DIR/docker.argv"
exit 0
SH
chmod +x "$T/bin/docker"
rm -rf "$T/wt" "$T/state" "$T/logs/"claude.* "$T/logs/docker.argv"; mkdir -p "$T/wt" "$T/state"
run DELEGATE_RUNNER=docker DELEGATE_IMAGE=delegate-worker:test DELEGATE_IMAGE_ALLOW_STALE=1 \
  DELEGATE_CLAUDE_TOKEN_FILE="$T/keys/claude" -- run "$T/spec.md" --repo "$R" --name dock --worker sonnet --verify true
DA=$T/logs/docker.argv
check "docker: a run line was issued" 'grep -q "^docker run " "$DA"'
workerline=$(grep '^docker run ' "$DA" | grep -- 'delegate-claude' | head -1)
check "docker: the worker line mounts the token file read-only at /run/secrets/claude_token" 'printf "%s" "$workerline" | grep -qF -- "$T/keys/claude:/run/secrets/claude_token:ro"'
check "docker: the worker line says which worker it is (a flag, not the secret)" 'printf "%s" "$workerline" | grep -q "DELEGATE_WORKER=claude"'
check "docker: the model id is passed as config" 'printf "%s" "$workerline" | grep -q "DELEGATE_CLAUDE_MODEL=claude-sonnet-stub"'
check "docker: the token itself is on no docker line" '! grep -qF -- "FAKEFAKE" "$DA"'
check "docker: CLAUDE_CODE_OAUTH_TOKEN is never set with -e (the entrypoint sets it)" '! grep -q "CLAUDE_CODE_OAUTH_TOKEN" "$DA"'
verifyline=$(grep '^docker run ' "$DA" | grep -v -- 'delegate-claude' | grep -- 'bash' | head -1)
check "docker: the verify run mounts no token and names no claude worker" '[ -n "$verifyline" ] && ! printf "%s" "$verifyline" | grep -q "claude_token\|DELEGATE_WORKER=claude"'

# --------------------------------------------- 5. the entrypoint, run for real ----------
# The image's entrypoint with its two paths pointed at a scratch tree: the token is read from
# the mount, validated, exported to the child only; the child's argv holds nothing secret.
O=$T/opt; mkdir -p "$O/opencode" "$O/lib" "$T/mnt"
cp -r "$here/opencode/rules" "$here/opencode/plugins" "$here/opencode/delegate-rules.md" "$O/opencode/"
cp "$here/lib/render-opencode-config.py" "$O/lib/"
cp "$T/keys/claude" "$T/mnt/claude_token"
cat > "$T/child.sh" <<'SH'
#!/bin/bash
echo "argv=$*" > "$CHILD_OUT"
if [ -n "${CLAUDE_CODE_OAUTH_TOKEN:-}" ]; then echo "tok=${CLAUDE_CODE_OAUTH_TOKEN}" >> "$CHILD_OUT"; else echo "tok=none" >> "$CHILD_OUT"; fi
echo "scrub=${CLAUDE_CODE_SUBPROCESS_ENV_SCRUB:-unset}" >> "$CHILD_OUT"
echo "apikey=${ANTHROPIC_API_KEY:-none} authtok=${ANTHROPIC_AUTH_TOKEN:-none} base=${ANTHROPIC_BASE_URL:-none}" >> "$CHILD_OUT"
SH
chmod +x "$T/child.sh"
ent() { # ENV... -- : the entrypoint running child.sh
  local envs=(); while [ "$1" != -- ]; do envs+=("$1"); shift; done
  rm -rf "$T/eh"; mkdir -p "$T/eh"; rm -f "$T/child.out"
  env -i HOME="$T/eh" PATH=/usr/bin:/bin CHILD_OUT="$T/child.out" DELEGATE_OPT_DIR="$O" \
    DELEGATE_CLAUDE_TOKEN_MOUNT="$T/mnt/claude_token" DELEGATE_BASE_URL=http://x.invalid/v1 \
    DELEGATE_MODEL=m DELEGATE_API_KEY_FILE="$T/keys/api" "${envs[@]}" \
    bash "$here/worker/entrypoint.sh" "$T/child.sh" a1 b2 > "$T/ent.out" 2>&1; }
ent DELEGATE_WORKER=claude --; rc=$?
check "entrypoint (claude): starts the command" '[ $rc -eq 0 ] && [ -f "$T/child.out" ]'
check "entrypoint (claude): the child has the token in its environment" 'grep -qxF "tok=$TOKEN" "$T/child.out"'
check "entrypoint (claude): the CLI's own scrub is explicitly off (it needs bubblewrap, which cannot run in the box; owner 2026-11-29)" 'grep -qx "scrub=0" "$T/child.out"'
check "entrypoint (claude): the token is not in the command line or the entrypoint's output" 'grep -qx "argv=a1 b2" "$T/child.out" && ! grep -qF -- "FAKEFAKE" "$T/ent.out"'
ent DELEGATE_WORKER=claude CLAUDE_CODE_OAUTH_TOKEN=inherited-garbage-value --; rc=$?
check "entrypoint (claude): the file wins over an inherited value" 'grep -qxF "tok=$TOKEN" "$T/child.out"'
ent DELEGATE_WORKER=claude ANTHROPIC_API_KEY=sk-ant-api-planted ANTHROPIC_AUTH_TOKEN=planted ANTHROPIC_BASE_URL=http://elsewhere.invalid --; rc=$?
check "entrypoint (claude): an inherited API key, auth token or endpoint is dropped, so the work stays on the plan" 'grep -qx "apikey=none authtok=none base=none" "$T/child.out" && grep -qxF "tok=$TOKEN" "$T/child.out"'
ent CLAUDE_CODE_OAUTH_TOKEN=inherited-garbage-value --; rc=$?
check "entrypoint (not claude, e.g. verify): an inherited token is dropped" '[ $rc -eq 0 ] && grep -qx "tok=none" "$T/child.out"'
ent DELEGATE_WORKER=claude DELEGATE_CLAUDE_TOKEN_MOUNT="$T/mnt/absent" --; rc=$?
check "entrypoint: a missing mount fails in words before the command runs" '[ $rc -ne 0 ] && [ ! -f "$T/child.out" ] && grep -q "claude_token\|token" "$T/ent.out"'
: > "$T/mnt/claude_token"
ent DELEGATE_WORKER=claude --; rc=$?
check "entrypoint: an empty token fails in words" '[ $rc -ne 0 ] && [ ! -f "$T/child.out" ] && grep -qi "empty" "$T/ent.out"'
printf 'two\nlines-of-token-data\n' > "$T/mnt/claude_token"
ent DELEGATE_WORKER=claude --; rc=$?
check "entrypoint: a two-line token fails and the text is not echoed" '[ $rc -ne 0 ] && [ ! -f "$T/child.out" ] && ! grep -q "lines-of-token-data" "$T/ent.out"'
cp "$T/keys/claude" "$T/mnt/claude_token"
# the launcher: fixed flags, rules composed core-first, model from config, resume only when asked
L=$here/lib/delegate-claude.sh
lrun() { rm -rf "$T/lh"; mkdir -p "$T/lh"; rm -f "$T/logs/"claude.*
  ( cd "$T" && env -i HOME="$T/lh" PATH="$T/bin:/usr/bin:/bin" STUB_LOG_DIR="$T/logs" STUB_FIXTURES="$FX" \
    DELEGATE_CLAUDE_RULES_SRC="$here/opencode" "$@" > "$T/l.out" 2>&1 < /dev/null ); }
lrun DELEGATE_CLAUDE_MODEL=m-x bash "$L"; rc=$?
check "launcher: starts the CLI" '[ $rc -eq 0 ] && [ -f "$T/logs/claude.argv.1" ]'
rules=$T/lh/.config/delegate/worker-rules.md
check "launcher: the rules file is core, then the claude adapter, then the delegate rules" '[ -s "$rules" ] && c=$(grep -n "^# Harness rules" "$rules" | head -1 | cut -d: -f1) && a=$(grep -n "^# Claude Code adapter" "$rules" | head -1 | cut -d: -f1) && d=$(grep -n "^# Delegated-worker rules" "$rules" | head -1 | cut -d: -f1) && [ "$c" -lt "$a" ] && [ "$a" -lt "$d" ]'
check "launcher: no --resume without a session" '! grep -qx -- "--resume" "$T/logs/claude.argv.1"'
lrun DELEGATE_CLAUDE_MODEL=m-x bash "$L" --resume 11111111-2222-4333-8444-555555555555 "a nudge"; rc=$?
check "launcher: --resume and the message are passed through" 'grep -qx -- "--resume" "$T/logs/claude.argv.1" && grep -qx "a nudge" "$T/logs/claude.argv.1"'
lrun bash "$L"; rc=$?
check "launcher: no model id means a refusal in words, the CLI never runs" '[ $rc -ne 0 ] && [ ! -f "$T/logs/claude.argv.1" ] && grep -q DELEGATE_CLAUDE_MODEL "$T/l.out"'
lrun DELEGATE_CLAUDE_MODEL=m-x DELEGATE_CLAUDE_RULES_SRC="$T/nowhere" bash "$L"; rc=$?
check "launcher: missing core rules refuse to start (no Definition-of-Done gate otherwise)" '[ $rc -ne 0 ] && [ ! -f "$T/logs/claude.argv.1" ]'

# ------------------------------------------- 6. the scrubber on its own, hostile input ---
S=$here/lib/claude-token.py
printf 'line with %s inside\n{"t":"%s"}\nplain\n' "$TOKEN" "$TOKEN" > "$T/s1.txt"
printf 'bin \377\376 %s \200 end\n' "$TOKEN" > "$T/s2.bin"
printf 'other sk-ant-oat01-ANOTHERSECRETVALUE_0123456789abc here\n' > "$T/s3.txt"
python3 -I "$S" redact "$T/keys/claude" "$T/s1.txt" "$T/s2.bin" "$T/s3.txt" "$T/missing.txt" > "$T/s.out" 2>&1; rc=$?
check "scrub: exits 0 even with a missing file in the list" '[ $rc -eq 0 ]'
check "scrub: the token is gone from text, JSON and non-UTF-8 files" '! grep -qF -- "FAKEFAKE" "$T/s1.txt" "$T/s2.bin"'
check "scrub: a different token-shaped secret is gone too" '! grep -q "ANOTHERSECRET" "$T/s3.txt"'
check "scrub: the surrounding bytes survive" 'grep -q "^plain$" "$T/s1.txt" && grep -q "end$" "$T/s2.bin"'
check "scrub: its own output never shows the token" '! grep -qF -- "FAKEFAKE" "$T/s.out"'
python3 -I "$S" redact "$T/keys/nope" "$T/s1.txt" > "$T/s.out" 2>&1; rc=$?
check "scrub: an unreadable token file is an error, not a silent pass" '[ $rc -ne 0 ]'
python3 -I "$S" check "$T/keys/claude" > "$T/s.out" 2>&1; rc=$?
check "check: a good file passes and prints nothing secret" '[ $rc -eq 0 ] && ! grep -qF -- "FAKEFAKE" "$T/s.out"'
python3 -I "$S" age "$T/keys/claude" > "$T/s.out" 2>&1; rc=$?
check "age: prints an age in days for a good file, never the token" '[ $rc -eq 0 ] && grep -q "day" "$T/s.out" && ! grep -qF -- "FAKEFAKE" "$T/s.out"'

# ----------------------------------------------- 7. the worker image pins Claude Code ---
check "Dockerfile: Claude Code is pinned to an exact semver" 'grep -Eq "^ARG CLAUDE_CODE_VERSION=[0-9]+\.[0-9]+\.[0-9]+$" "$here/worker/Dockerfile"'
check "Dockerfile: installed at exactly that version, never a range or latest" 'grep -q "@anthropic-ai/claude-code@\${CLAUDE_CODE_VERSION}" "$here/worker/Dockerfile" && ! grep -q "claude-code@latest\|claude-code@\^\|claude-code@~" "$here/worker/Dockerfile"'
check "Dockerfile: the build asks the binary its version and fails on a mismatch" 'grep -q "claude --version" "$here/worker/Dockerfile" && grep -q "CLAUDE_CODE_VERSION" "$here/worker/Dockerfile"'
check "Dockerfile: never self-updates in the box" 'grep -q "DISABLE_AUTOUPDATER=1" "$here/worker/Dockerfile"'
check "Dockerfile: no token or credential is baked in" '! grep -qi "oauth_token\|sk-ant" "$here/worker/Dockerfile"'

echo
[ "$fail" = 0 ] && echo "all passed" || { echo "FAILED"; exit 1; }
