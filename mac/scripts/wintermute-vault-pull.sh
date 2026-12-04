#!/bin/bash
# wintermute-vault-pull.sh - hourly read-only copy of the wintermute-lab vault (Mac Mini).
#
# wintermute-lab (the Nous-hosted Hermes agent) writes its notes to the private GitHub repo
# orielfrancis/wintermute-vault. This job pulls them into ~/obsidian/wintermute-vault, so Oriel
# can read them in Obsidian, and watches the agent from outside:
#   - FAIL if GitHub's history was rewritten (the copy refuses to follow and stays as it was),
#     if the Mac copy has local edits (it is read-only), or if the clone is missing.
#   - WARN if a pulled change looks like it contains a secret (a key, token or Craft
#     connection address), or if the agent has gone quiet (no commit for 8 days; it commits a
#     weekly summary every Sunday, so silence means something stopped).
#
# Usage:   wintermute-vault-pull.sh            (no arguments; launchd com.oriel.wintermute-vault-pull)
# Install: ~/ai/sysadmin/wintermute-vault/wintermute-vault-pull.sh (deployed by auto-deploy)
# Clone:   git@github-wintermute-ro:orielfrancis/wintermute-vault.git, a READ-ONLY deploy key
#          (~/.ssh/id_ed25519_wintermute_ro, Host alias in ~/.ssh/config). This job never pushes.
# Log:     ~/ai/notes/health/wintermute-vault-pull-<host>.log, one line per run; the Bluefin
#          health report lists WARN/FAIL lines and stalls (no run for 3 hours) under "Needs you".
# Alerts:  a notice on every FAIL except fetch errors, which notify on the second in a row (a
#          brief network drop stays quiet); on every secret WARN; once when the agent goes quiet.
# Test overrides: WV_DIR, WV_LOG, WV_QUIET_DAYS, WV_NOTIFY (command called with TITLE MESSAGE),
#          WV_NOW (epoch seconds). Tests: mac/tests/wintermute-vault-pull.test.sh
# Exit:    0 on OK and WARN, 1 on FAIL.
# macOS system bash 3.2: no mapfile, no associative arrays.

set -u
export PATH="/opt/homebrew/bin:/usr/local/bin:/usr/bin:/bin"
export GIT_TERMINAL_PROMPT=0

DIR="${WV_DIR:-$HOME/obsidian/wintermute-vault}"
LOG="${WV_LOG:-$HOME/ai/notes/health/wintermute-vault-pull-$(hostname -s).log}"
QUIET_DAYS="${WV_QUIET_DAYS:-8}"
NOW="${WV_NOW:-$(date +%s)}"
NOTIFY="${WV_NOTIFY:-notify_osascript}"
mkdir -p "$(dirname "$LOG")"

# Things that look like credentials (same list as llm-wiki-backup.sh), plus Craft MCP
# connection addresses, which the agent must never write into its notes.
SECRET_RE='(gh[pousr]_[A-Za-z0-9]{30,}|github_pat_[A-Za-z0-9_]{40,}|sk-ant-[A-Za-z0-9_-]{20,}|sk-[A-Za-z0-9]{32,}|AKIA[0-9A-Z]{16}|xox[abprs]-[A-Za-z0-9-]{10,}|-----BEGIN [A-Z ]*PRIVATE KEY-----|mcp\.craft\.do/[A-Za-z0-9/_-]+)'

log() { printf '%s %s\n' "$(date +%Y-%m-%dT%H:%M:%S%z)" "$1" >> "$LOG"; }
notify_osascript() {
  osascript -e 'on run argv' -e 'display notification (item 2 of argv) with title (item 1 of argv)' \
    -e 'end run' "$1" "$2" >/dev/null 2>&1 || true
}
notify() { "$NOTIFY" "$1" "$2" >/dev/null 2>&1 || true; }
fail() {  # fail REASON [quiet-once]
  log "FAIL $1"
  if [ "${2:-}" = "quiet-once" ]; then
    case "$(tail -n 2 "$LOG" | awk '{printf "%s ", $2}')" in
      "FAIL FAIL ") notify "wintermute-vault pull failed" "$1. See $LOG" ;;
    esac
  else
    notify "wintermute-vault pull failed" "$1. See $LOG"
  fi
  exit 1
}
g() { git -C "$DIR" "$@"; }

[ -d "$DIR/.git" ] || fail "$DIR is not cloned yet (see the wintermute-lab Phase 3 runbook)"
branch=$(g symbolic-ref --short HEAD 2>/dev/null) || fail "could not read the branch of $DIR"
[ "$branch" = "main" ] || fail "the Mac copy is on branch $branch, not main"
prev=$(tail -n 1 "$LOG" 2>/dev/null || true)

edited=$(g status --porcelain --untracked-files=no | cut -c4- | tr '\n' ' ' | sed 's/ $//')
[ -z "$edited" ] || fail "local changes in the read-only Mac copy: $edited - move the edit out of $DIR (git restore), the next run retries"

old=$(g rev-parse HEAD) || fail "could not read HEAD of $DIR"
if ! out=$(g -c http.lowSpeedLimit=1000 -c http.lowSpeedTime=60 fetch -q origin 2>&1); then
  fail "git fetch: $(printf '%s\n' "$out" | grep -m 1 -E '^(fatal|error|ERROR|remote):' | cut -c1-160)" quiet-once
fi
new=$(g rev-parse -q --verify origin/main) || fail "origin/main is missing after fetch"

if ! g merge-base --is-ancestor "$old" "$new"; then
  fail "history on GitHub was rewritten: local ${old:0:7} is not in origin/main ${new:0:7}; the Mac copy was not changed. Check the vault before doing anything (break-glass runbook)"
fi

pulled=0
if [ "$old" != "$new" ]; then
  out=$(g merge -q --ff-only "$new" 2>&1) || fail "git merge: $(printf '%s\n' "$out" | head -n 1 | cut -c1-160)"
  pulled=$(g rev-list --count "$old..$new")
fi
c=${new:0:7}

# Secret scan of the lines the pull added.
hits=""
if [ "$pulled" -gt 0 ]; then
  hits=$(g diff --name-only --diff-filter=AM -z "$old" "$new" | while IFS= read -r -d '' f; do
    if g diff -U0 "$old" "$new" -- "$f" | grep -E '^\+' | grep -v '^+++' | grep -qE "$SECRET_RE"; then
      printf '%s ' "$f"
    fi
  done)
  hits=${hits% }
fi
if [ -n "$hits" ]; then
  log "WARN possible secret in pulled change: $hits (at $c) - it is now in the vault's history; rotate it, then have the agent remove it (break-glass runbook)"
  notify "wintermute-vault: possible secret" "In $hits. See $LOG"
  exit 0
fi

# Quiet check: the agent commits at least a weekly summary every Sunday.
ct=$(g log -1 --format=%ct HEAD)
age=$(( NOW - ct ))
if [ "$age" -gt $(( QUIET_DAYS * 86400 )) ]; then
  days=$(( age / 86400 ))
  log "WARN wintermute-lab has gone quiet: newest commit $c is $days days old (limit $QUIET_DAYS)"
  case "$prev" in
    *" WARN wintermute-lab has gone quiet"*) ;;  # already told; the health report keeps listing it
    *) notify "wintermute-lab has gone quiet" "No vault commit for $days days. See $LOG" ;;
  esac
  exit 0
fi

if [ "$pulled" -gt 0 ]; then log "OK pulled $pulled commits, now at $c"
else log "OK unchanged $c"; fi
exit 0
