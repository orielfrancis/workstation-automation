#!/bin/bash
# llm-wiki-backup.sh - hourly versioned, off-site backup of the LLM Wiki (Mac Mini).
#
# Commits every change in ~/obsidian/llm-wiki and pushes it to its PRIVATE GitHub repo.
# This replaces the iCloud copy the wiki had while it lived in ~/Documents, and adds
# history: any earlier version of any page can be restored with git.
#
# Usage:
#   llm-wiki-backup.sh                 hourly run (launchd com.oriel.llm-wiki-backup)
#   llm-wiki-backup.sh --init URL      one-time: git init, .gitignore, first commit, set origin
#                                      (no network; the first push happens on the next hourly run)
# Install: ~/ai/sysadmin/llm-wiki/llm-wiki-backup.sh (deployed by auto-deploy)
# Log:     ~/ai/notes/health/llm-wiki-backup-<host>.log, one line per run; the Bluefin health
#          report lists failures and stalls (no run for 3 hours) under "Needs you".
# Alerts:  a notice when a possible secret blocks a commit (nothing is committed), and on the
#          second push failure in a row (a brief network drop stays quiet).
#
# Why launchd and not SSH: the repo is private, and the GitHub login lives in the macOS
# keychain, which only the logged-in session (launchd agent) can reach.
# macOS system bash 3.2: no mapfile, no associative arrays.

set -u
export PATH="/opt/homebrew/bin:/usr/local/bin:/usr/bin:/bin"
export GIT_TERMINAL_PROMPT=0

WIKI="$HOME/obsidian/llm-wiki"
HOST=$(hostname -s)
LOG="$HOME/ai/notes/health/llm-wiki-backup-$HOST.log"
mkdir -p "$(dirname "$LOG")"

# Things that look like credentials. A match blocks the commit; nothing is pushed.
SECRET_RE='(gh[pousr]_[A-Za-z0-9]{30,}|github_pat_[A-Za-z0-9_]{40,}|sk-ant-[A-Za-z0-9_-]{20,}|sk-[A-Za-z0-9]{32,}|AKIA[0-9A-Z]{16}|xox[abprs]-[A-Za-z0-9-]{10,}|-----BEGIN [A-Z ]*PRIVATE KEY-----)'

log() { printf '%s %s\n' "$(date +%Y-%m-%dT%H:%M:%S%z)" "$1" >> "$LOG"; }
notify() {
  osascript -e 'on run argv' -e 'display notification (item 2 of argv) with title (item 1 of argv)' \
    -e 'end run' "$1" "$2" >/dev/null 2>&1 || true
}
fail() {  # fail REASON [quiet-once]
  log "FAIL $1"
  if [ "${2:-}" = "quiet-once" ]; then
    case "$(tail -n 2 "$LOG" | awk '{printf "%s ", $2}')" in
      "FAIL FAIL ") notify "LLM Wiki backup failed" "$1. See $LOG" ;;
    esac
  else
    notify "LLM Wiki backup failed" "$1. See $LOG"
  fi
  exit 1
}

write_gitignore() {
  cat > "$WIKI/.gitignore" <<'EOF'
# Per-device Obsidian state and system files: not part of the wiki
.obsidian/workspace*.json
.obsidian/cache
.trash/
.DS_Store
EOF
}

scan_staged() {  # print staged files whose added lines look like secrets
  git -C "$WIKI" diff --cached --name-only --diff-filter=AM -z | while IFS= read -r -d '' f; do
    if git -C "$WIKI" diff --cached -U0 -- "$f" | grep -E '^\+' | grep -qE "$SECRET_RE"; then
      printf '%s\n' "$f"
    fi
  done
}

commit_staged() {  # commit what is staged, after the secret scan; prints the file count
  local hits n
  hits=$(scan_staged)
  if [ -n "$hits" ]; then
    git -C "$WIKI" reset -q
    fail "possible secret in: $(printf '%s' "$hits" | tr '\n' ' ' | sed 's/ $//') - nothing was committed; remove it, the next run retries"
  fi
  n=$(git -C "$WIKI" diff --cached --name-only | wc -l | tr -d ' ')
  git -C "$WIKI" commit -q -m "auto-backup $(date '+%Y-%m-%d %H:%M') ($n files)" || fail "git commit failed"
  echo "$n"
}

# ---------- one-time setup ----------
if [ "${1:-}" = "--init" ]; then
  url="${2:-}"
  [ -n "$url" ] || { echo "usage: $0 --init https://github.com/OWNER/REPO.git" >&2; exit 2; }
  [ -d "$WIKI" ] || { echo "No wiki at $WIKI (run llm-wiki-move.sh move first)." >&2; exit 1; }
  [ -e "$WIKI/.git" ] && { echo "$WIKI is already a git repo; nothing changed." >&2; exit 1; }
  git -C "$WIKI" init -q -b main || exit 1
  [ -f "$WIKI/.gitignore" ] || write_gitignore
  git -C "$WIKI" add -A || exit 1
  n=$(commit_staged) || exit 1
  git -C "$WIKI" remote add origin "$url" || exit 1
  log "OK init: first commit ($n files), origin set; first push on the next hourly run"
  echo "Initialized: first commit with $n files. Origin: $url"
  exit 0
fi

# ---------- hourly run ----------
[ -d "$WIKI/.git" ] || fail "$WIKI is not a git repo yet (run --init)"
branch=$(git -C "$WIKI" symbolic-ref --short HEAD 2>/dev/null) || fail "could not read the branch"
[ "$branch" = "main" ] || fail "wiki repo is on branch $branch, not main"

committed=0
git -C "$WIKI" add -A || fail "git add failed"
if ! git -C "$WIKI" diff --cached --quiet; then
  committed=$(commit_staged) || exit 1
fi

# Push when local main has commits that origin does not (or origin/main does not exist yet).
if git -C "$WIKI" rev-parse -q --verify origin/main >/dev/null; then
  ahead=$(git -C "$WIKI" rev-list --count origin/main..HEAD)
else
  ahead=1
fi
if [ "$ahead" -gt 0 ]; then
  if ! out=$(git -C "$WIKI" -c http.lowSpeedLimit=1000 -c http.lowSpeedTime=60 push -q -u origin main 2>&1); then
    fail "git push: $(printf '%s\n' "$out" | grep -m 1 -E '^(fatal|error|remote):' | cut -c1-160)" quiet-once
  fi
fi

c=$(git -C "$WIKI" rev-parse --short HEAD)
if [ "$committed" != "0" ]; then log "OK committed $committed files and pushed at $c"
elif [ "$ahead" -gt 0 ]; then log "OK pushed at $c"
else log "OK unchanged $c"; fi
exit 0
