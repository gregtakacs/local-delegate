#!/bin/bash
# Seeds opencode's config into the (per-task, bind-mounted) HOME on every start, then execs
# the command. Seeding every time — not once — means a change to the rules or plugins in the
# image reaches an in-flight task on its next review round, and nothing the model wrote into
# ~/.config/opencode survives to influence the next round.
set -euo pipefail

opt=${DELEGATE_OPT_DIR:-/opt/delegate}      # the image's own; overridable only so tests can run this script
cfg="$HOME/.config/opencode"
# A task on a Claude worker (DELEGATE_NO_OPENCODE=1, set by the runner for every run of that task)
# has no model endpoint and never starts opencode: no config to render. Its rules are composed by
# lib/delegate-claude.sh at each round.
mkdir -p "$HOME/.local/share" "$HOME/.cache"
if [ "${DELEGATE_NO_OPENCODE:-0}" != 1 ]; then
  rm -rf "$cfg"
  mkdir -p "$cfg"
  cp -r "$opt/opencode/rules" "$opt/opencode/plugins" "$cfg/"
  # The worker loads ONE instructions file (the rendered config points at delegate-rules.md).
  # Compose it as the harness-neutral core FIRST, then the headless worker adapter that overrides
  # parts of it, so one instruction path yields one coherent ruleset (core, then the deltas). A
  # missing core is fatal, not silently tolerated: with only the deltas the worker would run with no
  # Definition-of-Done gate, no PID-kill rule and no test policy — the whole point of the split.
  core="$cfg/rules/harness-core.md"
  adapter="$opt/opencode/delegate-rules.md"
  if [ ! -s "$core" ]; then
    echo "delegate entrypoint: rules/harness-core.md is missing or empty — refusing to start the" \
         "worker on the headless deltas alone" >&2
    exit 1
  fi
  cat "$core" "$adapter" > "$cfg/delegate-rules.md"
  python3 "$opt/lib/render-opencode-config.py" "$cfg" > "$cfg/opencode.json"
fi

# Private GitHub access, only when the task was started with --github. The token is read
# from its file at use time by git's credential helper; it is never written anywhere.
rm -f "$HOME/.gitconfig"
if [ "${DELEGATE_GITHUB:-0}" = 1 ] && [ -r /run/secrets/github_token ]; then
  git config --global credential.https://github.com.helper \
    '!f() { test "$1" = get && echo username=x-access-token && echo "password=$(cat /run/secrets/github_token)"; }; f'
  git config --global url."https://github.com/".insteadOf "git@github.com:"
  git config --global --add url."https://github.com/".insteadOf "ssh://git@github.com/"
fi

# The Claude worker's token (docs/specs/claude-worker-design.md A.2). Only a round that IS the
# Claude worker (DELEGATE_WORKER=claude, set by the runner for that one run, never for a verify or
# exec) gets it: read from the read-only mount, checked, and exported into this process's
# environment for the command we exec. It is never put on a command line (so never in `ps`,
# /proc/*/cmdline or `docker inspect`) and never printed. Every other start drops any inherited
# value, so a verify run can never see a token.
unset CLAUDE_CODE_OAUTH_TOKEN
# The subscription token is the only credential a Claude worker may use: Claude Code prefers an API
# key or a custom endpoint when one is present, which would silently move the work onto API billing
# (owner, 2026-11-29: it runs on the plan). None of these is ever passed in; drop them anyway.
unset ANTHROPIC_API_KEY ANTHROPIC_AUTH_TOKEN ANTHROPIC_BASE_URL
if [ "${DELEGATE_WORKER:-}" = claude ]; then
  tokfile=${DELEGATE_CLAUDE_TOKEN_MOUNT:-/run/secrets/claude_token}
  if [ ! -r "$tokfile" ]; then
    echo "delegate entrypoint: the Claude token is not mounted at $tokfile (DELEGATE_CLAUDE_TOKEN_FILE on the host)" >&2
    exit 1
  fi
  tok=$(head -c 8192 "$tokfile")
  tok=${tok#"${tok%%[![:space:]]*}"}; tok=${tok%"${tok##*[![:space:]]}"}
  if [ -z "$tok" ]; then
    echo "delegate entrypoint: the Claude token file is empty" >&2
    exit 1
  fi
  if ! [[ $tok =~ ^[!-~]{8,4096}$ ]]; then
    echo "delegate entrypoint: the Claude token file does not hold one line of printable characters (contents not shown)" >&2
    exit 1
  fi
  # SUBPROCESS_ENV_SCRUB=0 (owner, 2026-11-29): Claude Code's own scrub needs bubblewrap, which
  # cannot create a user namespace inside this container under docker's default seccomp and the
  # host's AppArmor, and the CLI refuses to start with the scrub on and no bwrap. So the model's
  # shell commands can read the token, exactly as they can read the local worker's endpoint key
  # (/run/secrets/delegate_key): the container is the sandbox (filtered, logged egress; no host
  # access), the token is inference-only and revocable, and the harness keeps it out of every log,
  # report and ledger. The planned host-side proxy (design §A.2) removes the token from the box.
  export CLAUDE_CODE_OAUTH_TOKEN=$tok CLAUDE_CODE_SUBPROCESS_ENV_SCRUB=0
  unset tok
fi

if [ -n "${DELEGATE_EVIDENCE_DIR:-}" ]; then
  mkdir -p "$DELEGATE_EVIDENCE_DIR"
fi

# The PATH this container started with: the image's own, with the runner's guard shims first.
# A login shell (bash -lc: every verify and exec) resets PATH from /etc/profile;
# /etc/profile.d/zz-delegate-path.sh restores it from this.
export DELEGATE_PATH="$PATH"

exec "$@"
