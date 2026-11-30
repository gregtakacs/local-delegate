#!/bin/bash
# The one way a delegate worker starts Claude Code: fixed flags, the rules composed for it, the
# model from config. Runs inside the worker box (the image mounts/copies it to
# /opt/delegate/lib/) or, on the native runner, on the host. The token is NOT handled here: the
# entrypoint (or the native launcher) puts CLAUDE_CODE_OAUTH_TOKEN in the environment, and this
# script never reads, prints or passes it on a command line.
#
#   delegate-claude.sh [--resume SESSION_ID] [MESSAGE]
#
# The prompt arrives on stdin (the round's prompt.md); a nudge passes its message as MESSAGE.
# Environment: DELEGATE_CLAUDE_MODEL (required), DELEGATE_CLAUDE_RULES_SRC (default
# /opt/delegate/opencode: where rules/ and delegate-rules.md live).
set -euo pipefail

model=${DELEGATE_CLAUDE_MODEL:-}
[ -n "$model" ] || { echo "delegate: DELEGATE_CLAUDE_MODEL is not set: the model id of a Claude worker is config (DELEGATE_CLAUDE_SONNET / DELEGATE_CLAUDE_OPUS)" >&2; exit 1; }
src=${DELEGATE_CLAUDE_RULES_SRC:-/opt/delegate/opencode}

# Rules: the harness-neutral core FIRST, then the Claude Code adapter, then the delegate (headless)
# rules, which override parts of both. Composed on every start, so a change to the rules reaches
# an in-flight task on its next round and nothing the model wrote there survives. A missing core
# is fatal: without it the worker has no Definition-of-Done gate, no PID-kill rule, no test policy.
core=$src/rules/harness-core.md adapter=$src/rules/adapter-claude-code.md rules=$src/delegate-rules.md
for f in "$core" "$adapter" "$rules"; do
  [ -s "$f" ] || { echo "delegate: $f is missing or empty; refusing to start the worker without its rules" >&2; exit 1; }
done
dest=${HOME:?}/.config/delegate
mkdir -p "$dest"
cat "$core" "$adapter" "$rules" > "$dest/worker-rules.md"

args=(-p --output-format stream-json --verbose --model "$model"
      --dangerously-skip-permissions
      --append-system-prompt-file "$dest/worker-rules.md")
if [ "${1:-}" = --resume ]; then
  [ -n "${2:-}" ] || { echo "delegate: --resume needs a session id" >&2; exit 1; }
  args+=(--resume "$2"); shift 2
fi
exec claude "${args[@]}" "$@"
