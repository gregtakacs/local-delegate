# Claude workers and usage-steered routing (design, 2026-11-29)

Owner, 2026-11-29: "build the claude runner. I don't know how a claude main would delegate to it
based on what, or a claude lead agent would delegate to it, but I think that is kind of what I want
to solve. Trying to optimize the entire flow where I can steer based on my claude usage which way to
go on a particular slice, beyond the standard standing orders about security and graphics."

Two parts: **A**, a Claude Code worker inside delegate's existing sandbox, so a step can run on
Sonnet or Opus with the same worktree, harness rules, verify, rounds, `continue` and chains as the
local worker; **B**, one routing rule that picks the worker per step, which the owner steers with a
single dial instead of the orchestrator guessing.

## A. The Claude worker

### A.1 Shape

- A step's worker is one of four **tiers**: `local` (today's opencode on the normal model),
  `local-hard` (today's `--hard`), `sonnet`, `opus`. `delegate run --worker TIER` and the chain plan
  key `"worker"` name it; `auto` (the default) lets part B decide.
- `sonnet` and `opus` run **Claude Code headless** in place of `opencode run`, in the **same**
  runner (docker by default, the task worktree, read-only `.git`, filtered egress, grants, guard
  shims, the per-task HOME):

      claude -p --output-format stream-json --verbose --model <id>
             --dangerously-skip-permissions          # the container is the sandbox
             --append-system-prompt-file /opt/delegate/claude/worker-rules.md
             [--resume <session id>]                 # rounds after the first, and `continue`

  `worker-rules.md` is `opencode/rules/harness-core.md` + `adapter-claude-code.md` + the task's
  delegate rules, rendered at launch exactly as the opencode config is today.
- The prompt is the same `prompt.md` on stdin. The STATUS block, the harness verify, the scope
  gate, verify retries, nudges, flake handling, `report`, `diff`, `peek`, `continue`, `stop` and
  `chain` are unchanged: they read the round's output through one parser (A.3).
- The model ids live in config (`DELEGATE_CLAUDE_SONNET`, `DELEGATE_CLAUDE_OPUS`), never in code.

### A.2 Auth (security boundary: this step is `hard`, Claude-built, reviewed line by line)

- The worker never sees the owner's interactive login (`~/.claude/.credentials.json`). The owner
  makes a long-lived, inference-only token once with `claude setup-token` and stores it in a file he
  names (`DELEGATE_CLAUDE_TOKEN_FILE`, mode 600, outside every repo). It is mounted read-only at
  `/run/secrets/claude_token` and handed to the CLI as `CLAUDE_CODE_OAUTH_TOKEN` by the entrypoint,
  never on a command line, never in a log (the stderr redaction that covers the stackd key covers it).
- The worker image carries Claude Code at a pinned version (the image's existing pin discipline).
- Accepted risk, stated: a worker that holds a token and has internet egress could leak it. The token
  is inference-only and revocable (`claude setup-token` again; the old one is revoked on the account
  page), the egress filter logs every host, and `delegate doctor` prints the token's age.
- Usage counts against the owner's Claude plan like any of his sessions.

### A.3 Reading a Claude round

`lib/report.py` learns Claude Code's `stream-json` beside opencode's events: the final text (where
STATUS lives), failed tool calls, the session id (for `--resume`), and per-round usage (input, output
and cache tokens, and the cost figure the CLI reports). A malformed or truncated stream is a
`worker-error` round, exactly as a broken opencode stream is today.

### A.4 Ledger

Every round already lands in the ledger; it gains `worker` (the tier) and, for Claude rounds,
`tokens_in`, `tokens_out`, `tokens_cache`, `cost_usd`. `delegate usage [--week]` prints the Claude
workers' spend by day, task and slice, so the owner sees what the dial bought.

## B. Routing: who works on a step

### B.1 The standing orders (fixed; no dial moves them)

From the owner's rules and the delegate skill, unchanged:

- **Security boundaries** (auth, tokens, sandboxing, untrusted input, crypto, permissions, files other
  programs write): designed by a Claude lead; their steps are `"hard": true`; implemented by `opus`
  (or the lead itself), never `local`.
- **Visual and audio design** (looks, art, icons, layout, colour, type, motion, sound): designed and
  produced by Claude in the orchestrating session; the plumbing around it may go to any worker.
- **Money, firmware boundaries, release signing:** Opus designs; implementation follows the security
  rule where it guards a boundary.

A plan step bound by a standing order carries its tier explicitly and `"why": "<the order>"`;
`delegate chain --check` refuses `local` on a step whose `why` names a security order.

### B.2 The dial: `delegate budget frugal | balanced | fast`

One setting, in the user config, printed by `doctor`, at the top of every report and in every chain
summary. It decides only `auto` steps:

| Dial | An `auto` step starts on | When it fails or blocks |
|---|---|---|
| `frugal` | `local` | `local-hard` (today's escalation), then stop |
| `balanced` (default) | `local` | `local-hard`, then **one** `sonnet` round set before stopping |
| `fast` | `sonnet` | `opus` once, then stop |

The owner steers by saying it: "I'm at 60% with two days left" is `delegate budget frugal`; "I have
room, go fast this week" is `fast`. An explicit tier in a plan (standing order, or the orchestrator's
judgment written down with its reason) is never changed by the dial.

### B.3 The weekly cap (optional)

`DELEGATE_CLAUDE_WEEKLY_USD` (unset: no cap). When this week's Claude-worker spend from the ledger
reaches it, `auto` steps resolve to `local` whatever the dial, and an explicit `sonnet`/`opus` step
stops the chain (exit 3, status `budget`) with the spend and the cap in words, so the owner decides.
Claude Code's own plan percentage is not readable by a program; the cap is the ledger's figure, and
the dial is how the owner applies what he sees on his usage page.

### B.4 How an orchestrator uses it

- A Claude main session or a `delegate-lead` writes plans with `"worker": "auto"` on ordinary steps and
  an explicit tier only where a standing order or a stated judgment requires it (the reason in `why`).
- It never picks a tier from its own guess about the owner's budget: the dial is the owner's.
- The skill's Phase 2 review adds one line: "every step's worker is `auto` or has a `why`".
- The chain prints, per step, the tier it resolved to and why (standing order, dial, escalation).

## C. Steps

1. **claude-auth-and-launch** (`hard`, Claude-built): image pin, token file mount and entrypoint
   handling, the `claude -p` invocation and `--resume`, `worker-rules.md` rendering, stderr redaction;
   tests: token never on argv/env dumps/logs, missing or unreadable token fails in words, a round runs
   end to end against a stub `claude` that emits a recorded stream.
2. **stream-json reading** (`hard`: it parses another program's output): report.py parser for final
   text, tool failures, session id, usage; hostile cases (truncated stream, unknown event types, a
   STATUS line inside a tool result, huge lines, non-UTF-8).
3. **ledger and `delegate usage`**.
4. **tiers, the dial, escalation, the cap**: CLI `--worker`, plan `"worker"`/`"why"`, chain resolution
   and printing, `budget` subcommand, `chain --check` rule for security `why`s.
5. **skill and docs**: SKILL.md (Phase 2 line, B.4), reference.md, harnesses.md, config.example.env.

## Owner questions (picks marked)

1. Default dial: **balanced** (picked) or frugal.
2. Cap unit: **USD from the CLI's cost figure** (picked) or tokens.
3. The `fast` dial's first tier: **sonnet** (picked) or opus.
4. Token: **`claude setup-token` file** (picked) rather than mounting the interactive login.

## D. A hub that runs delegate for its projects (codehub's broker)

Owner, 2026-11-29: a Claude session inside a hub's project must be able to use delegate's Claude
workers without the token ever reaching the project. It already works that way for the local key:
the project's `delegate` is the hub's broker client; the broker runs the real `delegate` on the
host, as the owner, with a forced environment. So, written as a spec for the hub's broker, to be done after A and B land here:

1. **Token:** nothing to pass. `DELEGATE_CLAUDE_TOKEN_FILE` lives in the owner's host delegate config;
   the broker's delegate child reads it from there and delegate mounts it into the worker sandbox only.
   The broker must not forward any `CLAUDE_*` variable or token path from the container.
2. **Tier per request:** the broker's request grammar lets `--worker local|local-hard|sonnet|opus|auto`
   through on `run`/`continue`, and chain plans keep their `"worker"`/`"why"` keys. Standing orders and
   the weekly cap are enforced by delegate on the host, so the broker only passes the word.
3. **The dial is the owner's, host-only:** `DELEGATE_BUDGET` and `DELEGATE_CLAUDE_WEEKLY_USD` join the
   broker's forced environment (read from the host config, never from the request or the container),
   and `delegate budget` is not a verb the broker accepts from a project.
4. **Usage:** `delegate usage` through the broker answers for that project's tasks only.
5. Tests in the hub's hostile style: a request carrying a token path or `CLAUDE_CODE_OAUTH_TOKEN`, a
   request trying `budget fast`, an env injection of `DELEGATE_BUDGET`, a `--worker` word outside the
   five, all refused in words.
