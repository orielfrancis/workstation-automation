#!/bin/bash
# Tests for shared/scripts/pull-ai-config.sh (works with the macOS system bash 3.2).
#
# Each test makes a pretend GitHub (two bare repos) and a pretend ~/dev in a mktemp -d folder.
# Nothing outside that folder is read or changed. The temp folders stay (no rm, per AGENTS.md).
#
# Run: bash shared/tests/pull-ai-config.test.sh
# Prints PASS/FAIL per test; exits non-zero if any test failed.

set -u
HERE=$(cd "$(dirname "$0")" && pwd)
SCRIPT="${PA_SCRIPT:-$HERE/../scripts/pull-ai-config.sh}"
export GIT_CONFIG_GLOBAL=/dev/null GIT_CONFIG_NOSYSTEM=1
export GIT_AUTHOR_NAME=t GIT_AUTHOR_EMAIL=t@example.com GIT_COMMITTER_NAME=t GIT_COMMITTER_EMAIL=t@example.com
FAILED=0
T=""

setup() {
  T=$(mktemp -d); mkdir -p "$T/dev" "$T/other"
  printf '#!/bin/bash\necho "$1 - $2" >> "%s/notices"\n' "$T" > "$T/notify"; chmod +x "$T/notify"; : > "$T/notices"
  local r
  for r in ai-config stack-map; do
    git init -q --bare -b main "$T/$r.git"
    git clone -q "$T/$r.git" "$T/other/$r" 2>/dev/null
    git -C "$T/other/$r" switch -q -c main 2>/dev/null
    remote "$r" one
    git clone -q "$T/$r.git" "$T/dev/$r"
  done
}
remote() { echo "$2" >> "$T/other/$1/file"; git -C "$T/other/$1" add file; git -C "$T/other/$1" commit -q -m "$2"; git -C "$T/other/$1" push -q origin main; }
run() { PA_DEV="$T/dev" PA_LOG="$T/log" PA_NOTIFY="$T/notify" PA_OS="${OSNAME:-Linux}" PA_NOW="${NOW:-}" /bin/bash "$SCRIPT"; RC=$?; LAST=$(tail -n 1 "$T/log"); }
idle() { touch -t 202601010000 "$T/dev/$1/.git/HEAD" "$T/dev/$1/.git/index"; }
branch() { git -C "$T/dev/$1" branch --show-current; }
current() { [ "$(git -C "$T/dev/$1" rev-parse HEAD)" = "$(git -C "$T/$1.git" rev-parse main)" ]; }
# a branch in ~/dev/stack-map with one commit, pushed, and merged on "GitHub"
merged_branch() {
  local d="$T/dev/stack-map"
  git -C "$d" switch -q -c feat; echo x > "$d/new"; git -C "$d" add new; git -C "$d" commit -q -m feat; git -C "$d" push -q -u origin feat
  git -C "$T/other/stack-map" fetch -q; git -C "$T/other/stack-map" merge -q --no-ff -m merge origin/feat; git -C "$T/other/stack-map" push -q origin main
}
ok() { local n=$1; shift; if "$@"; then echo "PASS $n"; else echo "FAIL $n   (log: $LAST, rc $RC, $T)"; FAILED=1; fi; }
has() { case "$LAST" in *"$1"*) true ;; *) false ;; esac; }
notices() { [ "$(wc -l < "$T/notices" | tr -d ' ')" = "$1" ]; }

setup; run
ok "nothing new: OK, exit 0" eval '[ $RC = 0 ] && has " OK ai-config unchanged" && has "; stack-map unchanged"'
ok "one log line per run" eval '[ "$(wc -l < "$T/log" | tr -d " ")" = 1 ]'

setup; remote ai-config two; remote stack-map two; run
ok "both folders are updated" eval 'has "ai-config updated" && has "stack-map updated" && current ai-config && current stack-map'

setup; merged_branch; idle stack-map; run
ok "merged and idle branch: back to main and current" eval '[ "$(branch stack-map)" = main ] && current stack-map && has "left the merged branch feat"'
ok "the merged branch still exists" git -C "$T/dev/stack-map" show-ref -q --verify refs/heads/feat

setup; merged_branch; run
ok "merged branch, touched in the last hour: left alone" eval '[ "$(branch stack-map)" = feat ] && has " OK " && has "kept on branch feat"'

setup; merged_branch; echo edit > "$T/dev/stack-map/untracked"; idle stack-map; run
ok "merged branch with an uncommitted file: left alone" eval '[ "$(branch stack-map)" = feat ] && [ -f "$T/dev/stack-map/untracked" ]'

setup; git -C "$T/dev/stack-map" switch -q -c fresh; remote stack-map two; idle stack-map; run
ok "new branch, never pushed: left alone" eval '[ "$(branch stack-map)" = fresh ] && has "kept on branch fresh, 1 behind"'

setup; git -C "$T/dev/stack-map" switch -q -c fresh2 --track origin/main; remote stack-map two; idle stack-map; run
ok "new branch that tracks main: left alone" eval '[ "$(branch stack-map)" = fresh2 ]'

setup; d="$T/dev/stack-map"; git -C "$d" switch -q -c open; echo x > "$d/n"; git -C "$d" add n; git -C "$d" commit -q -m open; git -C "$d" push -q -u origin open; remote stack-map two; idle stack-map; run
ok "pushed branch with an open pull request: left alone, OK" eval '[ "$(branch stack-map)" = open ] && has " OK "'
NOW=$(( $(date +%s) + 8 * 86400 )); run
ok "the same branch 8 days later: WARN, exit 0" eval '[ $RC = 0 ] && has " WARN " && has "last commit 8 days ago" && [ "$(branch stack-map)" = open ]'
NOW=""

setup; mv "$T/stack-map.git" "$T/gone.git"; remote ai-config two; run
ok "stack-map unreachable: WARN, ai-config is still updated" eval 'has " WARN ai-config updated" && has "stack-map: git fetch:" && current ai-config && notices 0'
run; ok "second problem in a row: one notice" notices 1
run; ok "third problem in a row: no new notice" notices 1

setup; mv "$T/ai-config.git" "$T/gone.git"; remote stack-map two; run
ok "ai-config unreachable: FAIL, exit 1, stack-map is still updated" eval '[ $RC = 1 ] && has " FAIL ai-config: git fetch:" && current stack-map'

setup; echo mine >> "$T/dev/ai-config/file"; remote ai-config two; run
ok "a local edit in the way: FAIL, the edit is kept" eval 'has " FAIL " && grep -q mine "$T/dev/ai-config/file"'

setup; git -C "$T/dev/stack-map" commit -q --allow-empty -m local; run
ok "local commit on main: WARN, the commit is kept" eval 'has "not on GitHub" && [ "$(git -C "$T/dev/stack-map" log -1 --format=%s)" = local ]'

setup; mv "$T/dev/stack-map" "$T/elsewhere"; run
ok "no stack-map clone: OK, not mentioned" eval 'has " OK " && ! has "stack-map"'

setup; remote stack-map two; OSNAME=Darwin; run; OSNAME=""
ok "on the Mac: stack-map is not touched" eval '! has "stack-map" && ! current stack-map'

[ "$FAILED" = 0 ] && echo "All tests passed"
exit "$FAILED"
