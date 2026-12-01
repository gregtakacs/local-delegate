#!/usr/bin/env python3
"""Who works on a step: the worker tiers and the usage dial
(docs/specs/claude-worker-design.md, part B). Pure rules, no I/O; lib/chain.py
and bin/delegate both ask this module, so a step resolves the same way in a chain and under a
direct `delegate run`.

Tiers: `local` (opencode on the normal model), `local-hard` (the hard model), `sonnet`, `opus`
(Claude Code). A step's `worker` is a tier or `auto`; only `auto` is decided here, by the dial:

    dial       an auto step starts on   when it fails (after its retries), one rung at a time
    frugal     local                    local-hard, then stop
    balanced   local                    local-hard, then one sonnet round set, then stop
    fast       sonnet                   opus once, then stop

An explicit tier is never changed by the dial: an explicit `local` keeps today's one last round on
the hard model; an explicit `local-hard`, `sonnet` or `opus` has no rung above it. Nothing caps the
Claude workers' spend: they run on the owner's subscription, so the ledger measures it
(`delegate usage`) and the dial is the owner's one control (owner ruling, 2026-12-01).

  route.py start --worker W [--dial D] [--xhigh]   prints "TIER<TAB>REASON"; exit 2 = a bad value
                                                   or a tier this install cannot run (in words),
                                                   0 otherwise
"""
import os
import re
import sys

DIALS = ("frugal", "balanced", "fast")
TIERS = ("local", "local-hard", "sonnet", "opus")
CLAUDE_TIERS = ("sonnet", "opus")
WORKERS = ("auto",) + TIERS
DEFAULT_DIAL = "balanced"

# The ladders an `auto` step climbs, by dial. The hard (xhigh) level is no rung: measured
# (LLM-Stats 2026-11-effort-medium-vs-xhigh) it matched medium on quality and took 25-70% longer,
# and on gorb-os v1.9.16 a step that climbed to it spent a 68-minute round blocked before Sonnet
# finished it. A failing step spends its retries on the level it started on, then climbs. A step
# started on the hard level (`"xhigh": true`) sits on the `local` rung (owner, 2026-12-01).
LADDERS = {
    "frugal": ("local",),
    "balanced": ("local", "sonnet"),
    "fast": ("sonnet", "opus"),
}
# Words in a step's `why` that name one of the standing orders that keep a step off the local
# worker: security boundaries, money, firmware, release signing (B.1).
SECURITY_RE = re.compile(
    r"\b(security|secur\w*|auth|authn|authz|authenticat\w*|authoriz\w*|token|tokens|credential\w*|"
    r"secret\w*|sandbox\w*|untrusted|crypto\w*|encrypt\w*|permission\w*|signing|signature\w*|"
    r"firmware|money|payment\w*|billing|boundary|boundaries)\b", re.I)


class Bad(ValueError):
    """A value the owner can fix; the message says how."""


def parse_dial(value):
    v = (value or DEFAULT_DIAL).strip().lower()
    if v not in DIALS:
        raise Bad(f"the usage dial is frugal, balanced or fast, not '{value}' (delegate budget balanced)")
    return v


def check_worker(value):
    if value not in WORKERS:
        raise Bad(f"worker must be auto, local, local-hard, sonnet or opus, not {value!r}")
    return value


def is_security(why):
    return isinstance(why, str) and bool(SECURITY_RE.search(why))


def configured(env=None):
    """The Claude tiers this install can run: the token file named and the tier's model id set."""
    env = os.environ if env is None else env
    if not (env.get("DELEGATE_CLAUDE_TOKEN_FILE") or "").strip():
        return set()
    out = set()
    if (env.get("DELEGATE_CLAUDE_SONNET") or "").strip():
        out.add("sonnet")
    if (env.get("DELEGATE_CLAUDE_OPUS") or "").strip():
        out.add("opus")
    return out


class Budget:
    """The dial and the Claude tiers this install can run, read once: what every resolution below
    needs."""

    def __init__(self, env=None):
        env = os.environ if env is None else env
        self.dial = parse_dial(env.get("DELEGATE_BUDGET"))
        self.configured = configured(env)
        self.env = env


def resolve_start(worker, budget, xhigh=False):
    """(tier, reason) a step starts on, or (None, reason) when it cannot run (an explicit Claude tier
    this install cannot run)."""
    if worker != "auto":
        if worker in CLAUDE_TIERS and worker not in budget.configured:
            missing = [f"{v} is not set" for v in ("DELEGATE_CLAUDE_TOKEN_FILE", f"DELEGATE_CLAUDE_{worker.upper()}")
                       if not (budget.env.get(v) or "").strip()]
            return None, f"worker {worker} is not configured: " + "; ".join(missing)
        if worker == "local" and xhigh:
            return "local-hard", "explicit local, xhigh"
        return worker, "explicit in the plan"
    first = LADDERS[budget.dial][0]
    why = f"dial {budget.dial}"
    if first in CLAUDE_TIERS and first not in budget.configured:
        first, why = "local", f"dial {budget.dial}, but {first} is not configured"
    if first == "local" and xhigh:
        first, why = "local-hard", why + ", xhigh"
    return first, why


def next_rung(worker, budget, current, escalate=True):
    """(tier, reason) the step moves to after `current` failed its retries; (None, reason) is the
    stop. `escalate`: the plan allows it."""
    if not escalate:
        return None, "escalation is off in the plan"
    if worker == "auto":
        ladder = LADDERS[budget.dial]
    else:                       # an explicit tier never climbs: the dial's rungs are not its own
        ladder = ()
    at = "local" if current == "local-hard" else current   # the hard level is the local rung
    above = ladder[ladder.index(at) + 1:] if at in ladder else ()
    for tier in above:
        if tier in CLAUDE_TIERS and tier not in budget.configured:
            return None, f"{tier} is not configured"
        why = f"dial {budget.dial}"
        return tier, f"{why}, after {current} failed"
    return None, "no tier left"


def main(argv):
    if len(argv) < 2 or argv[1] != "start":
        sys.stderr.write(__doc__)
        return 2
    args = argv[2:]
    worker, xhigh = "auto", False
    i = 0
    env = dict(os.environ)
    while i < len(args):
        if args[i] == "--worker" and i + 1 < len(args):
            worker = args[i + 1]; i += 2
        elif args[i] == "--dial" and i + 1 < len(args):
            env["DELEGATE_BUDGET"] = args[i + 1]; i += 2
        elif args[i] == "--xhigh":
            xhigh = True; i += 1
        else:
            sys.stderr.write(__doc__)
            return 2
    try:
        check_worker(worker)
        budget = Budget(env)
    except Bad as e:
        sys.stderr.write(f"delegate: {e}\n")
        return 2
    tier, reason = resolve_start(worker, budget, xhigh)
    if tier is None:
        sys.stderr.write(f"delegate: --worker {worker}: {reason}\n")
        return 2
    print(f"{tier}\t{reason}")
    return 0


if __name__ == "__main__":
    sys.exit(main(sys.argv))
