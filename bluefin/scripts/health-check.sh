#!/usr/bin/env bash
# Bluefin nightly health check (READ-ONLY).
# Collects system facts, then asks Claude Code (headless, no tools) to write a short report.
# Install location: ~/ai/sysadmin/health/health-check.sh
# Run by:           ~/.config/systemd/user/bluefin-health.timer (daily 04:45, after uupd)
# Raw data:         ~/ai/sysadmin/health/raw/bluefin-YYYY-MM-DD.txt   (local only, not synced)
# Report:           ~/ai/notes/health/bluefin-YYYY-MM-DD.md           (synced via pCloud)
# Undo:             systemctl --user disable --now bluefin-health.timer

set -u
DATE=$(date +%F)
RAW_DIR="$HOME/ai/sysadmin/health/raw"
OUT_DIR="$HOME/ai/notes/health"
RAW="$RAW_DIR/bluefin-$DATE.txt"
OUT="$OUT_DIR/bluefin-$DATE.md"
TMP="$RAW_DIR/summary.tmp"   # overwritten each run; nothing is deleted
CLAUDE="$HOME/.local/bin/claude"
BREW="/home/linuxbrew/.linuxbrew/bin/brew"
GH="/home/linuxbrew/.linuxbrew/bin/gh"
CD_STATUS="$HOME/.local/share/claude-desktop-install/update-status.txt"
mkdir -p "$RAW_DIR" "$OUT_DIR"

section() { printf '\n===== %s =====\n' "$1"; }
run() { local title="$1"; shift; section "$title"; timeout 180 "$@" 2>&1 </dev/null || echo "(exit code $?)"; }

# ---------- 1. Collect (read-only commands, no sudo) ----------
{
  echo "Bluefin health raw data - $(date)"
  run "Host and uptime"                 bash -c 'hostnamectl; echo; uptime'
  run "OS deployments (rpm-ostree)"     rpm-ostree status
  run "Disk usage"                      df -h -x tmpfs -x devtmpfs -x efivarfs -x overlay
  run "Memory and swap"                 free -h
  run "Failed system units"             systemctl --failed --no-pager
  run "Failed user units"               systemctl --user --failed --no-pager
  run "Journal errors, last 24h, grouped (count, most frequent first; digits shown as N)" bash -c 'journalctl -p 3 --since "24 hours ago" --no-pager -q -o cat | sed -E "s/[0-9]+/N/g" | sort | uniq -c | sort -rn | head -n 40'
  run "Journal errors, last 24h, total count" bash -c 'journalctl -p 3 --since "24 hours ago" --no-pager -q | wc -l'
  run "Journal errors, last 24h, newest 15 with timestamps" bash -c 'journalctl -p 3 --since "24 hours ago" --no-pager -q | tail -n 15'
  run "Recent boots (last 5)"           bash -c 'journalctl --list-boots --no-pager -q | tail -n 5'
  run "Shutdown/reboot history (clean shutdowns are logged)" bash -c 'last -x -F reboot shutdown 2>/dev/null | head -n 12'
  run "Previous boot: last 15 log lines before it ended" bash -c 'journalctl -b -1 -n 15 --no-pager -q 2>&1'
  # shellcheck disable=SC2016  # $(...) is expanded by the inner bash -c.
  run "Power profile (tuned-ppd; powerprofilesctl is not installed)" bash -c 'tuned-adm active; echo "firmware platform_profile: $(cat /sys/firmware/acpi/platform_profile 2>/dev/null)"'
  run "Temperatures"                    bash -c 'command -v sensors >/dev/null && sensors || echo "lm_sensors not installed"'
  # shellcheck disable=SC2016  # $b and $(...) are expanded by the inner bash -c.
  run "Battery"                         bash -c 'b=$(upower -e | grep -m1 BAT); [ -n "$b" ] && upower -i "$b" || echo "no battery found"'
  run "Flatpak updates available"       flatpak remote-ls --updates
  run "Homebrew outdated"               bash -c "[ -x $BREW ] && $BREW outdated || echo 'brew not found'"
  run "1Password (Homebrew cask, upgraded by hand)" bash -c "$BREW info --cask 1password-gui-linux 2>&1 | sed -n '1p;4p'; [ -x /home/linuxbrew/.linuxbrew/bin/1password ] && echo 'program: OK' || echo 'program: MISSING (broken install)'; echo 'update waiting:'; $BREW outdated --cask --verbose 1password-gui-linux || true"
  run "Firmware updates (fwupd)"        fwupdmgr get-updates --no-unreported-check
  run "Tailscale"                       tailscale status
  run "pCloud processes (should be exactly one client)" bash -c 'ps -eo pid,etime,stat,args | grep -i "[p]cloud" || echo "NO sync client process found"'
  # shellcheck disable=SC2016
  run "Desktop login (pCloud, the keyring's GitHub login and pop-ups need one)" bash -c 'd=$(loginctl show-user "$USER" -p Display --value 2>/dev/null); if [ -n "$d" ]; then echo "logged in: graphical session $d"; else echo "NOT LOGGED IN to the desktop (last boot $(uptime -s))"; fi'
  run "pCloud autostart entries"        bash -c 'ls -1 ~/.config/autostart 2>/dev/null | grep -i "[c]loud" || echo "none"'
  run "Top 10 processes by memory"      bash -c 'ps -eo pid,comm,%mem,%cpu --sort=-%mem | head -n 11'
  run "Claude Code version"             "$CLAUDE" --version
  # --- Automation status (files written by the automations themselves; ~/ai/notes is synced, so the Mac's are here too) ---
  # shellcheck disable=SC2016  # $f is expanded by the inner bash -c.
  run "Auto-deploy and drift, both machines (status files)" bash -c 'for f in "$HOME"/ai/notes/health/auto-deploy-*.status; do [ -e "$f" ] || { echo "no status files yet"; break; }; echo "--- $(basename "$f")"; cat "$f"; done'
  # shellcheck disable=SC2016
  run "Auto-deploy, last 3 runs per machine" bash -c 'for f in "$HOME"/ai/notes/health/auto-deploy-*.log; do [ -e "$f" ] || { echo "no logs yet"; break; }; echo "--- $(basename "$f")"; tail -n 3 "$f"; done'
  # shellcheck disable=SC2016
  run "LLM Wiki git backup (Mac), last 2 runs" bash -c 'for f in "$HOME"/ai/notes/health/llm-wiki-backup-*.log; do [ -e "$f" ] || { echo "no log yet"; break; }; echo "--- $(basename "$f")"; tail -n 2 "$f"; done'
  # shellcheck disable=SC2016
  run "restic backup to pCloud (Mac and Bluefin), last 3 runs each" bash -c 'for f in "$HOME"/ai/notes/health/restic-backup-*.log; do [ -e "$f" ] || { echo "no log yet"; break; }; echo "--- $(basename "$f")"; tail -n 3 "$f"; done'
  # shellcheck disable=SC2016
  run "Mac _to_delete cleanup, last 2 runs" bash -c 'for f in "$HOME"/ai/notes/health/clean-to-delete-*.log; do [ -e "$f" ] || { echo "no log yet"; break; }; echo "--- $(basename "$f")"; tail -n 2 "$f"; done'
  # shellcheck disable=SC2016
  run "ai-config pull, last run per machine" bash -c 'for f in "$HOME"/ai/notes/health/ai-config-pull-*.log; do [ -e "$f" ] || { echo "no logs"; break; }; echo "$(basename "$f"): $(tail -n 1 "$f")"; done'
  # shellcheck disable=SC2016
  run "Rex terminal servers (Mac check), last 2 runs" bash -c 'for f in "$HOME"/ai/notes/health/rex-health-*.log; do [ -e "$f" ] || { echo "no log yet"; break; }; echo "--- $(basename "$f")"; tail -n 2 "$f"; done'
  # shellcheck disable=SC2016
  run "Setup map (Mac), last 2 runs" bash -c 'for f in "$HOME"/ai/notes/health/setup-map-*.log; do [ -e "$f" ] || { echo "no log yet"; break; }; echo "--- $(basename "$f")"; tail -n 2 "$f"; done'
  # shellcheck disable=SC2016
  run "Stack facts (both machines), last 2 runs" bash -c 'for f in "$HOME"/ai/notes/health/stack-facts-*.log; do [ -e "$f" ] || { echo "no log yet"; break; }; echo "--- $(basename "$f")"; tail -n 2 "$f"; done'
  run "Notes hub sync (both machines), last 2 runs" bash -c 'for f in "$HOME"/ai/notes/health/notes-sync-*.log; do [ -e "$f" ] || { echo "no log yet"; break; }; echo "--- $(basename "$f")"; tail -n 2 "$f"; done'
  # shellcheck disable=SC2016
  run "Claude Desktop auto-update" bash -c 'cat "$1" 2>/dev/null || echo "no status file"; echo "last runs:"; tail -n 3 "$HOME"/ai/notes/health/claude-desktop-autoupdate-*.log 2>/dev/null || echo "no log yet"' _ "$CD_STATUS"
  # shellcheck disable=SC2016
  run "Model watch (weekly), last run" bash -c 'for f in "$HOME"/ai/notes/health/model-watch-*.log; do [ -e "$f" ] || { echo "no log yet"; break; }; tail -n 1 "$f"; done'
  run "Left 4 Dead 2 watchlist (l4d2-watch)" systemctl --user show l4d2-watch.service -p LoadState,UnitFileState,ActiveState,SubState,NRestarts
  run "Hermes phone access"             "$HOME/ai/sysadmin/health/hermes-phone-check.sh"
  run "Open pull requests waiting for review (GitHub)" "$GH" api graphql -f query='{viewer{pullRequests(states:OPEN,first:50,orderBy:{field:CREATED_AT,direction:ASC}){nodes{url title createdAt}}}}' --jq '.data.viewer.pullRequests.nodes[] | "PR: \(.url) | \(.title) | opened \(.createdAt[0:10])"'
} > "$RAW" 2>&1

# ---------- 2. Find previous report for comparison ----------
PREV=""
for f in "$OUT_DIR"/bluefin-*.md; do
  [ -e "$f" ] || continue        # no reports yet: the glob stays unexpanded
  [ "$f" = "$OUT" ] && continue  # skip today's report
  PREV="$f"                      # glob is sorted, so the last one kept is the newest
done

PROMPT="You are a Linux systems engineer reviewing nightly health data for the owner's Bluefin DX laptop \
(Dell XPS 15 9530, Fedora Atomic / immutable, docked with lid closed, always on). \
The raw data is on stdin. Write a concise Markdown report. \
Line 1: '# Bluefin health - $DATE'. \
Line 3: 'Status: OK' or 'Status: Attention' or 'Status: Action needed', followed by one sentence. \
Then a table: Check | Result | Status. \
Then 'Action items': exact commands for the owner to run, what each does, and whether it needs sudo. \
Never suggest dnf or rpm-ostree install; use flatpak, brew or distrobox. Never suggest ujust update or rpm-ostree reset: layered packages (brave-origin-nightly, espanso) make bootc refuse and reset would remove them. For OS updates suggest rpm-ostree upgrade (uupd already falls back to it nightly). \
Flag: any filesystem above 80 percent, failed units, repeated journal errors, a staged rpm-ostree deployment waiting for reboot, \
firmware updates, battery full-charge capacity below 80 percent of design, high temperatures, Tailscale logged out or stopped, pCloud not running. \
If the Desktop login section says NOT LOGGED IN, say so in the Status sentence: pCloud (which brings the Mac's logs), the GitHub login kept in the keyring (ai-config pull, pull-request check) and desktop pop-ups all wait for a login, so stale Mac logs and those failures are most likely knock-on effects. \
The owner sometimes reboots on purpose (updates, maintenance). Treat a reboot as deliberate and OK when the shutdown history or the previous boot's last log lines show an orderly shutdown; \
flag a reboot only when it looks unclean (no shutdown record, crash, panic, watchdog, power loss). \
Known noise to list as Info, not Attention: SELinux denials for lsblk under bootupd_t (logged only, permissive) and chcon mac_admin under tuned_t (Fedora policy gap), \
udev 'Unknown group' lines in early boot, ACPI BIOS symbol errors, and the firewalld 'docker-forwarding' NAME_CONFLICT. \
Fans: idle fans of about 4000-4700 RPM with the lid closed are a known, still-open issue (Balanced idle baseline on Oct 27: 4274/4000 RPM, CPU 64 C, RAM 48.8/46.8 C). Report fan speeds and temperatures with the change since the last report; flag Attention only if fans or temperatures rise clearly above that baseline or RAM exceeds 52 C. \
Power mode is managed by tuned-ppd: powerprofilesctl is NOT installed, so never suggest it; to view use tuned-adm active, to change use GNOME Quick Settings > Power Mode. \
Power mode is Balanced (tuned balanced, firmware balanced). A Power Saver test on Oct 27-28 did not lower idle fan speed, so do not recommend power-profile changes; report the active profile and flag it only if it is not balanced. \
Bluetooth SCO or hands-free messages mean a headset was in call/voice mode; list them as Info unless the headset disconnects repeatedly. \
Bluefin auto-updates nightly via uupd at about 4:00-4:15 AM, before this report; a staged rpm-ostree deployment just means reboot when convenient (Info, not Attention). \
1Password is a Homebrew cask upgraded only by hand: flag Attention if it shows 'Not installed' or 'program: MISSING', and if an update is waiting list it as Attention with the command 'brew upgrade --cask 1password-gui-linux' (needs one sudo/YubiKey tap). \
Journal errors are given as grouped counts across the full 24 hours (digits replaced by N): summarize them by count and source, and call out anything new compared with the previous report. \
Automation sections (auto-deploy and drift, LLM Wiki git backup, restic backup per machine, ai-config pull, Claude Desktop auto-update, Hermes phone access, Left 4 Dead 2 watchlist, open pull requests): give each one table row with its result; \
a separate 'Needs you' section is appended to the report by the script, so do not repeat those items as action items. \
Do not invent data. If a section errored or is missing, say so. Output only the report."
if [ -n "$PREV" ]; then
  PROMPT="$PROMPT A previous report follows the raw data; add a short 'Changes since last report' section."
fi

# ---------- 3. Summarize with Claude Code (no tools allowed) ----------
{
  cat "$RAW"
  if [ -n "$PREV" ]; then echo; echo "===== PREVIOUS REPORT ($(basename "$PREV")) ====="; cat "$PREV"; fi
} | timeout 600 "$CLAUDE" -p "$PROMPT" \
      --disallowedTools "Bash,Edit,Write,NotebookEdit,WebFetch,WebSearch" \
      > "$TMP" 2>&1
RC=$?

if [ $RC -eq 0 ] && [ -s "$TMP" ]; then
  cp -f "$TMP" "$OUT"
else
  {
    echo "# Bluefin health - $DATE"
    echo
    echo "Status: Attention - the AI summary failed (exit code $RC). Raw data below."
    echo
    echo '```'
    cat "$TMP" 2>/dev/null
    echo
    cat "$RAW"
    echo '```'
  } > "$OUT"
fi

# ---------- 3b. 1Password: fixed text + its own notification (not left to the AI) ----------
# The cask needs sudo, so it is never upgraded automatically (see runbook A8/A9).
# Reads the "1Password" section that run() already collected into $RAW; runs no new commands.
OP_SEC=$(sed -n '/^===== 1Password/,/^===== /p' "$RAW")
OP_MSG=""
if printf '%s\n' "$OP_SEC" | grep -q -e 'program: MISSING' -e 'Not installed'; then
  OP_MSG="1Password is MISSING or broken. Fix: runbook ~/ai/notes/fedora-atomic-auth-1password-runbook.md, section A9."
else
  OP_NEW=$(printf '%s\n' "$OP_SEC" | sed -n '/^update waiting:/,$p' | grep -m1 -F '1password-gui-linux')
  [ -n "$OP_NEW" ] && OP_MSG="1Password update waiting ($OP_NEW). In a terminal run: brew upgrade --cask 1password-gui-linux  (one sudo/YubiKey tap), then quit and reopen 1Password."
fi
if [ -n "$OP_MSG" ]; then
  {
    echo
    echo "## 1Password"
    echo
    echo "$OP_MSG"
    echo
    echo '```bash'
    echo 'brew upgrade --cask 1password-gui-linux'
    echo '```'
    echo
    echo "Details: ~/ai/notes/fedora-atomic-auth-1password-runbook.md (A8, A9)."
  } >> "$OUT"
  command -v notify-send >/dev/null && notify-send -a "Health check" "1Password needs attention" "$OP_MSG" 2>/dev/null || true
fi

# ---------- 3c. Needs you: fixed text built from the automations' own files (not left to the AI) ----------
# Lists only things that need the owner. Reads files and the sections run() already collected; runs no new commands.
NEEDS=""
need() { NEEDS="$NEEDS- $1"$'\n'; }
age_hours() {  # age in hours of a log line's leading ISO timestamp; 9999 if unreadable
  local t; t=$(date -d "$1" +%s 2>/dev/null) || { echo 9999; return; }
  echo $(( ($(date +%s) - t) / 3600 ))
}
# Nobody logged in: pCloud, the keyring and pop-ups wait for a login, so say that first.
if sed -n '/^===== Desktop login/,/^===== /p' "$RAW" | grep -q '^NOT LOGGED IN'; then
  need "**Log in on the desktop:** nobody is logged in to the desktop right now. pCloud (the Mac's logs), the GitHub login in the keyring (ai-config pull, PR check) and pop-ups wait for a login, so the items below may be knock-on effects."
fi
for f in "$OUT_DIR"/auto-deploy-*.status; do
  [ -e "$f" ] || continue
  host=$(basename "$f" .status); host=${host#auto-deploy-}
  while read -r line; do
    need "**Manual step on $host:** \`${line#DRIFT    }\`. Apply it with the README Install lines."
  done < <(grep '^DRIFT' "$f")
  grep -q '^result: \(FAIL\|ERROR\)' "$f" && need "**Auto-deploy problem on $host:** $(grep -m1 '^result:' "$f" | cut -c9-200). See \`$f\`."
done
for f in "$OUT_DIR"/auto-deploy-*.log "$OUT_DIR"/ai-config-pull-*.log "$OUT_DIR"/llm-wiki-backup-*.log "$OUT_DIR"/wintermute-vault-pull-*.log "$OUT_DIR"/restic-backup-*.log "$OUT_DIR"/clean-to-delete-*.log "$OUT_DIR"/setup-map-*.log "$OUT_DIR"/rex-health-*.log "$OUT_DIR"/stack-facts-*.log "$OUT_DIR"/notes-sync-*.log "$OUT_DIR"/mac-health-*.log; do
  [ -e "$f" ] || continue
  last=$(tail -n 1 "$f"); h=$(age_hours "${last%% *}")
  # Hourly jobs are stalled after 3 hours; the daily jobs (backup, cleanup, facts) after 26.
  # The Mac's health report runs at 02:50, two hours before this one, so 24 hours means: last night is missing.
  case "$(basename "$f")" in mac-health-*) max=23; every="daily" ;; restic-backup-*|clean-to-delete-*|stack-facts-*) max=26; every="daily" ;; *) max=3; every="hourly" ;; esac
  case "$last" in *" FAIL "*|*" WARN "*) need "**Failing:** $(basename "$f" .log): ${last#* }" ;; esac
  [ "$h" -gt "$max" ] && need "**Not running:** $(basename "$f" .log) last ran ${h}h ago (expected $every). Is the machine off, or the job stopped?"
done
for f in "$OUT_DIR"/claude-desktop-autoupdate-*.log; do
  [ -e "$f" ] || continue
  last=$(tail -n 1 "$f")
  case "$last" in *" FAIL "*|*" ROLLBACK "*) need "**Claude Desktop:** ${last#* } (runbook section 5)" ;; esac
done
# model-watch: start (bluefin/tests/model-watch.test.sh runs the lines up to "end")
for f in "$OUT_DIR"/model-watch-*.log; do
  [ -e "$f" ] || continue
  last=$(tail -n 1 "$f"); h=$(age_hours "${last%% *}")
  case "$last" in
    *" FAIL "*) need "**Model watch failed:** ${last#* FAIL }" ;;
    *" WARN "*) need "**A model in use needs attention:** ${last#* WARN }" ;;
    *" NEW "*)  need "**Model news, your decision:** ${last#* NEW }" ;;
  esac
  [ "$h" -gt 200 ] && need "**Not running:** model-watch last ran ${h}h ago (expected weekly)."
done
# model-watch: end
# hermes-phone: start (bluefin/tests/hermes-phone-check.test.sh runs the lines up to "end")
hp=$(sed -n '/^===== Hermes phone access/,/^===== [^H]/p' "$RAW" | grep -m1 -E '^(OK|OFF|FAIL) ')
case "$hp" in
  OK*|OFF*) ;;
  FAIL*) need "**Hermes on the phones:** ${hp#FAIL  }" ;;
  *) need "**Hermes on the phones:** the check did not finish. Run \`~/ai/sysadmin/health/hermes-phone-check.sh\` to see why." ;;
esac
# hermes-phone: end
# l4d2-watch: start (bluefin/tests/l4d2-watch.test.sh runs the lines up to "end")
# Quiet when it is not installed or switched off on purpose. The state "failed" is reported by
# "Failed user service" below. The service belongs to the desktop session, so it stops without a login.
l4=$(sed -n '/^===== Left 4 Dead 2 watchlist/,/^===== [^L]/p' "$RAW")
if grep -q '^UnitFileState=enabled' <<<"$l4" && ! grep -qE '^ActiveState=(active|failed)' <<<"$l4" \
  && ! grep -q '^NOT LOGGED IN' "$RAW"; then
  need "**Left 4 Dead 2 watchlist is not running:** you get no alerts in the game. Start it with \`systemctl --user restart l4d2-watch\`."
fi
# l4d2-watch: end
while read -r line; do
  need "**Review and merge:** ${line#PR: }"
done < <(sed -n '/^===== Open pull requests/,/^===== /p' "$RAW" | grep '^PR: ')
while read -r line; do
  need "**Failed user service:** \`$line\`. Check with \`systemctl --user status $line\`."
done < <(sed -n '/^===== Failed user units/,/^===== /p' "$RAW" | grep ' failed ' | grep -oE '[A-Za-z0-9@._-]+\.(service|timer|socket|mount)' | sort -u)
if [ -n "$NEEDS" ]; then
  COUNT=$(printf '%s' "$NEEDS" | grep -c '^- ')
  {
    echo
    echo "## Needs you ($COUNT)"
    echo
    echo "Everything else ran on its own. Only these need a person:"
    echo
    printf '%s' "$NEEDS"
  } >> "$OUT"
  command -v notify-send >/dev/null && notify-send -a "Health check" "$COUNT item(s) need you" "See today's health report: $OUT" 2>/dev/null || true
else
  { echo; echo "## Needs you (0)"; echo; echo "Nothing needs you: all automations ran and verified on their own."; } >> "$OUT"
fi

# ---------- 4. Desktop notification (harmless if no session) ----------
STATUS=$(grep -m1 -i 'status:' "$OUT" | sed 's/[*#]//g' | cut -c1-200)
command -v notify-send >/dev/null && notify-send -a "Health check" "Bluefin health $DATE" "${STATUS:-Report ready}" 2>/dev/null || true

exit 0
