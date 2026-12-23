#!/usr/bin/env bash
# Daily cleanup of ~/ai/_to_delete.
#   Day 14: one-time desktop reminder per file.
#   Day 21: delete, but only if the reminder went out 7+ days earlier.
# Age = ctime (when the file arrived in the folder). mv and cp -p keep the
# old mtime, so mtime would make freshly moved files look old.
# Moving a folder does not change the ctime of the files in it. So a file is
# also never older than the entry of _to_delete that holds it (2026-12-23).
# A reminder counts only once it was actually shown. If no one is logged in
# to the desktop, notify-send fails: the file is not marked, the run logs a
# WARN, and tomorrow's run tries again (fixed 2026-12-05; before that, one
# failed pop-up stopped the script and the file still counted as reminded).
# Usage: clean-to-delete.sh [--dry-run]
# Log:   ~/ai/notes/health/clean-to-delete-<host>.log, one line per run
#        (the health report reads it); deletions also go to deleted.log.
set -euo pipefail
DIR="$HOME/ai/_to_delete"
STATE="$HOME/.local/state/clean-to-delete"
NOTIFIED="$STATE/notified"   # lines: <epoch-notified><TAB><path>
DELETED_LOG="$STATE/deleted.log"
RUN_LOG="$HOME/ai/notes/health/clean-to-delete-$(hostname -s).log"
DRY=0; [[ "${1:-}" == --dry-run ]] && DRY=1
mkdir -p "$STATE"; touch "$NOTIFIED"
now=$(date +%s)

log() {  # one line per run, same format as the Mac's clean-to-delete log
  if (( DRY )); then echo "LOG: $1"; return; fi
  mkdir -p "$(dirname "$RUN_LOG")"
  printf '%s %s\n' "$(date +%Y-%m-%dT%H:%M:%S%z)" "$1" >> "$RUN_LOG"
}
notify() {  # returns non-zero if the pop-up could not be shown
  notify-send "$@" 2>/dev/null
}
[[ -d "$DIR" ]] || { log "OK no _to_delete folder"; exit 0; }

notified_at() { awk -F'\t' -v p="$1" '$2 == p {print $1; exit}' "$NOTIFIED"; }

# Entries directly in _to_delete that arrived too recently for step 1 or step 2.
# Read once, before step 1: a deletion changes the ctime of the folder.
declare -A young21=() young14=()
while IFS= read -r -d '' e; do young21["${e##*/}"]=1; done \
  < <(find "$DIR" -mindepth 1 -maxdepth 1 ! -ctime +20 -print0)
while IFS= read -r -d '' e; do young14["${e##*/}"]=1; done \
  < <(find "$DIR" -mindepth 1 -maxdepth 1 ! -ctime +13 -print0)
entry_of() { entry=${1#"$DIR"/}; entry=${entry%%/*}; }

# 1. Delete files 21+ days in the folder whose reminder is 7+ days old
deleted=0
while IFS= read -r -d '' f; do
  entry_of "$f"; [[ -z "${young21[$entry]:-}" ]] || continue
  t=$(notified_at "$f")
  [[ -n "$t" ]] && (( now - t >= 7*86400 - 3600 )) || continue
  if (( DRY )); then echo "would delete: $f"; else
    printf '%s deleted %s\n' "$(date -Is)" "$f" >> "$DELETED_LOG"
    rm -f -- "$f"; fi
  deleted=$((deleted + 1))
done < <(find "$DIR" -mindepth 1 -type f -ctime +20 -print0)
(( DRY )) || find "$DIR" -mindepth 1 -type d -empty -delete
if (( deleted && ! DRY )); then
  # Not critical: deleted.log and the run log record the deletion anyway.
  notify -i user-trash-full "_to_delete cleanup" \
    "Deleted $deleted file(s) that were in _to_delete for 21+ days." || true
fi

# 2. One-time reminder for files 14+ days in the folder.
#    Mark them as reminded only after the pop-up was shown.
new=()
while IFS= read -r -d '' f; do
  entry_of "$f"; [[ -z "${young14[$entry]:-}" ]] || continue
  [[ -n "$(notified_at "$f")" ]] && continue
  new+=("$f")
done < <(find "$DIR" -mindepth 1 -type f -ctime +13 -print0)
reminded=0; unshown=0
if (( ${#new[@]} )); then
  # No "| head": with thousands of names it closes the pipe early, and pipefail stops the script.
  first=("${new[@]:0:10}")
  list=$(printf '%s\n' "${first[@]##*/}")
  if (( DRY )); then
    printf 'would remind:\n%s\n' "$list"; reminded=${#new[@]}
  elif notify -u critical -i user-trash "_to_delete: review within 7 days" \
      "${#new[@]} file(s) will be deleted in about 7 days:
$list"; then
    for f in "${new[@]}"; do printf '%s\t%s\n' "$now" "$f" >> "$NOTIFIED"; done
    reminded=${#new[@]}
  else
    unshown=${#new[@]}
  fi
fi

# 3. Forget reminders for files that no longer exist
if (( ! DRY )); then
  awk -F'\t' 'system("test -e \"" $2 "\"") == 0' "$NOTIFIED" > "$NOTIFIED.tmp"
  mv "$NOTIFIED.tmp" "$NOTIFIED"
fi

total=$(find "$DIR" -mindepth 1 -type f | wc -l)
msg="$total file(s) in _to_delete; deleted $deleted; reminders shown $reminded"
if (( unshown )); then
  why="(nobody logged in to the desktop?), will retry tomorrow"
  log "WARN $msg; reminder for $unshown file(s) could not be shown $why"
else
  log "OK $msg"
fi
exit 0
