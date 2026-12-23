#!/bin/bash
# Tests for shared/scripts/publish-notes.sh (works with the macOS system bash 3.2).
#
# Each test makes two pretend machines, "mac" and "xps", in a mktemp -d folder. Nothing syncs
# by itself: sync_pcloud and sync_thing copy the newer file over the older one when a test
# says so, the way pCloud (~/ai/notes) and Syncthing (the rest) do, each at its own speed.
#
# Run: bash shared/tests/publish-notes.test.sh
# Prints PASS/FAIL per test; exits non-zero if any test failed.

set -u
HERE=$(cd "$(dirname "$0")" && pwd)
SCRIPT="${PN_SCRIPT:-$HERE/../scripts/publish-notes.sh}"
FAILED=0
T=""
NOW=1000000
N=2026-12-18-note.md

setup() {
  T=$(mktemp -d)
  NOW=1000000
  mkdir -p "$T"/mac/notes "$T"/xps/notes "$T"/mac/sync/AI-Vault "$T"/xps/sync/AI-Vault "$T"/mac/dl "$T"/xps/dl
}
pub() {  # pub MACHINE ARGS...: run the script as that machine, one second later than the last step
  local m=$1; shift
  NOW=$((NOW + 1))
  OUT=$(PN_NOTES="$T/$m/notes" PN_SYNC="$T/$m/sync" PN_VAULT="$T/$m/sync/AI-Vault" PN_DOWNLOADS="$T/$m/dl" \
    PN_HOST="$m" PN_NOW="$NOW" /bin/bash "$SCRIPT" "$@" 2>&1)
  RC=$?
}
TICK=0
write() {  # write FILE TEXT...: one line per TEXT, one minute later than the last write.
  # The clock of the runs (NOW) follows the file time, as on a real machine.
  local f=$1; shift
  printf '%s\n' "$@" > "$f"
  TICK=$((TICK + 1))
  touch -t "20260101$(printf '%02d%02d' $((TICK / 60)) $((TICK % 60)))" "$f"
  NOW=$(stat -c %Y "$f" 2>/dev/null || stat -f %m "$f")
}
newer_wins() {  # the later file time wins; a ledger only grows, so there the longer one wins
  ( cd "$1" && find . -type f ) | while IFS= read -r f; do
    case "$f" in *.tsv)
      if [ ! -e "$2/$f" ] || [ "$(wc -c < "$1/$f")" -gt "$(wc -c < "$2/$f")" ]; then
        mkdir -p "$(dirname "$2/$f")"; cp -p "$1/$f" "$2/$f"
      fi
      continue ;;
    esac
    if [ ! -e "$2/$f" ] || { ! cmp -s "$1/$f" "$2/$f" && [ "$1/$f" -nt "$2/$f" ]; }; then
      mkdir -p "$(dirname "$2/$f")"; cp -p "$1/$f" "$2/$f"
    fi
  done
}
sync_pcloud() { newer_wins "$T/mac/notes" "$T/xps/notes"; newer_wins "$T/xps/notes" "$T/mac/notes"; }
sync_thing() { newer_wins "$T/mac/sync" "$T/xps/sync"; newer_wins "$T/xps/sync" "$T/mac/sync"; }
sync_all() { sync_pcloud; sync_thing; }

text() { tr '\n' '|' < "$1" 2>/dev/null; }
everywhere() {  # everywhere MACHINE TEXT: all three places have exactly this
  local d
  for d in notes "sync/ai-notes" "sync/AI-Vault/AI Sessions"; do
    [ "$(text "$T/$1/$d/$N")" = "$2" ] || { echo "    $1/$d has: $(text "$T/$1/$d/$N")" >&2; return 1; }
  done
}
check() { local what=$1; shift; "$@" && return 0; echo "    failed: $what (exit $RC)" >&2; printf '%s\n' "$OUT" | sed 's/^/    | /' >&2; return 1; }
has() { case "$OUT" in *"$1"*) return 0 ;; esac; return 1; }
rc() { [ "$RC" -eq "$1" ]; }
saved() { grep -rqxF "$2" "$T/$1/sync/.publish-history/versions/$N"; }

test_new_note_from_each_machine() {
  write "$T/mac/dl/$N" one; pub mac "$T/mac/dl/$N"
  check "mac" everywhere mac "one|" && check "ok" rc 0 || return 1
  N=other.md; write "$T/xps/dl/$N" two; pub xps "$T/xps/dl/$N"; sync_all
  check "xps" everywhere xps "two|" && check "reached mac" everywhere mac "two|"
}

test_incident_2026_12_18_stale_pcloud_copy() {
  write "$T/mac/notes/$N" base open; pub mac "$T/mac/notes/$N"; sync_all
  write "$T/mac/notes/$N" base closed; pub mac "$T/mac/notes/$N"
  sync_thing                       # Syncthing was fast, pCloud slow: xps/notes still has "open"
  pub xps "$T/xps/notes/$N"
  check "says it was older" has "NEWER version than the file you gave" &&
  check "xps is up to date" everywhere xps "base|closed|" && check "ok" rc 0 || return 1
  sync_all
  check "mac kept the edit" everywhere mac "base|closed|"
}

test_stale_copy_before_anything_arrived() {
  write "$T/mac/notes/$N" base open; pub mac "$T/mac/notes/$N"; sync_all
  write "$T/mac/notes/$N" base closed; pub mac "$T/mac/notes/$N"
  pub xps "$T/xps/notes/$N"        # nothing synced yet
  check "no change on xps" everywhere xps "base|open|" || return 1
  sync_all
  check "mac" everywhere mac "base|closed|" && check "xps" everywhere xps "base|closed|"
}

test_only_the_ledger_arrived() {
  write "$T/mac/notes/$N" v1; pub mac "$T/mac/notes/$N"; sync_all
  write "$T/mac/notes/$N" v2; pub mac "$T/mac/notes/$N"
  cp -p "$T/mac/sync/.publish-history/ledger/mac.tsv" "$T/xps/sync/.publish-history/ledger/"
  pub xps "$T/xps/notes/$N"
  check "waits" has "STILL ARRIVING" && check "exit 3" rc 3 && check "nothing changed" everywhere xps "v1|" || return 1
  sync_thing; pub xps "$T/xps/notes/$N"
  check "then works" everywhere xps "v2|" && check "ok" rc 0
}

test_only_the_notes_arrived_not_the_ledger() {
  write "$T/mac/notes/$N" v1; pub mac "$T/mac/notes/$N"; sync_all
  write "$T/mac/notes/$N" v2; pub mac "$T/mac/notes/$N"
  cp -p "$T/mac/sync/ai-notes/$N" "$T/xps/sync/ai-notes/$N"
  pub xps "$T/xps/notes/$N"
  check "new copy wins" everywhere xps "v2|" || return 1
  sync_all; write "$T/mac/notes/$N" v2 v3; pub mac "$T/mac/notes/$N"; sync_all; pub xps "$T/xps/notes/$N"
  check "later edits still work" everywhere xps "v2|v3|" && check "ok" rc 0
}

test_edits_take_turns_between_machines() {
  write "$T/mac/notes/$N" a; pub mac "$T/mac/notes/$N"; sync_all
  write "$T/xps/notes/$N" a b; pub xps "$T/xps/notes/$N"; check "1" rc 0 || return 1; sync_all
  write "$T/mac/notes/$N" a b c; pub mac "$T/mac/notes/$N"; check "2" rc 0 || return 1; sync_all
  write "$T/xps/notes/$N" a c d; pub xps "$T/xps/notes/$N"; check "3" rc 0 || return 1; sync_all
  check "mac" everywhere mac "a|c|d|" && check "xps" everywhere xps "a|c|d|" && check "old saved" saved mac b
}

test_edit_on_a_stale_copy_is_stopped() {
  write "$T/mac/notes/$N" base; pub mac "$T/mac/notes/$N"; sync_all
  write "$T/mac/notes/$N" base "from mac"; pub mac "$T/mac/notes/$N"; sync_thing
  write "$T/xps/notes/$N" base "from xps"; pub xps "$T/xps/notes/$N"
  check "stops" has "DECISION NEEDED" && check "exit 3" rc 3 &&
  check "mac's edit is safe" [ "$(text "$T/xps/sync/ai-notes/$N")" = "base|from mac|" ] &&
  check "xps's edit is safe" [ "$(text "$T/xps/notes/$N")" = "base|from xps|" ] || return 1
  write "$T/xps/dl/$N" base "from mac" "from xps"; pub xps --force "$T/xps/dl/$N"; sync_all
  check "combined, mac" everywhere mac "base|from mac|from xps|" && check "combined, xps" everywhere xps "base|from mac|from xps|"
}

test_both_machines_change_the_same_line_in_turn() {
  write "$T/mac/notes/$N" "Last updated: 1" text; pub mac "$T/mac/notes/$N"; sync_all
  write "$T/mac/notes/$N" "Last updated: 2" text; pub mac "$T/mac/notes/$N"; sync_all
  write "$T/xps/notes/$N" "Last updated: 3" text; pub xps "$T/xps/notes/$N"
  check "not stopped" rc 0 && check "published" everywhere xps "Last updated: 3|text|"
}

test_two_machines_publish_at_the_same_time() {
  write "$T/mac/notes/$N" base; pub mac "$T/mac/notes/$N"; sync_all
  write "$T/mac/notes/$N" base M; pub mac "$T/mac/notes/$N"
  write "$T/xps/notes/$N" base X; pub xps "$T/xps/notes/$N"
  check "xps could not know yet" rc 0 || return 1
  sync_all; pub mac "$T/mac/notes/$N"
  check "found afterwards" has "apart from each other" && check "exit 3" rc 3 &&
  check "M is saved" saved mac M && check "X is saved" saved mac X || return 1
  write "$T/mac/dl/$N" base M X; pub mac --force "$T/mac/dl/$N"; sync_all; pub xps "$T/xps/notes/$N"
  check "settled" everywhere xps "base|M|X|" && check "ok" rc 0
}

test_old_download_does_not_replace() {
  write "$T/mac/dl/$N" v1; cp -p "$T/mac/dl/$N" "$T/mac/dl/keep"; pub mac --downloads
  check "archived" [ -f "$T/mac/dl/published/$N" ] || return 1
  write "$T/mac/notes/$N" v2; pub mac "$T/mac/notes/$N"
  write "$T/mac/dl/$N" v1; pub mac --downloads     # downloaded again today: new file time, old text
  check "v2 stays" everywhere mac "v2|"
}

test_edit_found_in_the_vault() {
  write "$T/mac/notes/$N" v1; pub mac "$T/mac/notes/$N"
  write "$T/mac/sync/AI-Vault/AI Sessions/$N" v1 "vault edit"; pub mac "$T/mac/notes/$N"
  check "vault edit goes everywhere" everywhere mac "v1|vault edit|" && check "ok" rc 0
}

test_notes_from_before_the_ledger() {
  local d
  for d in notes sync/ai-notes "sync/AI-Vault/AI Sessions"; do
    mkdir -p "$T/mac/$d"; write "$T/mac/$d/same.md" s; write "$T/mac/$d/$N" old
  done
  write "$T/mac/notes/$N" newer; pub mac "$T/mac/notes/$N"
  check "seeded" grep -q "same.md" "$T/mac/sync/.publish-history/ledger/mac.tsv" &&
  check "later file wins" everywhere mac "newer|" && check "old saved" saved mac old || return 1
  N=b.md; write "$T/mac/notes/$N" short; write "$T/mac/sync/ai-notes/$N" short "and longer"
  pub mac "$T/mac/notes/$N"
  check "older file never wins" [ "$(text "$T/mac/sync/ai-notes/$N")" = "short|and longer|" ]
}

test_undo_with_force_and_go_on() {
  write "$T/mac/notes/$N" v1; pub mac "$T/mac/notes/$N"
  write "$T/mac/notes/$N" v2; pub mac "$T/mac/notes/$N"
  write "$T/mac/notes/$N" v3; pub mac "$T/mac/notes/$N"; sync_all
  pub mac --force "$T"/mac/sync/.publish-history/versions/$N/*-"$(printf 'v1\n' | { sha256sum 2>/dev/null || shasum -a 256; } | cut -c1-12)"/$N
  check "v1 is back" everywhere mac "v1|" || return 1
  pub mac "$T/mac/notes/$N"; check "stays" everywhere mac "v1|" && check "ok" rc 0 || return 1
  sync_all; pub xps "$T/xps/notes/$N"; check "xps too" everywhere xps "v1|" || return 1
  write "$T/xps/notes/$N" v1 v4; pub xps "$T/xps/notes/$N"; check "and goes on" everywhere xps "v1|v4|"
}

test_edit_back_to_an_earlier_text_is_not_undone() {
  write "$T/mac/notes/$N" a; pub mac "$T/mac/notes/$N"
  write "$T/mac/notes/$N" a "done soon"; pub mac "$T/mac/notes/$N"
  write "$T/mac/notes/$N" a; pub mac "$T/mac/notes/$N"      # the line is removed: the text of the first version
  check "stops" has "DECISION NEEDED" && check "says why" has "earlier version" && check "exit 3" rc 3 &&
  check "the edit is still there" [ "$(text "$T/mac/notes/$N")" = "a|" ] &&
  check "the others did not change" [ "$(text "$T/mac/sync/ai-notes/$N")" = "a|done soon|" ] || return 1
  pub mac --force "$T/mac/notes/$N"
  check "--force settles it" everywhere mac "a|" && check "ok" rc 0 || return 1
  sync_all; pub xps "$T/xps/notes/$N"; check "xps too" everywhere xps "a|"
}

test_the_sync_job_repairs_an_old_copy_by_itself() {
  write "$T/mac/notes/$N" a; pub mac "$T/mac/notes/$N"
  write "$T/mac/notes/$N" a b; pub mac "$T/mac/notes/$N"
  write "$T/mac/notes/$N" a                                 # a sync tool brings it back with a new file time
  NOTES_SYNC_RUNNING=1 pub mac "$T/mac/notes/$N"
  check "newest version is back" everywhere mac "a|b|" && check "ok" rc 0
}

test_check_and_odd_names() {
  N="a b & 'c' (1).md"; write "$T/mac/dl/$N" x; pub mac "$T/mac/dl/$N"
  check "published" everywhere mac "x|" || return 1
  pub mac --check; check "clean" rc 0 || return 1
  write "$T/mac/notes/$N" y; write "$T/mac/notes/z.sync-conflict-20260101-000000-ABC.md" q; pub mac --check
  check "reports both" rc 3 && check "different" has "DIFFERENT" && check "second copy" has "SECOND COPY"
}

test_missing_vault_is_reported() {
  write "$T/mac/dl/$N" x
  OUT=$(HOME="$T/nohome" PN_NOTES="$T/mac/notes" PN_SYNC="$T/s2" PN_HOST=mac /bin/bash "$SCRIPT" "$T/mac/dl/$N" 2>&1); RC=$?
  check "warns" has "AI-Vault was not found" && check "exit 1" rc 1 && check "others done" [ -f "$T/s2/ai-notes/$N" ]
}

test_failed_copy_is_an_error() {
  [ "$(id -u)" -eq 0 ] && { echo "    (skipped as root)"; return 0; }
  write "$T/mac/dl/$N" x; mkdir -p "$T/mac/sync/ai-notes"; chmod 555 "$T/mac/sync/ai-notes"
  pub mac --archive "$T/mac/dl/$N"; chmod 755 "$T/mac/sync/ai-notes"
  check "exit 1" rc 1 && check "original kept" [ -f "$T/mac/dl/$N" ]
}

for t in $(declare -F | awk '{print $3}' | grep '^test_'); do
  if ( setup; "$t" ); then echo "PASS $t"; else echo "FAIL $t"; FAILED=$((FAILED + 1)); fi
done
[ "$FAILED" -eq 0 ] && echo "All tests passed." || echo "$FAILED test(s) failed."
exit "$FAILED"
