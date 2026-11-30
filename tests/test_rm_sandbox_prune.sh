#!/bin/bash
# `delegate rm` under DELEGATE_UNTRUSTED_REPO=1 (a hub broker's sandbox) must not prune the
# repository's worktrees: the sandbox mounts the repository and <DELEGATE_WORKTREES>/<project>
# only, so every other worktree looks deleted to its git and a prune drops its registration
# (2026-11-29: one rm through a broker unregistered 51 of the owner's worktrees). The sandbox's
# git also never runs automatic gc or maintenance, whose worktree prune would do the same.
# cmd_rm is extracted from bin/delegate with sed and run against stubs (no docker, no sandbox):
# what it asks git to do is the assertion. Then a real repository shows why: a prune that cannot
# see a worktree drops it.
set -u
here=$(cd "$(dirname "$0")/.." && pwd)
T=$(mktemp -d); trap 'rm -rf "$T"' EXIT
fail=0; check(){ if eval "$2"; then echo "ok   $1"; else echo "FAIL $1"; fail=1; fi; }

fn=$(sed -n '/^cmd_rm() {/,/^}/p' "$here/bin/delegate")
check "cmd_rm is defined in bin/delegate" '[ -n "$fn" ]'

# one run of cmd_rm with every collaborator stubbed; $1 is 1 for an untrusted (sandboxed) repo
run_rm() {
  rm -f "$T/git.log"; mkdir -p "$T/task" "$T/wt"
  UNTRUSTED_TEST=$1 T=$T bash -c '
load_task() { TASK_DIR=$T/task; WORKTREE=$T/wt; BRANCH=delegate/x; HERE=0; }
untrusted() { [ "$UNTRUSTED_TEST" = 1 ]; }
untrusted_task_check() { :; }
hgit() { echo "$*" >> "$T/git.log"; }
note() { :; }; warn() { :; }; die() { echo "die: $*" >&2; exit 1; }
grant_unlock() { :; }; quarantine_if_flagged() { :; }
DELEGATE_RUNNER=native DELEGATE_PROGRESS=0
'"$fn"'
cmd_rm repo-x' 2>"$T/err"
}

run_rm 1; rc=$?
check "sandboxed rm exits 0" '[ $rc = 0 ]'
check "sandboxed rm removes its own worktree" 'grep -qx "worktree remove --force $T/wt" "$T/git.log"'
check "sandboxed rm never prunes" '! grep -q "worktree prune" "$T/git.log"'
check "sandboxed rm removes the task's state" '[ ! -e "$T/task" ]'

run_rm 0; rc=$?
check "host rm exits 0" '[ $rc = 0 ]'
check "host rm still prunes (it sees every worktree)" 'grep -qx "worktree prune" "$T/git.log"'

G=$(sed -n '/^G=(git/,/)$/p' "$here/lib/sandbox-git.sh")
for flag in gc.auto=0 maintenance.auto=false gc.worktreePruneExpire=never; do
  check "the sandbox git runs with -c $flag" 'grep -q -- "-c $flag" <<<"$G"'
done

# why: a worktree the pruning git cannot see is unregistered, its files left orphaned
git init -q "$T/repo" && git -C "$T/repo" -c user.name=t -c user.email=t@example.invalid \
  commit -q --allow-empty -m init
git -C "$T/repo" worktree add -q "$T/elsewhere" -b other
mv "$T/elsewhere" "$T/hidden"                       # what the sandbox's view amounts to
git -C "$T/repo" worktree prune
check "a prune that cannot see a worktree drops its registration" \
  '! git -C "$T/repo" worktree list | grep -q other'

exit $fail
