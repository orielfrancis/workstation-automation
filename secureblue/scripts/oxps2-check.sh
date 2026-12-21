#!/usr/bin/env bash
# oxps2-check.sh - read-only status of the secureblue laptop (oxps2). It changes nothing.
# Usage:   oxps2-check.sh            print the status
#          oxps2-check.sh --report   also write ~/ai/notes/health/oxps2-YYYY-MM-DD.md, log one line,
#                                    and show a desktop notice if a line says CHECK
# Run by:  oxps2-health.timer (user), 20 minutes after boot, then daily.
# Log:     ~/ai/notes/health/oxps2-health-<host>.log, one line per --report run.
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

say "oxps2 status, $(date '+%F %R')"
say "OS: $(rpm-ostree status --booted 2>/dev/null | awk '/Version:/{print $2; exit}')"
staged=$(rpm-ostree status --json 2>/dev/null | python3 -I -c 'import json,sys; d=json.load(sys.stdin)["deployments"]; s=[x for x in d if x.get("staged")]; print(s[0].get("version","") if s else "")' 2>/dev/null)
if [ -n "$staged" ]; then say "OS update staged: $staged (applies at the next restart)"; else say "OS update staged: none"; fi

say "Tools"
for c in brew gh git vim aichat gitleaks yq tailscale; do t "$c installed" command -v "$c"; done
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

say "Rules and scripts"
t "ai-config-pull.timer active" systemctl --user is-active ai-config-pull.timer
t "ai-config clone on main" sh -c '[ "$(git -C ~/dev/ai-config branch --show-current)" = main ]'
t "auto-deploy.timer active" systemctl --user is-active auto-deploy.timer
t "last auto-deploy run OK (2 h)" log_ok "$HEALTH/auto-deploy-$HOST.log" 2
t "CLAUDE.md uses ai-config" grep -q 'ai-config/machines/oxps2.md' "$HOME/.claude/CLAUDE.md"

say "Updates and cleanup"
t "flatpak-update.timer active" systemctl --user is-active flatpak-update.timer
t "last Flatpak update OK (3 days)" log_ok "$HEALTH/flatpak-update-$HOST.log" 72
t "brew-upgrade.timer active (secureblue)" systemctl is-active brew-upgrade.timer
t "rpm-ostreed-automatic.timer active (secureblue)" systemctl is-active rpm-ostreed-automatic.timer
t "clean-to-delete.timer active" systemctl --user is-active clean-to-delete.timer
t "last clean-to-delete run OK (3 days)" log_ok "$HEALTH/clean-to-delete-$HOST.log" 72

say "Backup"
t "restic-backup.timer active" systemctl --user is-active restic-backup.timer
# After a long time off, the backup starts 15 minutes after boot and can still be running now.
# A running oneshot service is "activating", not "active".
t "last backup OK (26 h) or running now" sh -c "[ \"\$(systemctl --user is-active restic-backup.service)\" = activating ] || { f='$HEALTH/restic-backup-$HOST.log'; [ -f \"\$f\" ] && tail -n1 \"\$f\" | grep -q ' OK ' && [ \$(( \$(date +%s) - \$(stat -c %Y \"\$f\") )) -le 93600 ]; }"

say "secureblue hardening (expected: disabled)"
for r in set-container-userns set-unconfined-userns set-xwayland; do
  say "$(printf '  %-24s %s' "$r" "$(ujust "$r" status 2>/dev/null | tail -n1)")"
done

say ""
if [ "$FAILS" -eq 0 ]; then say "All ok."; else say "$FAILS line(s) say CHECK. See the runbook 2026-12-21-oxps2-secureblue-setup-runbook."; fi

printf '%s' "$OUT"

if [ "$REPORT" -eq 1 ]; then
  mkdir -p "$HEALTH"
  { echo "# oxps2 health $(date +%F)"; echo; echo '```'; printf '%s' "$OUT"; echo '```'; } > "$HEALTH/oxps2-$(date +%F).md"
  if [ "$FAILS" -eq 0 ]; then res="OK all ok"; else res="CHECK $FAILS line(s)"; fi
  printf '%s %s\n' "$(date +%Y-%m-%dT%H:%M:%S%z)" "$res" >> "$HEALTH/oxps2-health-$HOST.log"
  if [ "$FAILS" -gt 0 ]; then
    notify-send -u critical "oxps2 needs a look" "$FAILS line(s) say CHECK. Report: $HEALTH/oxps2-$(date +%F).md" 2>/dev/null || true
  fi
fi
exit 0
