#!/usr/bin/env bash
# flatpak-update.sh - update the user's Flatpak apps on the secureblue laptop (oxps2).
# Run by:  flatpak-update.timer (user), 10 minutes after boot and then once a day.
#          The service runs only on the charger (ConditionACPower=true).
# Rules:   only with enough free space; never restarts anything; never removes an app.
# Usage:   flatpak-update.sh [--dry-run]   (--dry-run lists the updates and changes nothing)
# Log:     ~/ai/notes/health/flatpak-update-<host>.log, one line per run.
# Alerts:  a desktop notice when apps were updated or the run failed.
set -uo pipefail
export PATH="/usr/bin:/bin"

MIN_FREE_GB=5
HOST=$(hostname -s)
LOG="$HOME/ai/notes/health/flatpak-update-$HOST.log"
DRY=0; [ "${1:-}" = "--dry-run" ] && DRY=1

log() {
  if [ "$DRY" -eq 1 ]; then echo "LOG: $1"; return; fi
  mkdir -p "$(dirname "$LOG")"
  printf '%s %s\n' "$(date +%Y-%m-%dT%H:%M:%S%z)" "$1" >> "$LOG"
}
notify() { [ "$DRY" -eq 1 ] && { echo "NOTICE: $1 - $2"; return; }; notify-send "$1" "$2" 2>/dev/null || true; }

# 1. Enough free space where the user's Flatpaks live
dir="$HOME/.local/share/flatpak"
[ -d "$dir" ] || dir="$HOME"
free_gb=$(df -P -BG "$dir" | awk 'NR==2 {gsub("G","",$4); print $4}')
if [ "${free_gb:-0}" -lt "$MIN_FREE_GB" ]; then
  log "SKIP only ${free_gb}G free, need ${MIN_FREE_GB}G"
  notify "Flatpak update skipped" "Only ${free_gb} GB free. Make space, then it runs tomorrow."
  exit 0
fi

# 2. What would change
if ! pending=$(flatpak remote-ls --user --updates --columns=application 2>&1); then
  log "FAIL could not list updates: $(printf '%s' "$pending" | tail -n1 | cut -c1-160)"
  notify "Flatpak update failed" "Could not reach Flathub. See $LOG"
  exit 1
fi
count=$(printf '%s\n' "$pending" | grep -c . || true)
if [ "$count" -eq 0 ]; then
  log "OK nothing to update"
  exit 0
fi
names=$(printf '%s\n' "$pending" | paste -sd, | cut -c1-200)
if [ "$DRY" -eq 1 ]; then
  echo "would update $count: $names"
  exit 0
fi

# 3. Update (no prompts, nothing removed)
if out=$(flatpak update --user -y --noninteractive 2>&1); then
  log "OK updated $count: $names"
  notify "Flatpak apps updated" "$count updated: $names. Restart an app to use its new version."
else
  log "FAIL flatpak update: $(printf '%s' "$out" | tail -n1 | cut -c1-160)"
  notify "Flatpak update failed" "See $LOG"
  exit 1
fi
