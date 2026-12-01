#!/bin/bash
# clean-to-delete.sh (Mac Mini) - daily cleanup of ~/ai/_to_delete, with reminders first.
#
# Oriel's rule (2026-12-01): delete anything that has been in the folder for 7 days,
# with a review reminder on day 5 and day 6. (Bluefin keeps its own 14/21-day schedule.)
#
#   Day 5: notice "N item(s) will be deleted in 2 days" (once per item)
#   Day 6: notice "N item(s) will be deleted tomorrow" (once per item)
#   Day 7+: delete, but ONLY if a reminder went out at least about a day earlier, so nothing
#           is ever deleted without warning (e.g. if the Mac was off on days 5 and 6).
#
# An "item" is each top-level entry in the folder (a file or a whole folder).
# Age = ctime: on macOS a move (mv) sets it, so it is the time the item arrived here.
# Usage:   clean-to-delete.sh [--dry-run]     (--dry-run reports and changes nothing)
# Run by:  launchd com.oriel.clean-to-delete, daily 10:00 (a missed run happens on wake).
# Install: ~/ai/sysadmin/clean-to-delete/clean-to-delete.sh (deployed by auto-deploy).
# Log:     ~/ai/notes/health/clean-to-delete-<host>.log, one line per run; deletions are also
#          listed in ~/.local/state/clean-to-delete/deleted.log.
# This deletion is a designed exception to "never delete" (see the repo's AGENTS.md).
# macOS system bash 3.2: no mapfile, no associative arrays.

set -u
DIR="$HOME/ai/_to_delete"
STATE="$HOME/.local/state/clean-to-delete"
REMINDED="$STATE/reminded"      # lines: <day 5 or 6><TAB><epoch><TAB><item name>
DELETED_LOG="$STATE/deleted.log"
HOST=$(hostname -s)
LOG="$HOME/ai/notes/health/clean-to-delete-$HOST.log"
DAY=86400
DRY=0; [ "${1:-}" = "--dry-run" ] && DRY=1
mkdir -p "$STATE" "$(dirname "$LOG")"; touch "$REMINDED"
now=${CLEAN_TO_DELETE_NOW:-$(date +%s)}   # the override is for tests only

log() { if [ "$DRY" -eq 1 ]; then echo "LOG: $1"; else printf '%s %s\n' "$(date +%Y-%m-%dT%H:%M:%S%z)" "$1" >> "$LOG"; fi; }
notify() {
  if [ "$DRY" -eq 1 ]; then echo "NOTICE: $1 - $2"; return 0; fi
  osascript -e 'on run argv' -e 'display notification (item 2 of argv) with title (item 1 of argv)' \
    -e 'end run' "$1" "$2" >/dev/null 2>&1 || true
}
reminded_at() {  # reminded_at DAY NAME -> epoch of that reminder, or nothing
  awk -F'\t' -v d="$1" -v n="$2" '$1 == d && $3 == n {print $2; exit}' "$REMINDED"
}
remember() { [ "$DRY" -eq 1 ] || printf '%s\t%s\t%s\n' "$1" "$now" "$2" >> "$REMINDED"; }

# Safety: work only on the real folder in the home directory, never through a link.
if [ ! -d "$DIR" ] || [ -L "$DIR" ]; then log "OK nothing to do (no folder)"; exit 0; fi

deleted=""; n_del=0; day5=""; n5=0; day6=""; n6=0; held=0; total=0
for path in "$DIR"/* "$DIR"/.[!.]* "$DIR"/..?*; do
  [ -e "$path" ] || [ -L "$path" ] || continue
  name=${path##*/}
  total=$((total + 1))
  age=$(( (now - $(stat -f %c "$path")) / DAY ))
  if [ "$age" -ge 7 ]; then
    r5=$(reminded_at 5 "$name"); r6=$(reminded_at 6 "$name"); last=${r6:-$r5}
    if [ -n "$last" ] && [ $((now - last)) -ge $((DAY - 4 * 3600)) ]; then
      if [ "$DRY" -eq 1 ]; then echo "would delete: $name (${age} days)"; else
        printf '%s deleted %s (%s days)\n' "$(date +%Y-%m-%dT%H:%M:%S%z)" "$name" "$age" >> "$DELETED_LOG"
        rm -rf -- "${DIR:?}/$name"
      fi
      deleted="$deleted $name"; n_del=$((n_del + 1)); continue
    fi
    # Old enough but never reminded (e.g. the Mac was off): remind now, delete tomorrow.
    held=$((held + 1))
    if [ -z "$r6" ]; then remember 6 "$name"; day6="$day6
$name"; n6=$((n6 + 1)); fi
  elif [ "$age" -ge 6 ]; then
    if [ -z "$(reminded_at 6 "$name")" ]; then remember 6 "$name"; day6="$day6
$name"; n6=$((n6 + 1)); fi
  elif [ "$age" -ge 5 ]; then
    if [ -z "$(reminded_at 5 "$name")" ]; then remember 5 "$name"; day5="$day5
$name"; n5=$((n5 + 1)); fi
  fi
done

[ "$n5" -gt 0 ] && notify "_to_delete: review within 2 days" "$n5 item(s) will be deleted in 2 days:$(printf '%s' "$day5" | head -n 8)"
[ "$n6" -gt 0 ] && notify "_to_delete: deleted tomorrow" "$n6 item(s) will be deleted tomorrow:$(printf '%s' "$day6" | head -n 8)"
[ "$n_del" -gt 0 ] && notify "_to_delete cleanup" "Deleted $n_del item(s) that were in _to_delete for 7+ days."

# Forget reminders for items that are gone (deleted, or moved back out by you).
if [ "$DRY" -eq 0 ]; then
  : > "$REMINDED.new"
  while IFS="$(printf '\t')" read -r d t n; do
    [ -e "$DIR/$n" ] || [ -L "$DIR/$n" ] && printf '%s\t%s\t%s\n' "$d" "$t" "$n" >> "$REMINDED.new"
  done < "$REMINDED"
  mv -f "$REMINDED.new" "$REMINDED"
fi

extra=""; [ "$held" -gt 0 ] && extra="; $held held until a reminder has gone out"
log "OK $total item(s) in _to_delete; deleted $n_del${deleted:+:$deleted}; day-5 reminders $n5, day-6 reminders $n6$extra"
exit 0
