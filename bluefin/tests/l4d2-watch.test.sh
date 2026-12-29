#!/usr/bin/env bash
# Tests the l4d2-watch lines of health-check.sh with made-up service states. It touches no service.
# Usage: bluefin/tests/l4d2-watch.test.sh
set -uo pipefail
H=$(readlink -f "$(dirname "$0")/../scripts/health-check.sh")
T=$(mktemp -d); trap 'rm -r "$T"' EXIT
bad=0
block=$(sed -n '/^# l4d2-watch: start/,/^# l4d2-watch: end/p' "$H")
[ -n "$block" ] || { echo "FAIL  markers not found in health-check.sh"; exit 1; }
# t NAME LOGIN LOAD ENABLED ACTIVE WANT: WANT is "need" or "quiet"
t() {
  local NEEDS="" RAW=$T/raw got=quiet
  need() { NEEDS="$NEEDS$1"; }
  printf '\n===== Desktop login =====\n%s\n\n===== Left 4 Dead 2 watchlist (l4d2-watch) =====\nNRestarts=0\nLoadState=%s\nActiveState=%s\nUnitFileState=%s\n\n===== Hermes phone access =====\nActiveState=active\n' \
    "$2" "$3" "$5" "$4" > "$RAW"
  eval "$block"
  [ -n "$NEEDS" ] && got=need
  if [ "$got" = "$6" ]; then echo "ok    $1"; else echo "FAIL  $1: $NEEDS"; bad=$((bad + 1)); fi
}
in="logged in: graphical session 2"; out="NOT LOGGED IN to the desktop"
t "running"                          "$in"  loaded    enabled  active     quiet
t "stopped"                          "$in"  loaded    enabled  inactive   need
t "restarting again and again"       "$in"  loaded    enabled  activating need
t "failed: reported by another line" "$in"  loaded    enabled  failed     quiet
t "nobody is logged in"              "$out" loaded    enabled  inactive   quiet
t "switched off on purpose"          "$in"  loaded    disabled inactive   quiet
t "not installed"                    "$in"  not-found ""       inactive   quiet
[ "$bad" = 0 ] && echo "All tests passed." || { echo "$bad test(s) failed."; exit 1; }
