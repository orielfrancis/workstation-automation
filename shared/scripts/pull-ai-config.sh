#!/bin/bash
# pull-ai-config.sh - keep the rule folders in ~/dev up to date, so agents never read old rules.
#
#   ~/dev/ai-config   the rules for every agent (every machine)
#   ~/dev/stack-map   the map data and its own rules (not on the Mac: setup-map-build.sh pulls it there)
#
# What it does in each folder:
#   on main        fast-forward to GitHub's main
#   on a branch    go back to main, only if the branch was pushed, is fully merged, has no
#                  uncommitted files and was not touched for an hour. Otherwise it stays as it is.
# It never commits, pushes, merges, deletes a branch or throws work away.
#
# Usage:   pull-ai-config.sh   (no arguments)
# Run by:  systemd user timer ai-config-pull.timer (laptops) or launchd com.oriel.ai-config-pull (Mac), hourly.
#          Those units are in the ai-config repo, folder automation/.
# Install: ~/.local/bin/pull-ai-config.sh, by auto-deploy (a copy, so a pull can't change what runs)
# Log:     ~/ai/notes/health/ai-config-pull-<host>.log, one line per run:
#            OK    both folders are fine, or a branch with open work was left alone
#            WARN  stack-map could not be updated, or a folder is stuck: 7 days old and behind main
#            FAIL  ai-config could not be updated
# Alerts:  a desktop notice on the second WARN or FAIL in a row, so a brief network drop stays quiet.
# Undo:    the previous version is ~/.local/bin/pull-ai-config.sh.prev
#
# Test overrides: PA_DEV, PA_LOG, PA_OS, PA_NOTIFY (command called with TITLE MESSAGE), PA_NOW.
# macOS runs this with its system bash 3.2.

set -u
export PATH="/opt/homebrew/bin:/home/linuxbrew/.linuxbrew/bin:/usr/local/bin:/usr/bin:/bin"
export GIT_TERMINAL_PROMPT=0 SSH_ASKPASS_REQUIRE=never

DEV="${PA_DEV:-$HOME/dev}"
OS="${PA_OS:-$(uname -s)}"
NOW="${PA_NOW:-$(date +%s)}"
HOST=$(hostname -s)
LOG="${PA_LOG:-$HOME/ai/notes/health/ai-config-pull-$HOST.log}"
STUCK_DAYS=7
mkdir -p "$(dirname "$LOG")"

notify() {
  if [ -n "${PA_NOTIFY:-}" ]; then "$PA_NOTIFY" "$1" "$2"
  elif command -v notify-send >/dev/null 2>&1; then
    notify-send -u critical "$1" "$2" 2>/dev/null || true
  elif command -v osascript >/dev/null 2>&1; then
    osascript -e 'on run argv' \
      -e 'display notification (item 2 of argv) with title (item 1 of argv)' \
      -e 'end run' "$1" "$2" >/dev/null 2>&1 || true
  fi
}

reason() {  # the first error line of git's output, short enough for the log
  local r
  r=$(printf '%s\n' "$1" | grep -m 1 -E '^(fatal|error):' || printf '%s\n' "$1" | head -n 1)
  printf '%s' "$r" | cut -c1-160
}

finished() {  # finished REPO BRANCH: true if the branch has nothing left to lose or to do
  # Pushed under its own name. A new branch without commits also looks "merged", but was never pushed.
  [ "$(git -C "$1" config "branch.$2.merge")" = "refs/heads/$2" ] || return 1
  git -C "$1" merge-base --is-ancestor HEAD origin/main || return 1
  [ -z "$(git --no-optional-locks -C "$1" status --porcelain 2>/dev/null)" ] || return 1
  # Somebody can be at work here: wait until HEAD and the index are an hour old.
  [ -z "$(find "$1/.git/HEAD" "$1/.git/index" -mmin -60 2>/dev/null)" ]
}

MSG=""
update() {  # update NAME: bring ~/dev/NAME up to date; sets MSG; returns 1 on a problem
  local r="$DEV/$1" branch out before after behind age moved=""
  if [ ! -d "$r/.git" ]; then MSG="$1: no clone at $r"; return 1; fi
  if ! branch=$(git -C "$r" symbolic-ref --short HEAD 2>/dev/null); then MSG="$1: not on a branch"; return 1; fi
  if ! out=$(git -C "$r" -c http.lowSpeedLimit=1000 -c http.lowSpeedTime=30 \
             fetch --quiet origin main:refs/remotes/origin/main 2>&1); then
    MSG="$1: git fetch: $(reason "$out")"; return 1
  fi

  if [ "$branch" != main ]; then
    if finished "$r" "$branch"; then
      if ! out=$(git -C "$r" switch --quiet main 2>&1); then MSG="$1: git switch: $(reason "$out")"; return 1; fi
      moved=" (left the merged branch $branch)"
    else
      behind=$(git -C "$r" rev-list --count HEAD..origin/main)
      age=$(( (NOW - $(git -C "$r" log -1 --format=%ct)) / 86400 ))
      MSG="$1 kept on branch $branch, $behind behind main"
      if [ "$behind" -gt 0 ] && [ "$age" -ge "$STUCK_DAYS" ]; then MSG="$MSG, last commit $age days ago"; return 1; fi
      return 0
    fi
  fi

  before=$(git -C "$r" rev-parse --short HEAD)
  if ! out=$(git -C "$r" merge --ff-only --quiet origin/main 2>&1); then
    MSG="$1: cannot fast-forward main: $(reason "$out")"; return 1
  fi
  after=$(git -C "$r" rev-parse --short HEAD)
  if [ "$(git -C "$r" rev-parse HEAD)" != "$(git -C "$r" rev-parse origin/main)" ]; then
    MSG="$1: main has commits that are not on GitHub"; return 1
  fi
  if [ "$before" = "$after" ]; then MSG="$1 unchanged $after$moved"; else MSG="$1 updated $before to $after$moved"; fi
}

status=OK
if update ai-config; then :
else case "$MSG" in *" kept on branch "*) status=WARN ;; *) status=FAIL ;; esac; fi
line="$MSG"

# On the Mac, setup-map-build.sh pulls stack-map. A laptop without the clone has nothing to update.
if [ "$OS" != Darwin ] && [ -d "$DEV/stack-map" ]; then
  update stack-map || { [ "$status" = FAIL ] || status=WARN; }
  line="$line; $MSG"
fi

printf '%s %s %s\n' "$(date +%Y-%m-%dT%H:%M:%S%z)" "$status" "$line" >> "$LOG"

if [ "$status" != OK ]; then
  # One notice for each run of problems: only when this is the second in a row.
  case "$(tail -n 3 "$LOG" | awk '{printf "%s ", ($2 == "OK" || $2 == "SKIPPED") ? "ok" : "bad"}')" in
    "bad bad bad ") ;;
    *"bad bad ") notify "Rules not up to date on $HOST" "$line. See $LOG" ;;
  esac
fi
[ "$status" != FAIL ]
