#!/bin/bash
# Tests for mac/scripts/firewall-map-build.py. They run on the Mac and on Linux.
# Each test gets its own mktemp -d folder with a made-up plan. No real door is tried.
# Needs yq and python3. Run: bash mac/tests/firewall-map-build.test.sh
# Prints PASS/FAIL per test; exits non-zero if any test failed.
# shellcheck disable=SC2329,SC2120  # the tests are called by name; run takes optional arguments
set -u
HERE=$(cd "$(dirname "$0")" && pwd)
PY=/usr/bin/python3
FAILED=0; T=""; RC=0

setup() {
  T=$(mktemp -d)
  cat > "$T/plan.yaml" <<'Y'
page: {title: Firewall Map, reviewed: "2030-01-01", start: things}
places:
  - {id: home, name: Home, sub: 192.0.2.x, color: teal}
  - {id: things, name: Things, sub: 198.51.100.x, color: rust}
  - {id: outside, name: Outside, sub: The rest, color: slate}
flows:
  home: {things: {state: "yes", why: Control}, outside: {state: "yes", why: No limits}}
  things: {home: {state: "no", why: Not allowed}, outside: {state: "yes", why: Apps}}
  outside: {home: {state: "no", why: No door}, things: {state: unknown, why: Not checked}}
devices:
  - {id: box, name: The Box, guard: A firewall, in: [{what: Files, state: part, from: Home}], out: Everything, check: look, change: by hand, note: a-runbook}
ssh:
  - {from: A, to: B, command: ssh b, key: YubiKey in A, spare: None, touch: Each time, password: "no"}
doors:
  - {device: box, label: Files answer, host: 192.0.2.9, port: 445, want: open}
  - {device: box, label: Old service is closed, host: 192.0.2.9, port: 873, want: closed}
  - {device: box, label: SSH refuses passwords, host: 192.0.2.9, port: 22, test: ssh-keys, want: keys}
changes:
  - {date: "2030-01-01", what: A change, where: Box, undo: Undo it, note: a-runbook}
open: [One open point]
Y
  printf '%s\n' 'port 445 open' 'port 873 closed' 'ssh-keys 22 keys' > "$T/answers"
  printf '#!/bin/sh\ngrep "^$1 $3 " "%s/answers" | cut -d" " -f3\n' "$T" > "$T/probe.sh"
  printf '#!/bin/sh\necho "$1|$2" >> "%s/notices"\n' "$T" > "$T/notify.sh"; chmod +x "$T/probe.sh" "$T/notify.sh"
  export FM_INVENTORY="$T/plan.yaml" FM_SITE="$T/site" FM_STATE="$T/state" FM_NOW=1893456000 FM_PROBE_CMD="$T/probe.sh" \
    FM_TEMPLATE="$HERE/../setup-map/firewall-template.html" FM_FONTS="$HERE/../setup-map/system-template.html" SM_NOTIFY="$T/notify.sh"
}
run() { PYTHONDONTWRITEBYTECODE=1 "$PY" -I "$HERE/../scripts/firewall-map-build.py" "$@" > "$T/out" 2>"$T/err"; RC=$?; }
out() { cat "$T/out"; }
page() { cat "$T/site/index.html" 2>/dev/null; }
notices() { if [ -f "$T/notices" ]; then wc -l < "$T/notices" | tr -d ' '; else echo 0; fi; }
edit() { sed "$1" "$T/$2" > "$T/edit.tmp" && cat "$T/edit.tmp" > "$T/$2"; }
check() { local what=$1; shift; if ! "$@"; then echo "    assertion failed: $what (output: $(out))" >&2; return 1; fi; }
has() { case "$1" in *"$2"*) return 0 ;; esac; return 1; }
hasnt() { ! has "$1" "$2"; }
eq() { [ "$1" = "$2" ]; }

test_builds_page() {
  run
  check "line" eq "$(out) $RC" "firewall rebuilt doors=3/3 0" && check "device" has "$(page)" "The Box" &&
  check "fonts" has "$(page)" "fonts:start" && check "filled in" hasnt "$(page)" "{{" && check "quiet" eq "$(notices)" 0
}
test_opened_door_warns_once() {
  edit 's/873 closed/873 open/' answers; run
  check "warn" eq "$(out) $RC" "firewall rebuilt doors=2/3 3" && check "shown" has "$(page)" "Not as planned" &&
  check "notice" eq "$(notices)" 1 && { run; check "no second notice" eq "$(notices)" 1; }
}
test_password_login_is_wrong() {
  edit 's/22 keys/22 password/' answers; run; check "warn" eq "$RC" 3 && check "shown" has "$(page)" "Offers a password"
}
test_sleeping_device_is_silent() {
  printf '%s\n' 'port 445 closed' 'port 873 closed' > "$T/answers"; run
  check "line" eq "$(out) $RC" "firewall rebuilt doors=0/0 ; silent=3 0" && check "quiet" eq "$(notices)" 0
}
test_hostile_text_is_escaped() {
  edit 's#why: Apps#why: "</script><b>x"#; s#name: The Box#name: "<i>Box"#' plan.yaml; run
  check "built" eq "$RC" 0 && check "script" hasnt "$(page)" "</script><b>x" && check "name" hasnt "$(page)" "<i>Box"
}
test_bad_plan_keeps_old_page() {
  run; cp "$T/site/index.html" "$T/first"; edit 's/state: unknown/state: maybe/' plan.yaml; run
  check "fail" eq "$(out) $RC" "firewall FAIL invalid plan: flow outside to things: unknown state maybe (old page kept) 1" &&
  check "old page" cmp -s "$T/first" "$T/site/index.html" && { run; check "one notice" eq "$(notices)" 1; }
}
test_missing_path_is_named() {
  edit 's/, outside: {state: "yes", why: Apps}//' plan.yaml; run
  check "named" has "$(out)" "flows from things must name each other place once"
}
test_unquoted_no_is_refused() {
  edit 's/home: {state: "no", why: Not allowed}/home: {state: false, why: Not allowed}/' plan.yaml; run; check "named" has "$(out)" "put yes, no and dates in quotes"
}
test_bad_host_is_refused() { edit 's/host: 192.0.2.9, port: 445/host: "-x", port: 445/' plan.yaml; run; check "named" has "$(out)" "bad host or port"; }
test_off_without_plan_and_prev_kept() {
  run; run; check "prev" test -s "$T/site/index.prev.html" || return 1
  mv "$T/plan.yaml" "$T/p2"; run; check "off" eq "$(out) $RC" "firewall off (no plan) 0"
}

TESTS="test_builds_page test_opened_door_warns_once test_password_login_is_wrong test_sleeping_device_is_silent
test_hostile_text_is_escaped test_bad_plan_keeps_old_page test_missing_path_is_named test_unquoted_no_is_refused
test_bad_host_is_refused test_off_without_plan_and_prev_kept"
for t in $TESTS; do
  setup
  if ( "$t" ); then echo "PASS $t"; else echo "FAIL $t"; cat "$T/err" >&2; FAILED=$((FAILED + 1)); fi
done
# The temp folders stay in the system's temp folder (no rm, per AGENTS.md).
[ "$FAILED" -eq 0 ] || { echo "$FAILED test(s) failed"; exit 1; }
echo "all tests passed"
