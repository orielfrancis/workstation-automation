#!/usr/bin/env bash
# oxps3-check.sh - read-only status of the Bazzite laptop (oxps3-bazz). It changes nothing.
# Based on secureblue/scripts/oxps2-check.sh.
# Usage:   oxps3-check.sh            print the status
#          oxps3-check.sh --report   also write ~/ai/notes/health/oxps3-bazz-YYYY-MM-DD.md, log one line,
#                                    and show a desktop notice if a line says CHECK
# Run by:  oxps3-health.timer (user), 20 minutes after boot, then daily.
# Log:     ~/ai/notes/health/oxps3-health-<host>.log, one line per --report run.
set -u
export PATH="/home/linuxbrew/.linuxbrew/bin:$HOME/.local/bin:/usr/local/bin:/usr/bin:/bin"

REPORT=0; [ "${1:-}" = "--report" ] && REPORT=1
HOST=$(hostname -s)
HEALTH="$HOME/ai/notes/health"
FAILS=0
OUT=""

say()  { OUT+="$1"$'\n'; }
ok()   { say "  ok       $1"; }
bad()  { say "  CHECK    $1"; FAILS=$((FAILS + 1)); }
t()    { local label=$1; shift; if "$@" >/dev/null 2>&1; then ok "$label"; else bad "$label"; fi; }

# A job log is fresh when its last line is younger than MAX hours and does not start with FAIL.
log_ok() {  # log_ok FILE MAX_HOURS
  local f=$1 max=$2 last
  [ -f "$f" ] || return 1
  last=$(tail -n1 "$f")
  case "$last" in *" FAIL"*) return 1 ;; esac
  [ $(( $(date +%s) - $(stat -c %Y "$f") )) -le $(( max * 3600 )) ]
}

# After a long time off, uupd starts soon after the boot and needs some minutes. So the first
# 2 hours after a boot are not a fault. The journal is read for the result of the last 3 days.
uupd_ok() {
  [ "$(cut -d. -f1 /proc/uptime)" -lt 7200 ] && return 0
  [ "$(systemctl is-active uupd.service)" = activating ] && return 0
  journalctl -u uupd.service --since '-3 days' -o cat --no-pager 2>/dev/null \
    | grep -c 'Updates Completed Successfully' > /dev/null
}

# The backup must be younger than 26 hours, or running now. A running oneshot service is
# "activating", not "active".
backup_ok() {
  local f="$HEALTH/restic-backup-$HOST.log"
  [ "$(systemctl --user is-active restic-backup.service)" = activating ] && return 0
  log_ok "$f" 26 && tail -n1 "$f" | grep -q ' OK '
}

# Names every failed service, so that a fault outside this script's own list is seen too.
# No answer from systemctl is also a fault: it must not look like "no failed services".
failed_units() {  # failed_units LABEL [--user]
  local label=$1 units; shift
  if ! units=$(systemctl "$@" list-units --failed --plain --no-legend --no-pager 2>/dev/null); then
    bad "$label: systemctl gave no answer"; return
  fi
  units=$(awk '{print $1}' <<< "$units" | paste -sd ' ')
  if [ -z "$units" ]; then ok "no failed $label"; else bad "failed $label: $units"; fi
}

say "oxps3-bazz status, $(date '+%F %R')"
say "OS: $(rpm-ostree status --booted 2>/dev/null | awk '/Version:/{print $2; exit}')"
staged=$(rpm-ostree status --json 2>/dev/null | python3 -I -c 'import json,sys; d=json.load(sys.stdin)["deployments"]; s=[x for x in d if x.get("staged")]; print(s[0].get("version","") if s else "")' 2>/dev/null)
if [ -n "$staged" ]; then say "OS update staged: $staged (applies at the next restart)"; else say "OS update staged: none"; fi

say "Tools"
for c in brew gh git vim aichat gitleaks yq tailscale restic rclone; do t "$c installed" command -v "$c"; done
t "GitHub sign-in (gh)" gh auth status

say "Tailscale and AI"
t "tailscaled running" systemctl is-active tailscaled
# The Ollama address comes from the aichat config, so no address is stored in this repo.
ollama=$(awk '/name: ollama/{f=1} f&&/api_base:/{print $2; exit}' "$HOME/.config/aichat/config.yaml" 2>/dev/null)
ollama=${ollama%/v1}
if [ -n "$ollama" ]; then t "Mac Ollama reachable (aichat config)" curl -sf --max-time 8 "$ollama/api/tags"
else bad "Mac Ollama address not found in the aichat config"; fi

say "Notes hub"
t "notes-sync.timer active" systemctl --user is-active notes-sync.timer
t "last notes-sync run OK" sh -c "tail -n1 '$HEALTH/notes-sync-$HOST.log' | grep -q ' OK '"
t "publish-notes.sh present" test -x "$HOME/ai/sysadmin/publish-notes.sh"
t "Syncthing is off (decided 2026-12-23)" sh -c '! pgrep -x syncthing'

say "Rules and scripts"
t "ai-config-pull.timer active" systemctl --user is-active ai-config-pull.timer
t "ai-config clone on main" sh -c '[ "$(git -C ~/dev/ai-config branch --show-current)" = main ]'
t "auto-deploy.timer active" systemctl --user is-active auto-deploy.timer
t "last auto-deploy run OK (2 h)" log_ok "$HEALTH/auto-deploy-$HOST.log" 2
t "CLAUDE.md uses ai-config" grep -q 'ai-config/machines/oxps3-bazz.md' "$HOME/.claude/CLAUDE.md"

say "Updates and cleanup"
t "uupd.timer active (OS, Flatpak, Homebrew)" systemctl is-active uupd.timer
t "last uupd run OK (3 days)" uupd_ok
t "clean-to-delete.timer active" systemctl --user is-active clean-to-delete.timer
t "last clean-to-delete run OK (3 days)" log_ok "$HEALTH/clean-to-delete-$HOST.log" 72

say "Backup"
t "restic-backup.timer active" systemctl --user is-active restic-backup.timer
t "last backup OK (26 h) or running now" backup_ok

say "Services"
failed_units "system services"
failed_units "user services" --user

say "Security (for information)"
say "  $(mokutil --sb-state 2>/dev/null | head -n1)"

say ""
if [ "$FAILS" -eq 0 ]; then say "All ok."; else say "$FAILS line(s) say CHECK. See the runbook 2026-12-23-oxps3-bazz-setup-runbook."; fi

printf '%s' "$OUT"

if [ "$REPORT" -eq 1 ]; then
  mkdir -p "$HEALTH"
  { echo "# oxps3-bazz health $(date +%F)"; echo; echo '```'; printf '%s' "$OUT"; echo '```'; } > "$HEALTH/oxps3-bazz-$(date +%F).md"
  if [ "$FAILS" -eq 0 ]; then res="OK all ok"; else res="CHECK $FAILS line(s)"; fi
  printf '%s %s\n' "$(date +%Y-%m-%dT%H:%M:%S%z)" "$res" >> "$HEALTH/oxps3-health-$HOST.log"
  if [ "$FAILS" -gt 0 ]; then
    notify-send -u critical "oxps3-bazz needs a look" "$FAILS line(s) say CHECK. Report: $HEALTH/oxps3-bazz-$(date +%F).md" 2>/dev/null || true
  fi
fi
exit 0
