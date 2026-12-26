#!/bin/bash
# mac-health-check.sh (Mac Mini) - nightly health report, without an AI model.
#
# READ-ONLY, with two exceptions: "brew update" refreshes Homebrew's package list, and on Sundays
# the rebuild kit in ~/ai/notes/mac-config is refreshed. It never uses sudo, installs or updates.
#
# Report: ~/ai/notes/health/mac-<date>.md: a table, what changed, and "Needs you".
# Log:    ~/ai/notes/health/mac-health-<host>.log, one line per run: OK, or WARN with what needs you.
#         The laptop's daily report reads it, and says so when a night is missing.
# Usage:  mac-health-check.sh [--dry-run] [--kit]   (--dry-run prints the report and saves nothing;
#         --kit refreshes the rebuild kit on any day)
# Run by: launchd com.oriel.mac-health, daily 02:50 (a run missed during sleep happens on wake).
# macOS system bash 3.2: no mapfile, no associative arrays.
set -u
export PATH="${MH_STUBS:+$MH_STUBS:}/usr/bin:/bin:/usr/sbin:/sbin:/usr/libexec/ApplicationFirewall:/opt/homebrew/bin:/usr/local/bin:$HOME/.local/bin"
export HOMEBREW_NO_AUTO_UPDATE=1 HOMEBREW_NO_ENV_HINTS=1 LC_ALL=en_US.UTF-8

DRY=0; KIT=0
for a in "$@"; do
  case "$a" in
    --dry-run) DRY=1 ;; --kit) KIT=1 ;;
    *) sed -n '2,16p' "$0"; exit 2 ;;
  esac
done
NOW=${MH_NOW:-$(date +%s)}            # the override is for tests only
TODAY=$(date -r "$NOW" +%Y-%m-%d)
HOST=$(hostname -s)
DIR="$HOME/ai/notes/health"
OUT="$DIR/mac-$TODAY.md"
LOG="$DIR/mac-health-$HOST.log"
CONFIG="$HOME/ai/notes/mac-config"
MIN_FREE_GB=25; MAX_USED=80; MIN_MEM=10; MAX_BREW=15
SECURITY_PKGS="openssl@3 ca-certificates gnupg 1password-cli"
DAILY_JOBS="restic-backup stack-facts clean-to-delete"
HOURLY_JOBS="auto-deploy ai-config-pull llm-wiki-backup wintermute-vault-pull setup-map rex-health notes-sync"

ROWS=""; NEEDS=""; NOTES=""
row()  { ROWS="$ROWS| $1 | $(printf '%s' "$2" | tr '|\n' '/ ') | $3 |"$'\n'; }
need() { NEEDS="$NEEDS- $1"$'\n'; }
note() { NOTES="$NOTES- $1"$'\n'; }
# limit SECONDS COMMAND...: stop a command that hangs (macOS has no "timeout").
limit() { perl -e 'alarm shift; exec @ARGV or exit 127' "$@" 2>/dev/null </dev/null; }
# on_off NAME OUTPUT GOOD_TEXT ADVICE: OK when OUTPUT contains GOOD_TEXT, else it needs you.
on_off() {
  case "$2" in
    *"$3"*) row "$1" "On" OK ;;
    "") row "$1" "Could not be read" Attention; need "**$1:** the check gave no answer." ;;
    *) row "$1" "$2" Attention; need "**$1 is not on.** $4" ;;
  esac
}

# ---------- system ----------
row "macOS" "$(sw_vers -productVersion) ($(sw_vers -buildVersion))" OK
row "Uptime and load" "$(uptime | sed -E 's/^.*up +//; s/, +[0-9]+ users?//; s/ +/ /g')" OK

# shellcheck disable=SC2046  # two numbers, split on purpose
set -- $(df -k /System/Volumes/Data | awk 'NR==2 {gsub("%","",$5); print int($4/1048576), $5}')
free=${1:-0}; used=${2:-100}
if [ "$free" -lt "$MIN_FREE_GB" ] || [ "$used" -gt "$MAX_USED" ]; then
  row "Disk" "$free GB free, $used% used" Attention
  need "**Disk is filling up:** $free GB free, $used% used. Look in System Settings, General, Storage."
else row "Disk" "$free GB free, $used% used" OK; fi

mem=$(memory_pressure 2>/dev/null | sed -nE 's/.*free percentage: ([0-9]+)%.*/\1/p')
if [ -n "$mem" ] && [ "$mem" -lt "$MIN_MEM" ]; then
  row "Memory" "$mem% free" Attention; need "**Memory is nearly full:** $mem% free. Restart the largest program in the table."
else row "Memory" "${mem:-unknown}% free" OK; fi
row "Swap" "$(sysctl -n vm.swapusage | sed -E 's/ +/ /g; s/\(encrypted\)//')" Info
row "Largest programs" "$(ps -axo rss=,comm= | awk '{r=$1; $1=""; n=split($0,p,"/"); s[p[n]]+=r} END {for (k in s) printf "%d\t%s\n", s[k]/1024, k}' | sort -rn | head -4 | awk -F'\t' '{printf "%s%s %d MB", (NR>1?", ":""), $2, $1}')" Info

smart=$(limit 30 diskutil info disk0 | sed -nE 's/.*SMART Status: *//p')
if [ "$smart" = Verified ]; then row "SSD" "Verified" OK
else row "SSD" "${smart:-unknown}" Attention; need "**The SSD reports \"${smart:-unknown}\", not Verified.** Check the last backup first."; fi

# ---------- security ----------
on_off "FileVault" "$(limit 20 fdesetup status)" "FileVault is On" "Turn it on in System Settings, Privacy & Security."
on_off "System Integrity Protection" "$(limit 20 csrutil status)" "enabled" "Ask Claude before you change this."
on_off "Firewall" "$(limit 20 socketfilterfw --getglobalstate)" "enabled" "Turn it on in System Settings, Network, Firewall."
on_off "Gatekeeper" "$(limit 20 spctl --status 2>&1)" "assessments enabled" "Ask Claude before you change this."

# ---------- updates ----------
su=$(perl -e 'alarm shift; exec @ARGV' 240 softwareupdate -l 2>&1 </dev/null)
labels=$(printf '%s\n' "$su" | sed -nE 's/^[[:space:]]*Title: ([^,]+),.*/\1/p' | tr '\n' ';' | sed 's/;$//; s/;/, /g')
if [ -n "$labels" ]; then row "macOS updates" "$labels" Attention; need "**macOS update ready:** $labels. Install it in System Settings, General, Software Update."
else case "$su" in
  *"No new software"*) row "macOS updates" "None" OK ;;
  *) row "macOS updates" "Could not be checked" Info ;;
esac; fi

if command -v brew >/dev/null; then
  limit 180 brew update --quiet >/dev/null || note "Homebrew's package list could not be refreshed."
  old=$(limit 120 brew outdated --quiet); n=$(printf '%s\n' "$old" | grep -c .)
  sec=""; for p in $SECURITY_PKGS; do printf '%s\n' "$old" | grep -qx "$p" && sec="$sec $p"; done
  if [ -n "$sec" ]; then row "Homebrew" "$n outdated, with security packages:$sec" Attention; need "**Update security packages:** \`brew upgrade$sec\`"
  elif [ "$n" -ge "$MAX_BREW" ]; then row "Homebrew" "$n outdated" Attention; need "**$n Homebrew packages are outdated:** \`brew upgrade\`"
  else row "Homebrew" "$n outdated" "$([ "$n" = 0 ] && echo OK || echo Info)"; fi
fi

# ---------- crashes ----------
since() { find "$1" -type f -mtime -1 2>/dev/null; }
panics=$(since /Library/Logs/DiagnosticReports | grep -c '\.panic$')
crashes=$(since "$HOME/Library/Logs/DiagnosticReports" | sed -nE 's#.*/([^/]+)[-_]20[0-9]{2}-.*\.(ips|crash)$#\1#p' | sort | uniq -c | awk '{printf "%s%s (%d)", (NR>1?", ":""), $2, $1}')
if [ "$panics" -gt 0 ]; then row "Crashes, 24 hours" "$panics kernel panic(s)" Attention; need "**The Mac had a kernel panic** (a crash of macOS itself). Ask Claude to read the report."
else row "Crashes, 24 hours" "${crashes:-None}" "$([ -z "$crashes" ] && echo OK || echo Info)"; fi

# ---------- services ----------
ts=$(limit 20 tailscale ip -4 | head -1)
if [ -n "$ts" ] && limit 20 tailscale status --peers=false >/dev/null; then row "Tailscale" "Connected" OK
else row "Tailscale" "Not connected" Attention; need "**Tailscale is not connected.** Open the Tailscale app on the Mac."; fi
ol=$(curl -s --max-time 8 "http://${ts:-127.0.0.1}:11434/api/version" | sed -nE 's/.*"version":"([^"]+)".*/\1/p')
if [ -n "$ol" ]; then row "Ollama" "Answers, v$ol" OK
else row "Ollama" "No answer" Attention; need "**Ollama does not answer** on the tailnet. Open the Ollama app, then check \`tailscale serve status\`."; fi
if pgrep -iq pcloud; then row "pCloud Drive" "Running" OK
else row "pCloud Drive" "Not running" Attention; need "**pCloud Drive is not running.** Open it, so that the notes sync."; fi

auth=$(limit 40 claude auth status); ver=$(limit 20 claude --version | awk '{print $1}')
case "$auth" in
  *'"loggedIn": true'*)
    end=$(printf '%s' "$auth" | sed -nE 's/.*"loginExpiresAt": *"([0-9]{4}-[0-9]{2}-[0-9]{2}).*/\1/p' | head -1)
    left=999; [ -n "$end" ] && left=$(( ($(date -j -f %Y-%m-%d "$end" +%s) - NOW) / 86400 ))
    if [ "$left" -le 5 ]; then row "Claude Code" "$ver, sign-in ends $end" Attention; need "**Claude Code on the Mac must sign in again before $end:** \`claude auth login\`"
    else row "Claude Code" "$ver, signed in${end:+ until $end}" OK; fi ;;
  *) if [ -n "${SSH_CONNECTION:-}" ]; then row "Claude Code" "${ver:-not found}, sign-in not checked (the keychain is closed over SSH)" Info
     else row "Claude Code" "${ver:-not found}, not signed in" Attention; need "**Claude Code on the Mac is not signed in:** \`claude auth login\`"; fi ;;
esac

# Printers can be switched off, so that is never an alarm.
p=""
while read -r _ _ q uri; do
  h=$(printf '%s' "$uri" | grep -oE '[0-9]+\.[0-9]+\.[0-9]+\.[0-9]+'); [ -n "$h" ] || continue
  if nc -z -G 3 "$h" 9100 >/dev/null 2>&1; then p="$p, ${q%:} ready"; else p="$p, ${q%:} off"; fi
done <<EOF
$(lpstat -v 2>/dev/null)
EOF
row "Printers" "${p#, }" Info

# ---------- GitHub ----------
# One read-only question: the state of the automatic checks on the newest commit of each repo.
# The answer becomes one line with the number of repos that have checks, then one line per failed repo.
# shellcheck disable=SC2016  # the $ belongs to jq
gh=$(limit 60 gh api graphql -f query='{viewer{repositories(first:100,ownerAffiliations:OWNER,isArchived:false,orderBy:{field:PUSHED_AT,direction:DESC}){nodes{nameWithOwner defaultBranchRef{target{... on Commit{statusCheckRollup{state}}}}}}}}' |
  jq -r 'if .errors then error("no answer") else . end | .data.viewer.repositories.nodes
    | map({n: .nameWithOwner, s: .defaultBranchRef.target.statusCheckRollup.state} | select(.s))
    | length, (.[] | select(.s == "FAILURE" or .s == "ERROR") | "\(.n) (https://github.com/\(.n)/actions)")' 2>/dev/null)
total=$(printf '%s\n' "$gh" | head -1); failed=$(printf '%s\n' "$gh" | sed 1d | awk '{printf "%s%s", (NR>1?", ":""), $0}')
if [ -n "$failed" ]; then row "GitHub checks" "Failed: $failed" Attention; need "**GitHub check failed:** the newest version of $failed. Open the link and look which step failed."
elif [ -n "$total" ]; then row "GitHub checks" "All $total repos with checks are fine" OK
elif [ -n "${SSH_CONNECTION:-}" ]; then row "GitHub checks" "Not checked (the keychain is closed over SSH)" Info
else row "GitHub checks" "Could not be read" Attention; need "**GitHub checks could not be read.** Check the network, then the sign-in: \`gh auth status\`"; fi

# ---------- this Mac's own jobs ----------
age_hours() {  # hours since the time at the start of a log line; 9999 if it cannot be read
  local t; t=$(date -j -f %Y-%m-%dT%H:%M:%S%z "$1" +%s 2>/dev/null) || { echo 9999; return; }
  echo $(( (NOW - t) / 3600 ))
}
good=0; bad=""
jobs_check() {  # jobs_check MAX_HOURS NAME...
  local max=$1 j last h; shift
  for j in "$@"; do
    last=$(tail -n 1 "$DIR/$j-$HOST.log" 2>/dev/null); h=$(age_hours "${last%% *}")
    case "$last" in
      "") bad="$bad, $j has no log" ;;
      *" FAIL "*) bad="$bad, $j failed" ;;
      *) if [ "$h" -gt "$max" ]; then bad="$bad, $j last ran ${h}h ago"; else good=$((good + 1)); fi ;;
    esac
  done
}
# shellcheck disable=SC2086  # the lists are split into words on purpose
{ jobs_check 26 $DAILY_JOBS; jobs_check 3 $HOURLY_JOBS; }
if [ -z "$bad" ]; then row "Jobs on this Mac" "All $good are fine" OK
else row "Jobs on this Mac" "$good fine${bad}" Attention; need "**A job on the Mac needs a look:** ${bad#, }. The logs are in \`~/ai/notes/health\`."; fi

# ---------- rebuild kit, Sundays ----------
kit() {
  local f name changed="" held=""
  mkdir -p "$CONFIG"
  limit 180 brew bundle dump --file="$CONFIG/Brewfile.new" --force && mv "$CONFIG/Brewfile.new" "$CONFIG/Brewfile"
  ls /Applications > "$CONFIG/applications.txt"
  limit 20 tailscale serve status > "$CONFIG/tailscale-serve.txt"
  for f in .zshrc .zprofile .gitconfig; do
    [ -f "$HOME/$f" ] || continue
    name=${f#.}
    # A line that gives a value to something named like a password: do not copy that file.
    if grep -nEi '(token|secret|passw(or)?d|api_?key)[a-z_]*[[:space:]]*=[[:space:]]*["'\'']?[A-Za-z0-9_/+.-]{8,}' "$HOME/$f" | grep -vqE '=[[:space:]]*["'\'']?\$'; then held="$held $f"; continue; fi
    cmp -s "$HOME/$f" "$CONFIG/$name" || { cp -p "$HOME/$f" "$CONFIG/$name"; changed="$changed $f"; }
  done
  if [ -n "$held" ]; then row "Rebuild kit" "Not copied:$held" Attention; need "**A settings file on the Mac seems to hold a password:**$held. It was not copied to the rebuild kit."
  else row "Rebuild kit" "Refreshed${changed:+, changed:$changed}" OK; fi
  [ -n "$(find "$CONFIG" -name '*.lsbackup' -mtime -90 2>/dev/null)" ] || note "Little Snitch: the last export is older than 90 days. Export it: Little Snitch, File, Create Backup, into \`~/ai/notes/mac-config\`."
}
if [ "$DRY" = 0 ] && { [ "$KIT" = 1 ] || [ "$(date -r "$NOW" +%u)" = 7 ]; }; then kit; fi
note "Time Machine is not set up. That is accepted: restic backs up the AI work each night."

# ---------- report ----------
prev=""
for f in "$DIR"/mac-20??-??-??.md; do [ -e "$f" ] && [ "$f" != "$OUT" ] && prev=$f; done
changes=""
if [ -n "$prev" ]; then
  # Rows whose status changed, plus the version rows whose text changed.
  changes=$(printf '%s' "$ROWS" | awk -F' *\\| *' -v prev="$prev" '
    BEGIN { while ((getline l < prev) > 0) { n = split(l, c, / *\| */); if (n > 4) { r[c[2]] = c[3]; s[c[2]] = c[4] } } }
    $2 in s && s[$2] != $4 { printf "- %s: %s is now %s (%s)\n", $2, s[$2], $4, $3; next }
    $2 in r && r[$2] != $3 && $2 ~ /^(macOS|Claude Code)$/ { printf "- %s: %s is now %s\n", $2, r[$2], $3 }')
fi
count=$(printf '%s' "$NEEDS" | grep -c '^- ')
report() {
  echo "# Mac Mini health - $TODAY"; echo
  if [ "$count" = 0 ]; then echo "Status: OK. Nothing needs you."; else echo "Status: Attention. $count item(s) need you."; fi
  echo; echo "Made by \`mac-health-check.sh\` on $(date -r "$NOW" '+%Y-%m-%d at %H:%M'). Read only."
  echo; echo "| Check | Result | Status |"; echo "|---|---|---|"; printf '%s' "$ROWS"
  if [ -n "$changes" ]; then echo; echo "## Changed since $(basename "$prev" .md | sed 's/^mac-//')"; echo; echo "$changes"; fi
  if [ -n "$NOTES" ]; then echo; echo "## Notes"; echo; printf '%s' "$NOTES"; fi
  echo; echo "## Needs you ($count)"; echo
  if [ "$count" = 0 ]; then echo "Nothing."; else printf '%s' "$NEEDS"; fi
}
if [ "$DRY" = 1 ]; then report; exit 0; fi
mkdir -p "$DIR"
report > "$OUT.tmp" && mv "$OUT.tmp" "$OUT" || { echo "could not write $OUT" >&2; exit 1; }
stamp=$(date -r "$NOW" +%Y-%m-%dT%H:%M:%S%z)
if [ "$count" = 0 ]; then echo "$stamp OK nothing needs you" >> "$LOG"; exit 0; fi
short=$(printf '%s' "$NEEDS" | sed -E 's/^- //; s/\*\*//g; s/`//g' | tr '\n' ' ' | cut -c1-400)
echo "$stamp WARN $count item(s) need you: $short" >> "$LOG"
osascript -e 'on run argv' -e 'display notification (item 1 of argv) with title "Mac health"' -e 'end run' "$short" >/dev/null 2>&1
exit 0
