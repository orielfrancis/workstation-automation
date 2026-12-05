#!/bin/bash
# Tests for mac/scripts/rex-health.sh (macOS system bash 3.2).
#
# Each test runs the script against a fake rex command in a mktemp -d folder. The fake reads
# small files to decide how to answer: local.mode / bluefin.mode (up or down), local.ver /
# bluefin.ver (version), local.open / bluefin.open (allow_tailnet_members), local.ts (the
# Tailscale node state). Notices go to a file instead of the macOS notification centre.
#
# Run: bash mac/tests/rex-health.test.sh
# Prints PASS/FAIL per test; exits non-zero if any test failed.

set -u
HERE=$(cd "$(dirname "$0")" && pwd)
SCRIPT="$HERE/../scripts/rex-health.sh"
FAILED=0
T=""

setup() {
  T=$(mktemp -d)
  cat > "$T/rex" <<'EOF'
#!/bin/bash
# Fake rex: rex --autostart=false --timeout X [ -S HOST ] (server status | whoami) --json
D=$(dirname "$0")
who=local
while [ $# -gt 0 ]; do
  case "$1" in -S) who=$2; shift 2 ;; *) shift ;; esac
done
r() { cat "$D/$who.$1" 2>/dev/null || echo "$2"; }
if [ "$(r mode up)" != up ]; then echo "Error: dial tcp: connection refused" >&2; exit 1; fi
printf '{\n  "rex_version": "%s",\n  "tailscale": {\n    "state": "%s",\n    "allow_tailnet_members": %s,\n    "https": {\n      "state": "available"\n    }\n  }\n}\n' \
  "$(r ver 1.0.1)" "$(r ts running)" "$(r open false)"
EOF
  chmod +x "$T/rex"
  printf '#!/bin/bash\nprintf "%%s|%%s\\n" "$1" "$2" >> "%s/notices"\n' "$T" > "$T/notify.sh"
  chmod +x "$T/notify.sh"
  export RH_REX="$T/rex" RH_HOSTS=bluefin RH_LOG="$T/rex-health.log" RH_STATE="$T/state" \
    RH_NOTIFY="$T/notify.sh" RH_DOWN_HOURS=24
  export RH_NOW=1000000
}
set_() { printf '%s\n' "$2" > "$T/$1"; }
run() { /bin/bash "$SCRIPT" >/dev/null 2>&1; }
last_line() { tail -n 1 "$T/rex-health.log" 2>/dev/null; }
notices() { if [ -f "$T/notices" ]; then wc -l < "$T/notices" | tr -d ' '; else echo 0; fi; }

check() {  # check DESCRIPTION CONDITION...
  local what=$1; shift
  if ! "$@"; then echo "    assertion failed: $what (last line: $(last_line))" >&2; return 1; fi
}
has() { case "$1" in *"$2"*) return 0 ;; esac; return 1; }
eq() { [ "$1" = "$2" ]; }

test_all_up_ok_quiet() {
  run
  check "OK line" has "$(last_line)" " OK mac=1.0.1 bluefin=up(1.0.1)" &&
  check "no notice" eq "$(notices)" 0
}

test_first_run_no_update_notice() {
  run && run
  check "no notice on first sight of a version" eq "$(notices)" 0
}

test_update_notices_once() {
  run
  set_ local.ver 1.0.2; set_ bluefin.ver 1.0.2
  run
  check "OK line names the update" has "$(last_line)" "updated 1.0.1->1.0.2" &&
  check "one notice" eq "$(notices)" 1 &&
  check "notice is the update" has "$(cat "$T/notices")" "Rex updated"
  run
  check "still one notice next hour" eq "$(notices)" 1
}

test_local_down_fails_quiet_once() {
  set_ local.mode down
  run
  check "FAIL line" has "$(last_line)" " FAIL the Mac's Rex server is not answering" &&
  check "no notice on the first failure" eq "$(notices)" 0
  run
  check "notice on the second failure in a row" eq "$(notices)" 1
}

test_missing_rex_fails_loudly() {
  export RH_REX="$T/nope"
  run
  check "FAIL line" has "$(last_line)" " FAIL rex command not found" &&
  check "notice" eq "$(notices)" 1
}

test_laptop_asleep_is_ok() {
  set_ bluefin.mode down
  run
  RH_NOW=$((1000000 + 5 * 3600)) run
  check "OK line" has "$(last_line)" " OK mac=1.0.1 bluefin=down(5h)" &&
  check "no notice" eq "$(notices)" 0
}

test_laptop_down_a_day_warns_once() {
  set_ bluefin.mode down
  run
  RH_NOW=$((1000000 + 25 * 3600)) run
  check "WARN line" has "$(last_line)" " WARN bluefin has not answered for over 24h" &&
  check "one notice" eq "$(notices)" 1
  RH_NOW=$((1000000 + 26 * 3600)) run
  check "no second notice an hour later" eq "$(notices)" 1
}

test_laptop_back_resets_clock() {
  set_ bluefin.mode down
  run
  set_ bluefin.mode up
  RH_NOW=$((1000000 + 2 * 3600)) run
  set_ bluefin.mode down
  RH_NOW=$((1000000 + 30 * 3600)) run
  check "clock restarted: OK, not WARN" has "$(last_line)" " OK mac=1.0.1 bluefin=down(0h)"
}

test_version_mismatch_warns() {
  set_ bluefin.ver 1.0.0
  run
  check "WARN line" has "$(last_line)" " WARN bluefin runs Rex 1.0.0, the Mac runs 1.0.1" &&
  check "one notice" eq "$(notices)" 1
}

test_open_to_tailnet_warns() {
  set_ local.open true
  run
  check "WARN line" has "$(last_line)" "lets other tailnet members connect (allow_tailnet_members=true)"
}

test_tailscale_node_stopped_warns() {
  set_ local.ts stopped
  run
  check "WARN line" has "$(last_line)" "Rex Tailscale node is stopped, not running"
}

test_warn_clears_then_renotifies() {
  set_ bluefin.ver 1.0.0
  run
  set_ bluefin.ver 1.0.1
  run
  check "back to OK" has "$(last_line)" " OK "
  set_ bluefin.ver 1.0.0
  run
  check "a new occurrence notifies again" eq "$(notices)" 2
}

for t in $(declare -F | awk '{print $3}' | grep '^test_'); do
  setup
  if ( "$t" ); then echo "PASS $t"; else echo "FAIL $t"; FAILED=1; fi
done
exit "$FAILED"
