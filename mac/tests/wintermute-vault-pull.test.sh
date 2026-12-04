#!/bin/bash
# Tests for mac/scripts/wintermute-vault-pull.sh (macOS system bash 3.2).
#
# Each test builds a throwaway "GitHub" (a bare repo), an upstream working copy that plays the
# agent, and the Mac clone, all under mktemp -d. The script runs against them through its WV_*
# overrides; notices go to a file instead of the macOS notification centre.
#
# Run: bash mac/tests/wintermute-vault-pull.test.sh
# Prints PASS/FAIL per test; exits non-zero if any test failed.

set -u
export GIT_AUTHOR_NAME=test GIT_AUTHOR_EMAIL=test@example.invalid
export GIT_COMMITTER_NAME=test GIT_COMMITTER_EMAIL=test@example.invalid
export GIT_CONFIG_GLOBAL=/dev/null GIT_CONFIG_NOSYSTEM=1

HERE=$(cd "$(dirname "$0")" && pwd)
SCRIPT="$HERE/../scripts/wintermute-vault-pull.sh"
FAILED=0
T=""

setup() {
  T=$(mktemp -d)
  git init -q --bare -b main "$T/origin.git"
  git init -q -b main "$T/up"
  git -C "$T/up" remote add origin "$T/origin.git"
  printf 'vault\n' > "$T/up/README.md"
  git -C "$T/up" add -A && git -C "$T/up" commit -q -m "docs: skeleton"
  git -C "$T/up" push -q -u origin main
  git clone -q "$T/origin.git" "$T/clone"
  printf '#!/bin/bash\nprintf "%%s|%%s\\n" "$1" "$2" >> "%s/notices"\n' "$T" > "$T/notify.sh"
  chmod +x "$T/notify.sh"
  export WV_DIR="$T/clone" WV_LOG="$T/pull.log" WV_NOTIFY="$T/notify.sh" WV_QUIET_DAYS=8
  unset WV_NOW
}

agent_commit() {  # agent_commit FILE LINE: the agent writes a line and pushes
  printf '%s\n' "$2" >> "$T/up/$1"
  git -C "$T/up" add -A && git -C "$T/up" commit -q -m "docs: $1"
  git -C "$T/up" push -q origin main
}

run() { /bin/bash "$SCRIPT" >/dev/null 2>&1; }
last_line() { tail -n 1 "$T/pull.log" 2>/dev/null; }
notices() { if [ -f "$T/notices" ]; then wc -l < "$T/notices" | tr -d ' '; else echo 0; fi; }
head_of() { git -C "$1" rev-parse HEAD 2>/dev/null; }
newest_ct() { git -C "$T/up" log -1 --format=%ct; }

check() {  # check DESCRIPTION CONDITION...: record a failed assertion
  local what=$1; shift
  if ! "$@"; then echo "    assertion failed: $what" >&2; return 1; fi
}
has() { case "$1" in *"$2"*) return 0 ;; esac; return 1; }
eq() { [ "$1" = "$2" ]; }

test_new_commit_pulls_ok() {
  agent_commit notes.md "first note"
  run
  check "OK line" has "$(last_line)" " OK " &&
  check "clone at origin" eq "$(head_of "$T/clone")" "$(head_of "$T/up")"
}

test_no_change_ok() {
  run
  check "OK line" has "$(last_line)" " OK " &&
  check "no notice" eq "$(notices)" 0
}

test_untracked_obsidian_state_does_not_block_pull() {
  mkdir -p "$T/clone/.obsidian" && printf '{}\n' > "$T/clone/.obsidian/workspace.json"
  agent_commit notes.md "another note"
  run
  check "OK line" has "$(last_line)" " OK " &&
  check "clone at origin" eq "$(head_of "$T/clone")" "$(head_of "$T/up")"
}

test_rewritten_history_fails_loudly() {
  agent_commit notes.md "will be rewritten"
  run
  local before; before=$(head_of "$T/clone")
  git -C "$T/up" commit -q --amend -m "rewritten"
  git -C "$T/up" push -q -f origin main
  run
  check "FAIL line" has "$(last_line)" " FAIL " &&
  check "says history" has "$(last_line)" "history" &&
  check "one notice" eq "$(notices)" 1 &&
  check "clone unchanged" eq "$(head_of "$T/clone")" "$before"
}

test_single_failure_is_quiet_second_notifies() {
  git -C "$T/clone" remote set-url origin "$T/missing.git"
  run
  check "first FAIL" has "$(last_line)" " FAIL " &&
  check "no notice yet" eq "$(notices)" 0 || return 1
  run
  check "second FAIL" has "$(last_line)" " FAIL " &&
  check "one notice" eq "$(notices)" 1
}

test_quiet_after_8_days_warns() {
  export WV_NOW=$(( $(newest_ct) + 8 * 86400 + 1 ))
  run
  check "WARN line" has "$(last_line)" " WARN " &&
  check "says gone quiet" has "$(last_line)" "gone quiet" &&
  check "one notice" eq "$(notices)" 1
}

test_quiet_notifies_once_not_hourly() {
  export WV_NOW=$(( $(newest_ct) + 9 * 86400 ))
  run; run; run
  check "still WARN" has "$(last_line)" "gone quiet" &&
  check "only one notice for three runs" eq "$(notices)" 1
}

test_7_days_is_not_quiet() {
  export WV_NOW=$(( $(newest_ct) + 7 * 86400 ))
  run
  check "OK line" has "$(last_line)" " OK " &&
  check "no notice" eq "$(notices)" 0
}

test_secret_in_pulled_change_warns() {
  agent_commit leak.md "see https://mcp.craft.do/x/abc123"
  run
  check "WARN line" has "$(last_line)" " WARN " &&
  check "names the file" has "$(last_line)" "leak.md" &&
  check "one notice" eq "$(notices)" 1 || return 1
  agent_commit token.md "ghp_abcdefghijklmnopqrstuvwxyz0123456789"
  run
  check "WARN line (token)" has "$(last_line)" " WARN " &&
  check "names the file (token)" has "$(last_line)" "token.md" &&
  check "second notice" eq "$(notices)" 2
}

test_missing_clone_fails() {
  export WV_DIR="$T/nowhere"
  run
  check "FAIL line" has "$(last_line)" " FAIL " &&
  check "says not cloned" has "$(last_line)" "not cloned"
}

test_local_edit_blocks_and_fails_loudly() {
  agent_commit notes.md "agent version"
  run
  local before; before=$(head_of "$T/clone")
  printf 'edited on the Mac\n' >> "$T/clone/notes.md"
  agent_commit notes.md "agent changes it again"
  run
  check "FAIL line" has "$(last_line)" " FAIL " &&
  check "says local changes" has "$(last_line)" "local changes" &&
  check "one notice" eq "$(notices)" 1 &&
  check "clone unchanged" eq "$(head_of "$T/clone")" "$before"
}

test_one_log_line_per_run() {
  agent_commit notes.md "a"
  run; run
  check "two runs, two lines" eq "$(wc -l < "$T/pull.log" | tr -d ' ')" 2 &&
  check "line format" grep -qE '^[0-9]{4}-[0-9]{2}-[0-9]{2}T[0-9:]{8}[+-][0-9]{4} (OK|WARN|FAIL) ' "$T/pull.log"
}

for t in test_new_commit_pulls_ok test_no_change_ok test_untracked_obsidian_state_does_not_block_pull \
  test_rewritten_history_fails_loudly test_single_failure_is_quiet_second_notifies \
  test_quiet_after_8_days_warns test_quiet_notifies_once_not_hourly test_7_days_is_not_quiet test_secret_in_pulled_change_warns \
  test_missing_clone_fails test_local_edit_blocks_and_fails_loudly test_one_log_line_per_run; do
  setup
  if ( "$t" ); then echo "PASS $t"; else echo "FAIL $t"; FAILED=$((FAILED + 1)); fi
done
# The temp folders are left in $TMPDIR, which macOS empties by itself (no rm, per AGENTS.md).
[ "$FAILED" -eq 0 ] || { echo "$FAILED test(s) failed"; exit 1; }
echo "all tests passed"
