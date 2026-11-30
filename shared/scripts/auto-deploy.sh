#!/bin/bash
# auto-deploy.sh - deploy merged scripts from this repo, then verify them (GitOps).
#
# Merging a PR into main is the deploy step: this job pulls main and installs every
# "deploy" file in the manifest whose deployed copy differs, then checks it. "check"
# files (systemd units, launchd plists, anything that needs sudo) are only compared:
# a difference is reported as DRIFT for a person to apply, never installed.
#
# Usage:   auto-deploy.sh REPO_DIR MANIFEST     (MANIFEST is relative to REPO_DIR)
#          auto-deploy.sh REPO_DIR MANIFEST --dry-run   (report only, change nothing)
# Run by:  Bluefin: auto-deploy.timer (hourly).  Mac: launchd com.oriel.workstation-automation-deploy (hourly).
# Install: ~/ai/sysadmin/auto-deploy/auto-deploy.sh  (a copy, so a pull cannot change what is running)
# Log:     ~/ai/notes/health/auto-deploy-<host>.log     one line per run (synced to both machines)
# Status:  ~/ai/notes/health/auto-deploy-<host>.status  every manifest file's state, rewritten each run;
#          the Bluefin health report reads both machines' status files.
# Alerts:  a desktop notice when files are deployed, when verification fails, when DRIFT
#          first appears, and on the second pull failure in a row (a brief network drop stays quiet).
# Undo:    a deployed file's previous version is kept as <file>.prev beside it.
#
# Manifest lines:  deploy|check  MODE  SOURCE(relative to repo)  DEST(~/ allowed)
# Blank lines and lines starting with # are ignored.
#
# macOS runs this with its system bash 3.2: no mapfile, no associative arrays.

set -u
export PATH="/opt/homebrew/bin:/home/linuxbrew/.linuxbrew/bin:/usr/local/bin:/usr/bin:/bin"
export GIT_TERMINAL_PROMPT=0

REPO="${1:-}"
MANIFEST_REL="${2:-}"
DRY_RUN=0
[ "${3:-}" = "--dry-run" ] && DRY_RUN=1
if [ -z "$REPO" ] || [ -z "$MANIFEST_REL" ]; then
  echo "usage: $0 REPO_DIR MANIFEST [--dry-run]" >&2
  exit 2
fi

HOST=$(hostname -s)
LOG_DIR="$HOME/ai/notes/health"
LOG="$LOG_DIR/auto-deploy-$HOST.log"
STATUS="$LOG_DIR/auto-deploy-$HOST.status"
# Work files: local only (not in the synced notes), overwritten each run, never deleted.
STATE_DIR="$HOME/.local/state/auto-deploy"
STATUS_TMP="$STATE_DIR/status.tmp"
[ "$DRY_RUN" -eq 1 ] && STATUS_TMP="$STATE_DIR/status-dry-run.tmp"
mkdir -p "$LOG_DIR" "$STATE_DIR"

log() { [ "$DRY_RUN" -eq 1 ] && { echo "LOG: $1"; return 0; }; printf '%s %s\n' "$(date +%Y-%m-%dT%H:%M:%S%z)" "$1" >> "$LOG"; }

notify() {  # notify TITLE BODY
  [ "$DRY_RUN" -eq 1 ] && { echo "NOTICE: $1 - $2"; return 0; }
  if command -v notify-send >/dev/null 2>&1; then
    notify-send -a "Auto-deploy" "$1" "$2" 2>/dev/null || true
  elif command -v osascript >/dev/null 2>&1; then
    osascript -e 'on run argv' \
      -e 'display notification (item 2 of argv) with title (item 1 of argv)' \
      -e 'end run' "$1" "$2" >/dev/null 2>&1 || true
  fi
}

fail() {  # fail REASON [pull]: log, alert, write a FAIL status, exit
  log "FAIL $1"
  if [ "${2:-}" = "pull" ]; then
    # Network trouble: alert only on the second failure in a row.
    case "$(tail -n 2 "$LOG" 2>/dev/null | awk '{printf "%s ", $2}')" in
      "FAIL FAIL ") notify "Auto-deploy failed on $HOST" "$1. See $LOG" ;;
    esac
  else
    notify "Auto-deploy failed on $HOST" "$1. See $LOG"
  fi
  if [ "$DRY_RUN" -eq 0 ]; then
    { echo "updated: $(date +%Y-%m-%dT%H:%M:%S%z)"; echo "result: FAIL $1"; } > "$STATUS"
  fi
  exit 1
}

expand_dest() {  # turn a leading ~/ into $HOME/
  # shellcheck disable=SC2088  # a literal "~/" from the manifest is meant here.
  local tilde_slash='~/'
  if [ "${1:0:2}" = "$tilde_slash" ]; then printf '%s/%s\n' "$HOME" "${1:2}"; else printf '%s\n' "$1"; fi
}

# ---------- 1. Update the repo: main only, clean, fast-forward only ----------
[ -d "$REPO/.git" ] || fail "repo not found at $REPO"
branch=$(git -C "$REPO" symbolic-ref --short HEAD 2>/dev/null) || fail "could not read the branch"
[ "$branch" = "main" ] || fail "repo is on branch $branch, not main; nothing was deployed"
[ -z "$(git -C "$REPO" status --porcelain 2>/dev/null)" ] || fail "repo has local changes; nothing was deployed"

if ! out=$(git -C "$REPO" -c http.lowSpeedLimit=1000 -c http.lowSpeedTime=30 pull --ff-only --quiet 2>&1); then
  reason=$(printf '%s\n' "$out" | grep -m 1 -E '^(fatal|error):' || printf '%s\n' "$out" | head -n 1)
  fail "git pull: $(printf '%s' "$reason" | cut -c1-160)" pull
fi
# Deploy only what is on GitHub's main: never a local commit that was not reviewed.
head=$(git -C "$REPO" rev-parse HEAD) || fail "could not read HEAD"
remote=$(git -C "$REPO" rev-parse origin/main 2>/dev/null) || fail "could not read origin/main"
[ "$head" = "$remote" ] || fail "local main differs from origin/main; nothing was deployed"
commit=$(git -C "$REPO" rev-parse --short HEAD)

MANIFEST="$REPO/$MANIFEST_REL"
[ -f "$MANIFEST" ] || fail "manifest not found: $MANIFEST_REL"

# ---------- 2. Walk the manifest ----------
deployed=""; drift=""; errors=""
: > "$STATUS_TMP"
while read -r action mode src dest extra; do
  case "$action" in ""|\#*) continue ;; esac
  if [ -z "$dest" ] || [ -n "$extra" ]; then
    errors="$errors bad-line:$src"; echo "ERROR    bad manifest line: $action $mode $src $dest $extra" >> "$STATUS_TMP"; continue
  fi
  s="$REPO/$src"; d=$(expand_dest "$dest"); name=$(basename "$d")
  if [ ! -f "$s" ]; then
    errors="$errors $src"; echo "ERROR    $src is missing from the repo" >> "$STATUS_TMP"; continue
  fi
  if [ -f "$d" ] && cmp -s "$s" "$d"; then
    echo "in sync  $dest" >> "$STATUS_TMP"; continue
  fi
  case "$action" in
    check)
      drift="$drift $name"
      if [ -f "$d" ]; then echo "DRIFT    $dest  (differs from $src; apply by hand, see README)" >> "$STATUS_TMP"
      else echo "DRIFT    $dest  (not installed; apply by hand, see README)" >> "$STATUS_TMP"; fi
      ;;
    deploy)
      if [ "$DRY_RUN" -eq 1 ]; then
        echo "WOULD DEPLOY  $dest" >> "$STATUS_TMP"; deployed="$deployed $name"; continue
      fi
      mkdir -p "$(dirname "$d")" || { errors="$errors $name"; echo "ERROR    could not create the folder for $dest" >> "$STATUS_TMP"; continue; }
      kept="new file"
      if [ -f "$d" ]; then cp -p "$d" "$d.prev" && kept="previous kept as $name.prev"; fi
      # Copy to a temp file beside the target, then rename: the swap is atomic, so a
      # script that is running right now keeps reading its old copy.
      if cp "$s" "$d.new.$$" && chmod "$mode" "$d.new.$$" && mv -f "$d.new.$$" "$d" && cmp -s "$s" "$d"; then
        deployed="$deployed $name"; echo "deployed $dest  ($kept)" >> "$STATUS_TMP"
      else
        errors="$errors $name"; echo "ERROR    deploy or verify failed for $dest" >> "$STATUS_TMP"
        if [ -f "$d.new.$$" ]; then
          mkdir -p "$HOME/ai/_to_delete"; mv -f "$d.new.$$" "$HOME/ai/_to_delete/" 2>/dev/null || true
        fi
      fi
      ;;
    *)
      errors="$errors $src"; echo "ERROR    unknown action '$action' for $src" >> "$STATUS_TMP" ;;
  esac
done < "$MANIFEST"

# ---------- 3. Status file, log line, notices ----------
prev_drift=""
[ -f "$STATUS" ] && prev_drift=$(grep '^DRIFT' "$STATUS" 2>/dev/null)
{
  echo "updated: $(date +%Y-%m-%dT%H:%M:%S%z)"
  echo "host: $HOST"
  echo "repo: $REPO at $commit (main = origin/main)"
  if [ -n "$errors" ]; then echo "result: ERROR"
  elif [ -n "$drift" ]; then echo "result: DRIFT (check-only files need a manual step)"
  else echo "result: OK"; fi
  cat "$STATUS_TMP"
} > "$STATUS_TMP.full"
if [ "$DRY_RUN" -eq 1 ]; then
  cat "$STATUS_TMP.full"
  exit 0
fi
cp -f "$STATUS_TMP.full" "$STATUS"

if [ -n "$errors" ]; then
  log "ERROR at $commit:$errors"
  notify "Auto-deploy error on $HOST" "Failed:$errors. See $STATUS"
  exit 1
fi
if [ -n "$deployed" ]; then
  log "OK deployed at $commit:$deployed"
  notify "Auto-deploy on $HOST" "Deployed and verified:$deployed (commit $commit)"
else
  log "OK unchanged $commit"
fi
new_drift=$(grep '^DRIFT' "$STATUS")
if [ -n "$new_drift" ] && [ "$new_drift" != "$prev_drift" ]; then
  notify "Manual step needed on $HOST" "Check-only files differ from the repo:$drift. See $STATUS"
fi
exit 0
