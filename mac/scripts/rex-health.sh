#!/bin/bash
# rex-health.sh - hourly read-only health check of the Rex terminal servers (Mac Mini).
#
# Rex (rex.superlogical.com) runs a terminal server on each machine; the Rex app on the Mac
# reaches the laptop's server over the tailnet. This job only asks questions; it never starts,
# stops or changes a server (--autostart=false):
#   - FAIL if the rex command is missing, or the Mac's own Rex server does not answer (a
#     notice on the second failure in a row, so a restart during a Rex update stays quiet).
#   - WARN if the Mac's Rex Tailscale node is not running, if a server lets other tailnet
#     members connect (allow_tailnet_members is not false), if a remote host runs a different
#     Rex version, or if a remote host has not answered for RH_DOWN_HOURS (default 24; a laptop
#     that is asleep is normal, so a shorter gap is logged on the OK line only). A notice when
#     the WARN text changes, not every hour.
#   - A notice when Rex updates itself (the version changed since the last run).
#
# Usage:   rex-health.sh            (no arguments; launchd com.oriel.rex-health, hourly)
# Install: ~/ai/sysadmin/rex-health/rex-health.sh (deployed by auto-deploy)
# Log:     ~/ai/notes/health/rex-health-<host>.log, one line per run; the Bluefin health
#          report lists WARN/FAIL lines and stalls (no run for 3 hours) under "Needs you".
# State:   ~/ai/sysadmin/rex-health/state (last version, when each host stopped answering,
#          last WARN text). Safe to delete; the next run starts fresh.
# Test overrides: RH_REX (rex command), RH_HOSTS (space-separated Rex host labels, default
#          "bluefin"), RH_LOG, RH_STATE, RH_DOWN_HOURS, RH_NOW (epoch seconds), RH_TIMEOUT,
#          RH_NOTIFY (command called with TITLE MESSAGE). Tests: mac/tests/rex-health.test.sh
# Exit:    0 on OK and WARN, 1 on FAIL.
# macOS system bash 3.2: no mapfile, no associative arrays.

set -u
export PATH="/opt/homebrew/bin:/usr/local/bin:/usr/bin:/bin"

REX="${RH_REX:-$HOME/Library/Application Support/com.superlogical.rex/RexServer/Versions/Current/Rex Server.app/Contents/MacOS/rex}"
HOSTS="${RH_HOSTS:-bluefin}"
LOG="${RH_LOG:-$HOME/ai/notes/health/rex-health-$(hostname -s).log}"
STATE="${RH_STATE:-$HOME/ai/sysadmin/rex-health/state}"
DOWN_HOURS="${RH_DOWN_HOURS:-24}"
NOW="${RH_NOW:-$(date +%s)}"
TIMEOUT="${RH_TIMEOUT:-15s}"
NOTIFY="${RH_NOTIFY:-notify_osascript}"
mkdir -p "$(dirname "$LOG")" "$STATE"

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
      "FAIL FAIL ") notify "Rex health check failed" "$1. See $LOG" ;;
    esac
  else
    notify "Rex health check failed" "$1. See $LOG"
  fi
  exit 1
}
rex() { "$REX" --autostart=false --timeout "$TIMEOUT" "$@"; }
# field NAME JSON: the first value of "NAME" in rex's pretty-printed JSON (string, number or bool).
field() {
  printf '%s\n' "$2" | sed -n "s/^ *\"$1\": *\"\{0,1\}\([^\",]*\)\"\{0,1\},\{0,1\} *$/\1/p" | head -n 1
}
first_line() { printf '%s\n' "$1" | grep -v '^ *$' | head -n 1 | cut -c1-160; }

WARNS=""
warn() { WARNS="${WARNS:+$WARNS; }$1"; }

[ -x "$REX" ] || fail "rex command not found at $REX (is Rex installed?)"

if ! out=$(rex server status --json 2>&1); then
  fail "the Mac's Rex server is not answering: $(first_line "$out")" quiet-once
fi
ver=$(field rex_version "$out")
ts=$(field state "$out")          # first "state" is the server's Tailscale node
open=$(field allow_tailnet_members "$out")
[ -n "$ver" ] || fail "could not read the Mac's Rex version from 'rex server status'"
[ "$ts" = "running" ] || warn "the Mac's Rex Tailscale node is ${ts:-not set up}, not running"
[ "$open" = "false" ] || warn "the Mac's Rex server lets other tailnet members connect (allow_tailnet_members=${open:-?})"

extra=""
prev_ver=$(cat "$STATE/version" 2>/dev/null || true)
if [ "$ver" != "$prev_ver" ]; then
  if [ -n "$prev_ver" ]; then
    extra=" updated $prev_ver->$ver"
    notify "Rex updated" "The Mac's Rex server went from $prev_ver to $ver"
  fi
  printf '%s\n' "$ver" > "$STATE/version"
fi

hosts_out=""
for h in $HOSTS; do
  if rout=$(rex -S "$h" whoami --json 2>&1); then
    : > "$STATE/down-$h"   # empty = answering (the repo never uses rm)
    rver=$(field rex_version "$rout")
    ropen=$(field allow_tailnet_members "$rout")
    hosts_out="$hosts_out $h=up(${rver:-?})"
    [ "$rver" = "$ver" ] || warn "$h runs Rex ${rver:-?}, the Mac runs $ver"
    [ "$ropen" = "false" ] || warn "$h's Rex server lets other tailnet members connect (allow_tailnet_members=${ropen:-?})"
  else
    [ -s "$STATE/down-$h" ] || printf '%s\n' "$NOW" > "$STATE/down-$h"
    since=$(cat "$STATE/down-$h")
    hours=$(( (NOW - since) / 3600 ))
    hosts_out="$hosts_out $h=down(${hours}h)"
    if [ "$hours" -ge "$DOWN_HOURS" ]; then
      warn "$h has not answered for over ${DOWN_HOURS}h: $(first_line "$rout")"
    fi
  fi
done

summary="mac=$ver$hosts_out$extra"
if [ -n "$WARNS" ]; then
  log "WARN $WARNS ; $summary"
  # Tell once per distinct problem, not every hour; the health report keeps listing it.
  if [ "$WARNS" != "$(cat "$STATE/last-warn" 2>/dev/null || true)" ]; then
    notify "Rex needs a look" "$WARNS. See $LOG"
    printf '%s\n' "$WARNS" > "$STATE/last-warn"
  fi
  exit 0
fi
: > "$STATE/last-warn"
log "OK $summary"
exit 0
