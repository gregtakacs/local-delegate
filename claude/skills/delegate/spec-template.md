# <Short imperative title — becomes the task name>

## Goal

<Two or three sentences: what this step delivers and why, in terms of behaviour. Link it to
the larger plan: "Slice W2 of docs/design.md §12: ...".>

## Read first

- `docs/design.md` §<n> — <what to take from it>
- `<path/to/existing/file>` — <the pattern to imitate: structure, naming, error style>
- `<path/to/types-or-schema>` — <the types it must use, not redefine>

## Files owned

Every file this step creates or changes. A chain step's `"scope"` is checked against exactly
these lines, so a file listed here and missing there stops the chain before its first round
(`delegate chain PLAN.json --check` says so in a second). The paths come first, comma-separated
(a bare file name takes the directory of the path before it); everything after ` — `, after a `;`
or a full stop, and everything in parentheses, is prose and is never read as a path, so name files
the step must leave alone there or under "Out of scope".

- create: `<path>` — <what it is>
- modify: `<path>` — <what changes there>
- delete: `<path>`
- modify: `<dir>/**` — <every file under a directory>

## Contract

<Everything that must come out exactly as written. Be literal.>

- Files to create / modify: `<path>` — <purpose>
- Routes / functions / components: `<signature or METHOD /path>` → <inputs, outputs, status codes>
- Data: `<table.column>` types, constraints, indexes; migration name `<name>`
- Env vars: `<NAME>` — <meaning, default>
- Error shapes / copy text: <verbatim>

## Behaviour and edge cases

- <rule> — e.g. "a second handle change inside 14 days → 409 `{ error: "handle_cooldown" }`"
- <empty / invalid / unauthorized / duplicate cases and what each returns>

## Acceptance criteria

Each one is a command and its expected result; the worker must run all of them. Use the
project's sandbox gate if it has one (a gate that runs what the worker image can, and
names what it skips and why), never the full gate when parts of it cannot run in the
sandbox: a worker facing a gate it cannot pass in its environment patches the tests.

1. `<command>` → <expected>
2. `<command>` → <expected>

While you work, run only this step's own tests. Run the verify command once at the end of the
round, and again only after a fix: the round has a time limit, and the full gate can take most of
it.

## Out of scope

- <things a helpful worker might add but must not: other routes, styling, refactors of X>
- Do not modify: `<paths>`

## Notes

<Constraints, gotchas you already know, decisions already made and their reasons.>

Put this line in every spec's Notes verbatim: "If you need a tool or library the image lacks,
stop and ask under QUESTIONS; never vendor or download it at runtime as a workaround." Growing
the image is the plan's job (a step with `"image": true`), never a round's.
