#!/bin/bash
# Tests for mac/scripts/mac-health-check.sh (macOS system bash 3.2). Run it on the Mac.
# Every command that asks the system something is a stand-in, and HOME is a temporary folder,
# so nothing on the Mac is read or changed. Run: bash mac/tests/mac-health-check.test.sh
set -u
HERE=$(cd "$(dirname "$0")" && pwd); SCRIPT="$HERE/../scripts/mac-health-check.sh"
FAILED=0; T=$(mktemp -d); trap 'rm -r "$T"' EXIT
HOST=$(hostname -s)
fake() { printf '#!/bin/bash\n%s\n' "$2" > "$T/bin/$1"; chmod +x "$T/bin/$1"; }
# github STATE1 STATE2: a stand-in for gh with GitHub's answer for two repos with checks and one without
github() {
  printf "echo '"
  printf '{"data":{"viewer":{"repositories":{"nodes":['
  printf '{"nameWithOwner":"me/%s","defaultBranchRef":{"target":{"statusCheckRollup":{"state":"%s"}}}},' notes "$1" tools "$2"
  printf '{"nameWithOwner":"me/plain","defaultBranchRef":{"target":{"statusCheckRollup":null}}},{"nameWithOwner":"me/empty","defaultBranchRef":null}'
  printf "]}}}}'"
}
fresh() {
  [ ! -d "$T/home" ] || rm -r "${T:?}/home"; [ ! -d "$T/bin" ] || rm -r "${T:?}/bin"
  mkdir -p "$T/bin" "$T/home/ai/notes/health" "$T/home/Library/Logs/DiagnosticReports"
  fake sw_vers 'case $1 in -productVersion) echo 27.3 ;; *) echo 26C62 ;; esac'
  fake uptime 'echo "12:00  up 2 days, 3:04, 3 users, load averages: 1.00 1.00 1.00"'
  fake df 'printf "Filesystem 1024-blocks Used Available Capacity\n/dev/x 239362496 100 52428800 60%%\n"'
  fake memory_pressure 'echo "System-wide memory free percentage: 45%"'
  fake sysctl 'echo "total = 2048.00M  used = 100.00M  free = 1948.00M  (encrypted)"'
  fake diskutil 'echo "   SMART Status:              Verified"'
  fake fdesetup 'echo "FileVault is On."'; fake csrutil 'echo "System Integrity Protection status: enabled."'
  fake socketfilterfw 'echo "Firewall is enabled. (State = 1)"'; fake spctl 'echo "assessments enabled"'
  fake softwareupdate 'echo "No new software available."'
  fake brew 'case $1 in outdated) printf "fzf\nx265\n" ;; bundle) for a; do case $a in --file=*) echo tap > "${a#--file=}" ;; esac; done ;; esac'
  fake tailscale 'case $1 in ip) echo 100.64.0.1 ;; esac'; fake curl 'echo "{\"version\":\"0.40.1\"}"'
  fake pgrep 'exit 0'; fake nc 'exit 0'; fake lpstat 'echo "device for Canon: lpd://192.0.2.5/"'
  fake claude 'case $1 in --version) echo "2.1.0 (Claude Code)" ;; *) echo "{"; echo "  \"loggedIn\": true,"; echo "  \"loginExpiresAt\": \"2027-03-01T00:00:00Z\""; echo "}" ;; esac'
  fake gh "$(github SUCCESS SUCCESS)"
  fake osascript 'echo "${@: -1}" >> "$HOME/notices"'
  NOW=$(date -j -f "%Y-%m-%d %H:%M:%S" "2026-12-16 02:50:00" +%s)   # a Wednesday
  local j
  for j in restic-backup stack-facts clean-to-delete auto-deploy ai-config-pull llm-wiki-backup wintermute-vault-pull setup-map rex-health notes-sync; do
    echo "$(date -r $((NOW - 1800)) +%Y-%m-%dT%H:%M:%S%z) OK fine" > "$T/home/ai/notes/health/$j-$HOST.log"
  done
}
run() { env -u SSH_CONNECTION HOME="$T/home" MH_STUBS="$T/bin" MH_NOW="$NOW" /bin/bash "$SCRIPT" "$@"; }
R="$T/home/ai/notes/health/mac-2026-12-16.md"; L="$T/home/ai/notes/health/mac-health-$HOST.log"
ok() { if eval "$2"; then echo "PASS $1"; else echo "FAIL $1"; FAILED=$((FAILED + 1)); sed 's/^/     /' "$R" 2>/dev/null | tail -8; fi; }
# bad NAME STAND-IN CODE TEXT: with this answer, TEXT must be in "Needs you" and the log must say WARN
bad() { fresh; fake "$2" "$3"; run; ok "$1" "sed -n '/^## Needs you/,\$p' '$R' | grep -q '$4' && grep -q ' WARN 1 item' '$L' && [ -s '$T/home/notices' ]"; }

fresh; run
ok "healthy Mac: OK, no notice" 'grep -q "^Status: OK" "$R" && grep -q " OK nothing" "$L" && [ ! -e "$T/home/notices" ] && ! grep -q Attention "$R"'
ok "no rebuild kit on a Wednesday" '[ ! -e "$T/home/ai/notes/mac-config" ]'
bad "disk nearly full" df 'printf "h\n/dev/x 1 1 10485760 96%%\n"' "Disk is filling up"
bad "SSD not healthy" diskutil 'echo "SMART Status: Failing"' "SSD reports"
bad "SSD gives no answer" diskutil 'exit 1' "SSD reports"
bad "firewall off" socketfilterfw 'echo "Firewall is disabled. (State = 0)"' "Firewall is not on"
bad "FileVault off" fdesetup 'echo "FileVault is Off."' "FileVault is not on"
bad "macOS update" softwareupdate 'printf "* Label: x\n\tTitle: macOS Golden Gate 27.4, Version: 27.4, Size: 1K\n"' "macOS Golden Gate 27.4"
bad "security package outdated" brew '[ "$1" = outdated ] && echo gnupg; exit 0' "brew upgrade gnupg"
bad "Ollama silent" curl 'exit 7' "Ollama does not answer"
bad "pCloud not running" pgrep 'exit 1' "pCloud Drive is not running"
bad "Claude signed out" claude 'echo "\"loggedIn\": false"' "is not signed in"
bad "Claude sign-in ends soon" claude 'echo "\"loggedIn\": true, \"loginExpiresAt\": \"2026-12-19T00:00:00Z\""' "before 2026-12-19"
bad "a failed GitHub check" gh "$(github FAILURE SUCCESS)" "GitHub check failed:.* me/notes (https://github.com/me/notes/actions)"
bad "two failed GitHub checks are one item" gh "$(github FAILURE ERROR)" "me/notes (.*), me/tools ("
bad "GitHub gives no answer" gh 'exit 1' "GitHub checks could not be read"
bad "GitHub answers with an error" gh 'echo "{\"errors\":[{\"message\":\"x\"}],\"data\":{\"viewer\":{\"repositories\":{\"nodes\":[]}}}}"' "GitHub checks could not be read"
fresh; run; ok "only repos with checks are counted" 'grep -q "| GitHub checks | All 2 repos with checks are fine | OK |" "$R"'
fresh; fake gh "$(github PENDING SUCCESS)"; run; ok "a GitHub check that still runs is no alarm" 'grep -q "| GitHub checks |" "$R" && grep -q "^Status: OK" "$R"'
fresh; fake gh 'exit 1'; SSH_CONNECTION=x HOME="$T/home" MH_STUBS="$T/bin" MH_NOW="$NOW" /bin/bash "$SCRIPT"
ok "over SSH, GitHub without an answer is no alarm" 'grep -q "| GitHub checks | Not checked" "$R" && grep -q "^Status: OK" "$R"'
fresh; fake nc 'exit 1'; run; ok "a printer that is off is no alarm" 'grep -q "Canon off" "$R" && grep -q "^Status: OK" "$R"'
fresh; echo "2026-12-16T02:00:00-0500 FAIL no network" > "$T/home/ai/notes/health/restic-backup-$HOST.log"; run
ok "a failed job" 'grep -q "restic-backup failed" "$R"'
fresh; echo "2026-12-10T02:00:00-0500 OK" > "$T/home/ai/notes/health/stack-facts-$HOST.log"; run
ok "a job that stopped" 'grep -q "stack-facts last ran 14" "$R"'
fresh; printf '| macOS | 27.2 (X) | OK |\n| Firewall | Off | Attention |\n' > "$T/home/ai/notes/health/mac-2026-12-15.md"; run
ok "changes since the last report" 'grep -q "macOS: 27.2 (X) is now 27.3" "$R" && grep -q "Firewall: Attention is now OK" "$R"'
fresh; run --dry-run > /dev/null; ok "dry run saves nothing" '[ ! -e "$R" ] && [ ! -e "$L" ]'
fresh; echo 'alias a=b' > "$T/home/.zshrc"; echo 'export API_TOKEN=abcdef1234567890' > "$T/home/.zprofile"; run --kit
ok "rebuild kit copies a clean file" '[ -s "$T/home/ai/notes/mac-config/zshrc" ] && [ -s "$T/home/ai/notes/mac-config/Brewfile" ]'
ok "rebuild kit refuses a file with a password" '[ ! -e "$T/home/ai/notes/mac-config/zprofile" ] && grep -q "Not copied: .zprofile" "$R" && ! grep -q abcdef "$R" "$L"'
echo; [ "$FAILED" = 0 ] && echo "All tests passed." || { echo "$FAILED test(s) failed."; exit 1; }
