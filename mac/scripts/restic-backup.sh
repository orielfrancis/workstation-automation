#!/bin/bash
# restic-backup.sh - encrypted, versioned, off-site backup of the Mac Mini's AI work to pCloud.
#
# restic encrypts on the Mac before anything is uploaded; pCloud only ever sees encrypted
# chunks. rclone is restic's transport to pCloud. Copies kept: 7 daily, 5 weekly, 12 monthly.
#
# Usage:
#   restic-backup.sh run          daily (launchd com.oriel.restic-backup, 02:30):
#                                 backup; on Sundays also forget/prune + integrity check;
#                                 on the 1st of the month also a restore test
#   restic-backup.sh init         one-time: create the backup password in the keychain
#                                 (if missing) and the restic repository in pCloud
#   restic-backup.sh restore-test run the restore test now
#   restic-backup.sh snapshots    list the backups
#
# Install: ~/ai/sysadmin/backup/restic-backup.sh, with include.txt and exclude.txt beside it
#          (all deployed by auto-deploy from workstation-automation mac/).
# Needs:   brew install restic rclone; an rclone remote named "pcloud" (rclone config);
#          the backup password in the login keychain (service restic-mac-backup).
#          KEEP A COPY OF THAT PASSWORD IN 1PASSWORD: without it the backup cannot be restored.
# Log:     ~/ai/notes/health/restic-backup-<host>.log, one line per run (synced; the Bluefin
#          health report lists FAIL/WARN and a backup older than 26 hours under "Needs you").
# Alerts:  a notice on every FAIL or WARN.
# Why launchd: the keychain (passwords) is reachable only from the logged-in session.
# macOS system bash 3.2: no mapfile, no associative arrays.

set -u
export PATH="/opt/homebrew/bin:/usr/local/bin:/usr/bin:/bin"

HERE="$(cd "$(dirname "$0")" && pwd)"
HOST=$(hostname -s)
LOG="$HOME/ai/notes/health/restic-backup-$HOST.log"
STATE="$HOME/.local/state/restic-backup"       # local work files, overwritten each run
KEYCHAIN_SERVICE="restic-mac-backup"
# Tests may point at a local repository and pass RESTIC_PASSWORD directly (never in normal use).
export RESTIC_REPOSITORY="${RESTIC_BACKUP_REPO:-rclone:pcloud:Backups/restic-mac}"
if [ -z "${RESTIC_PASSWORD:-}" ]; then
  export RESTIC_PASSWORD_COMMAND="security find-generic-password -s $KEYCHAIN_SERVICE -a restic -w"
fi
export RESTIC_CACHE_DIR="$HOME/Library/Caches/restic"
mkdir -p "$(dirname "$LOG")" "$STATE"

log() { printf '%s %s\n' "$(date +%Y-%m-%dT%H:%M:%S%z)" "$1" >> "$LOG"; }
# Exactly ONE log line per run, labelled with the worst result of the run (OK < WARN < FAIL),
# so the health report, which reads the last line, never misses a warning.
LEVEL="OK"; PARTS=""
part() {  # part LEVEL TEXT
  [ -n "$PARTS" ] && PARTS="$PARTS; "
  PARTS="$PARTS$2"
  case "$1" in FAIL) LEVEL="FAIL" ;; WARN) [ "$LEVEL" = "OK" ] && LEVEL="WARN" ;; esac
  return 0
}
finish() {  # write the run's single line; notify on WARN or FAIL
  log "$LEVEL $PARTS"
  case "$LEVEL" in
    FAIL) notify "Mac backup failed" "$PARTS. See $LOG" ;;
    WARN) notify "Mac backup warning" "$PARTS. See $LOG" ;;
  esac
}
restic_error() {  # restic_error FILE: the first error message restic wrote (plain text)
  sed -n 's/.*"message":"\([^"]*\)".*/\1/p' "$1" | head -n 1 | sed 's/\\n/ /g' | cut -c1-160
}
notify() {
  osascript -e 'on run argv' -e 'display notification (item 2 of argv) with title (item 1 of argv)' \
    -e 'end run' "$1" "$2" >/dev/null 2>&1 || true
}
fail() { part FAIL "$1"; finish; exit 1; }

expand_list() {  # expand_list FILE: drop comments and blanks, turn a leading ~/ into $HOME/
  # shellcheck disable=SC2088  # a literal "~/" from the list file is meant here
  local tilde_slash='~/'
  while IFS= read -r line || [ -n "$line" ]; do
    case "$line" in ""|\#*) continue ;; esac
    if [ "${line:0:2}" = "$tilde_slash" ]; then printf '%s/%s\n' "$HOME" "${line:2}"; else printf '%s\n' "$line"; fi
  done < "$1"
}

preflight() {
  command -v restic >/dev/null || fail "restic is not installed (brew install restic)"
  command -v rclone >/dev/null || fail "rclone is not installed (brew install rclone)"
  case "$RESTIC_REPOSITORY" in
    rclone:pcloud:*) rclone listremotes 2>/dev/null | grep -qx 'pcloud:' \
                       || fail "rclone has no remote named pcloud (run: rclone config create pcloud pcloud)" ;;
  esac
  if [ -z "${RESTIC_PASSWORD:-}" ]; then
    security find-generic-password -s "$KEYCHAIN_SERVICE" -a restic >/dev/null 2>&1 \
      || fail "no backup password in the keychain (run: restic-backup.sh init)"
  fi
  [ -f "$HERE/include.txt" ] && [ -f "$HERE/exclude.txt" ] || fail "include.txt or exclude.txt missing beside the script"
}

summary_field() {  # summary_field NAME FILE: read a number from restic's JSON summary line
  grep '"message_type":"summary"' "$2" | tail -n 1 | sed -n "s/.*\"$1\":\([0-9.]*\).*/\1/p"
}

do_backup() {
  local rc=0 added files_new files_changed secs errors
  expand_list "$HERE/include.txt" > "$STATE/include.list"
  expand_list "$HERE/exclude.txt" > "$STATE/exclude.list"
  restic backup --json --files-from "$STATE/include.list" --exclude-file "$STATE/exclude.list" \
    --tag daily > "$STATE/backup.json" 2> "$STATE/backup.err" || rc=$?
  added=$(summary_field data_added "$STATE/backup.json")
  files_new=$(summary_field files_new "$STATE/backup.json")
  files_changed=$(summary_field files_changed "$STATE/backup.json")
  secs=$(summary_field total_duration "$STATE/backup.json")
  added=${added:-0}; secs=${secs:-0}
  case "$rc" in
    0) part OK "backup: ${files_new:-0} new, ${files_changed:-0} changed files, $(( ${added%%.*} / 1048576 )) MB uploaded, ${secs%%.*}s" ;;
    3) # macOS keeps some private file tags (com.apple.security.private.*) unreadable even to the
       # owner. The file CONTENT is saved; only that tag is skipped, so it is not a warning.
       errors=$(grep -c '"message_type":"error"' "$STATE/backup.err")
       tags=$(grep '"message_type":"error"' "$STATE/backup.err" | grep -c 'extended attribute com.apple.security.private')
       if [ "$errors" -gt 0 ] && [ "$errors" -eq "$tags" ]; then
         part OK "backup: ${files_new:-0} new, ${files_changed:-0} changed files, $(( ${added%%.*} / 1048576 )) MB uploaded, ${secs%%.*}s ($tags macOS-private file tags skipped; contents saved)"
       else
         part WARN "backup saved, but $((errors - tags)) files could not be read (details: $STATE/backup.err)"
       fi ;;
    *) fail "restic backup exit $rc: $(restic_error "$STATE/backup.err")" ;;
  esac
}

do_maintenance() {  # weekly: drop old copies, then verify the repository
  if ! restic forget --tag daily --keep-daily 7 --keep-weekly 5 --keep-monthly 12 --prune > "$STATE/forget.txt" 2>&1; then
    fail "restic forget/prune failed: $(grep -m 1 -iE 'fatal|error' "$STATE/forget.txt" | cut -c1-160)"
  fi
  if restic check --read-data-subset=5% > "$STATE/check.txt" 2>&1; then
    part OK "weekly: pruned, integrity check passed (5% read back)"
  else
    fail "restic integrity check failed: see $STATE/check.txt"
  fi
}

do_restore_test() {  # restore sample files from the newest backup and compare them with the originals
  local snap_time dir f orig n_ok=0 n_bad=0 n_skip=0 rel
  local samples=".zshrc .gitconfig .claude.json obsidian/llm-wiki/CLAUDE.md obsidian/llm-wiki/wiki/index.md ai/notes ai/sysadmin .ssh .hermes/config.yaml"
  set --
  for rel in $samples; do [ -e "$HOME/$rel" ] && set -- "$@" --include "$HOME/$rel"; done
  [ "$#" -gt 0 ] || fail "restore test: none of the sample files exist"
  # Snapshot time in local time, e.g. 2026-12-01T02:30:01 (restic prints fractions and an offset after it).
  snap_time=$(restic snapshots --latest 1 --json 2>/dev/null | sed -n 's/.*"time":"\([0-9T:-]\{19\}\).*/\1/p' | head -n 1)
  [ -n "$snap_time" ] || fail "restore test: no snapshot found"
  touch -t "$(date -j -f '%Y-%m-%dT%H:%M:%S' "$snap_time" +%Y%m%d%H%M.%S)" "$STATE/snap-time" \
    || fail "restore test: could not read the snapshot time"
  dir="$STATE/restore-test"
  mkdir -p "$dir"
  restic restore latest --target "$dir" "$@" > "$STATE/restore.txt" 2>&1 || fail "restore test: restic restore failed (see $STATE/restore.txt)"
  find "$dir" -type f > "$STATE/restored.list"
  while IFS= read -r f; do
    orig="${f#"$dir"}"
    # Changed since the backup: a difference is expected, so skip it. Unchanged: must match exactly.
    if [ "$orig" -nt "$STATE/snap-time" ]; then n_skip=$((n_skip + 1)); continue; fi
    if cmp -s "$f" "$orig"; then n_ok=$((n_ok + 1)); else n_bad=$((n_bad + 1)); fi
  done < "$STATE/restored.list"
  # The restored copies are temporary: move them aside, never delete.
  mkdir -p "$HOME/ai/_to_delete"
  mv "$dir" "$HOME/ai/_to_delete/restic-restore-test.$(date +%Y%m%d-%H%M%S)"
  if [ "$n_bad" -gt 0 ] || [ "$n_ok" -eq 0 ]; then
    fail "restore test: $n_ok files identical, $n_bad differed although unchanged since the backup, $n_skip changed since"
  fi
  part OK "restore test: $n_ok files identical, $n_skip changed since the backup (skipped)"
}

case "${1:-}" in
  run)
    preflight
    do_backup
    [ "$(date +%u)" = "7" ] && do_maintenance
    [ "$(date +%d)" = "01" ] && do_restore_test
    finish
    exit 0 ;;
  init)
    command -v restic >/dev/null || { echo "Install first: brew install restic rclone"; exit 1; }
    if [ -z "${RESTIC_PASSWORD:-}" ] && ! security find-generic-password -s "$KEYCHAIN_SERVICE" -a restic >/dev/null 2>&1; then
      pw=$(openssl rand -base64 33 | tr -d '\n')
      security add-generic-password -s "$KEYCHAIN_SERVICE" -a restic -w "$pw" -T /usr/bin/security \
        || { echo "Could not save the password in the keychain."; exit 1; }
      echo "Created a backup password in the login keychain (service $KEYCHAIN_SERVICE)."
      echo "Copy it into 1Password now. Show it with:"
      echo "  security find-generic-password -s $KEYCHAIN_SERVICE -a restic -w"
    fi
    preflight
    if restic cat config >/dev/null 2>&1; then echo "The repository already exists."; exit 0; fi
    restic init > "$STATE/init.txt" 2>&1 || fail "restic init failed: $(head -n 1 "$STATE/init.txt" | cut -c1-160)"
    part OK "init: repository created at $RESTIC_REPOSITORY"; finish ;;
  restore-test) preflight; do_restore_test; finish ;;
  snapshots)    preflight; restic snapshots ;;
  *) echo "usage: $0 run|init|restore-test|snapshots"; exit 2 ;;
esac
