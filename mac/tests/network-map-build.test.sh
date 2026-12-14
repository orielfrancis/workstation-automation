#!/bin/bash
# Tests for mac/scripts/network-map-build.py. They run on the Mac and on Linux.
#
# Each test gets its own mktemp -d folder with the made-up plan, a made-up router report and a
# made-up Tailscale status. No router, tailnet or web site is asked. Notices go to a file.
# Needs yq and python3.
#
# Run: bash mac/tests/network-map-build.test.sh
# Prints PASS/FAIL per test; exits non-zero if any test failed.

set -u
HERE=$(cd "$(dirname "$0")" && pwd)
SCRIPT="$HERE/../scripts/network-map-build.py"
PY=/usr/bin/python3
FAILED=0; T=""; RC=0

setup() {
  T=$(mktemp -d)
  cp "$HERE/fixtures/network-map.sample.yaml" "$T/plan.yaml"
  printf '%s\n' 'v 1' 'fact firmware 1.2.3' 'fact vendor-cloud off' 'fact port-7 1000' 'ssid wifi-main' 'ssid wifi-things' \
    'seen br-lan 192.0.2.10 02:00:00:00:00:01' 'seen br-things 198.51.100.5 00:00:5e:00:53:02' \
    'seen eth0 203.0.113.9 00:00:5e:00:53:99' 'lease 192.0.2.10 02:00:00:00:00:01 laptop' 'end' > "$T/report"
  cat > "$T/tailnet" <<'J'
{"Self": {"DNSName": "laptop-one.example.ts.net.", "OS": "linux", "TailscaleIPs": ["100.64.0.1"], "Online": true},
 "Peer": {"a": {"DNSName": "router-one.example.ts.net.", "OS": "linux", "TailscaleIPs": ["100.64.0.2"], "Online": true, "ExitNodeOption": true, "PrimaryRoutes": ["192.0.2.0/24"]},
          "b": {"DNSName": "xx-city-001.mullvad.ts.net.", "OS": "", "TailscaleIPs": ["100.64.0.9"], "Online": true}}}
J
  echo '1.2.3 a.bin' > "$T/firmware"
  local n
  for n in report tailnet firmware; do
    printf '#!/bin/sh\n[ -f "%s/%s" ] || exit 1\necho x >> "%s/%s.runs"\ncat "%s/%s"\n' "$T" "$n" "$T" "$n" "$T" "$n" > "$T/$n.sh"
    chmod +x "$T/$n.sh"
  done
  printf '#!/bin/sh\necho "$1|$2" >> "%s/notices"\n' "$T" > "$T/notify.sh"; chmod +x "$T/notify.sh"
  export NM_INVENTORY="$T/plan.yaml" NM_SITE="$T/site" NM_STATE="$T/state" NM_KEY="$T/no-key" NM_NOW=1767225600 \
    NM_TEMPLATE="$HERE/../setup-map/network-template.html" NM_FONTS="$HERE/../setup-map/system-template.html" \
    NM_REPORT_CMD="$T/report.sh" NM_TAILNET_CMD="$T/tailnet.sh" NM_FIRMWARE_CMD="$T/firmware.sh" SM_NOTIFY="$T/notify.sh"
}
run() { PYTHONDONTWRITEBYTECODE=1 "$PY" -I "$SCRIPT" "$@" > "$T/out" 2>"$T/err"; RC=$?; }
out() { cat "$T/out"; }
page() { cat "$T/site/index.html" 2>/dev/null; }
notices() { if [ -f "$T/notices" ]; then wc -l < "$T/notices" | tr -d ' '; else echo 0; fi; }
edit() { sed "$1" "$T/$2" > "$T/edit.tmp" && cat "$T/edit.tmp" > "$T/$2"; }   # edit SED-SCRIPT FILE
check() { local what=$1; shift; if ! "$@"; then echo "    assertion failed: $what (output: $(out))" >&2; return 1; fi; }
has() { case "$1" in *"$2"*) return 0 ;; esac; return 1; }
hasnt() { ! has "$1" "$2"; }
eq() { [ "$1" = "$2" ]; }

test_builds_page() {
  run
  check "rc 0" eq "$RC" 0 && check "line" eq "$(out)" "network rebuilt look=1 router=5/5" &&
  check "device" has "$(page)" "<b>Laptop</b>" && check "network" has "$(page)" 'id="things"' &&
  check "fonts" has "$(page)" "fonts:start" && check "filled in" hasnt "$(page)" "{{" &&
  check "mullvad exits left out" hasnt "$(page)" "xx-city" && check "quiet" eq "$(notices)" 0
}
test_wrong_network_is_flagged() {
  edit 's/br-things 198.51.100.5/eth0 203.0.113.5/' report; run
  check "flag" has "$(page)" "<b>Lamp is on the House network</b>" && check "where" has "$(page)" "belongs on the Things network"
}
test_second_address_counts() {   # on cable and Wi-Fi at once, in place if one address is
  edit 's/^end$/seen eth0 203.0.113.7 02:00:00:00:00:11/' report; echo end >> "$T/report"; run
  check "not flagged" hasnt "$(page)" "Laptop is on" && check "no extra device" has "$(out)" "look=1 "
}
test_missing_device_needs_two_readings() {
  edit '/00:53:02/d' report; run
  check "quiet once" hasnt "$(page)" "Lamp was not seen" && { run; check "flag" has "$(page)" "Lamp was not seen"; } &&
  check "optional device is not flagged" hasnt "$(page)" "Printer was not seen"
}
test_new_device_on_own_network() {
  edit 's/^end$/seen br-things 198.51.100.77 00:00:5e:00:53:77/' report; echo end >> "$T/report"; run
  check "flag" has "$(page)" "New device on the Things network: Sample Maker device"
}
test_router_check_fails() {
  edit 's/vendor-cloud off/vendor-cloud on/' report; run
  check "WARN" eq "$RC" 3 && check "count" has "$(out)" "router=4/5" && check "says why" has "$(page)" "Expected off, the router says on" &&
  check "notice" eq "$(notices)" 1 && { run; check "one notice only" eq "$(notices)" 1; }
}
test_slow_cable_and_lost_wifi() {
  edit 's/port-7 1000/port-7 100/; /ssid wifi-things/d' report; run
  check "two fail" has "$(out)" "router=3/5"
}
test_newer_firmware() {
  echo '1.2.10 b.bin' >> "$T/firmware"; run
  check "flag" has "$(page)" "Newer firmware: 1.2.10" && { run; check "asked once a day" eq "$(wc -l < "$T/firmware.runs" | tr -d ' ')" 1; }
}
test_firmware_list_down_is_quiet() { mv "$T/firmware" "$T/gone"; run; check "rc 0" eq "$RC" 0; }
test_router_silent_uses_last_reading() {
  run; mv "$T/report" "$T/gone"; run
  check "WARN" eq "$RC" 3 && check "says so" has "$(out)" "router reading is old" && check "on the page" has "$(page)" "The router did not answer" &&
  check "devices kept" has "$(page)" "<b>Laptop</b>" && check "quiet once" eq "$(notices)" 0 &&
  { run; check "notice the second time" eq "$(notices)" 1; } && { run; check "then quiet" eq "$(notices)" 1; }
}
test_router_silent_does_not_count_as_missed() {
  edit '/00:53:02/d' report; run; mv "$T/report" "$T/gone"; run; run
  check "not flagged" hasnt "$(page)" "Lamp was not seen"
}
test_cut_report_is_refused() {
  run; edit '/^end$/d' report; run
  check "old reading" has "$(out)" "router reading is old"
}
test_first_run_without_router_fails() {
  mv "$T/report" "$T/gone"; run
  check "FAIL" eq "$RC" 1 && check "why" has "$(out)" "no earlier one" && check "notice" eq "$(notices)" 1 && { run; check "not repeated" eq "$(notices)" 1; }
}
test_tailscale_silent() { mv "$T/tailnet" "$T/gone"; run; check "WARN" eq "$RC" 3 && check "page built" has "$(page)" "Tailscale did not answer"; }
test_hostile_text_is_escaped() {
  edit 's/^end$/ssid <script>alert(1)<\/script>/; s/Lamp,/"<img src=x>",/' report; echo end >> "$T/report"
  edit 's/name: Lamp/name: "<img src=x onerror=alert(1)>"/' plan.yaml
  printf '{"Self": {"DNSName": "<b>x</b>.ts.net.", "OS": "<i>", "TailscaleIPs": ["1"], "Online": true}}' > "$T/tailnet"; run
  check "plan text" hasnt "$(page)" "<img" && check "tailnet text" hasnt "$(page)" "<b>x</b>" && check "shown as text" has "$(page)" "&lt;img"
}
test_bad_plan_keeps_old_page() {
  run; cp "$T/site/index.html" "$T/good"
  edit 's/net: things, macs/net: nowhere, macs/' plan.yaml; run
  check "FAIL" eq "$RC" 1 && check "names it" has "$(out)" "device Lamp: unknown network nowhere" && check "old page" cmp -s "$T/good" "$T/site/index.html"
}
test_plan_mistakes_are_named() {
  local s want
  while IFS='|' read -r s want; do
    cp "$HERE/fixtures/network-map.sample.yaml" "$T/plan.yaml"; edit "$s" plan.yaml; run --check
    check "$want" has "$(out)" "$want" || return 1
  done <<'L'
s/want: "off"/want: off!/;s/off!/5/|must be text
s/00:53:02/00:53:0Z/|bad address
s/"02:00:00:00:00:11"/"00:00:5e:00:53:02"/|is on two devices
s/00:53:99": Prob/00:53:02": Prob/|is already the device Lamp
s/color: rust/color: pink/|color must be one of
s/, upstream: true, purpose/, purpose/|exactly one network
s/\[Main, "yes", "yes"\]/[Main, "yes"]/|as many cells
s/^devices:/devices: [/|yaml
L
}
test_off_before_setup() {
  mv "$T/plan.yaml" "$T/p2"; run; check "no plan" eq "$(out) $RC" "network off (no plan) 0" || return 1
  mv "$T/p2" "$T/plan.yaml"; unset NM_REPORT_CMD; run
  check "no key" eq "$(out) $RC" "network off (no router key) 0"
}
test_prev_kept_and_private_state() {
  run; run; check "prev" test -s "$T/site/index.prev.html" &&
  check "only the owner can read the reading" eq "$(find "$T/state/reading.json" -perm 600 | wc -l | tr -d ' ')" 1
}

TESTS="test_builds_page test_wrong_network_is_flagged test_second_address_counts test_missing_device_needs_two_readings
test_new_device_on_own_network test_router_check_fails test_slow_cable_and_lost_wifi test_newer_firmware
test_firmware_list_down_is_quiet test_router_silent_uses_last_reading test_router_silent_does_not_count_as_missed
test_cut_report_is_refused test_first_run_without_router_fails test_tailscale_silent test_hostile_text_is_escaped
test_bad_plan_keeps_old_page test_plan_mistakes_are_named test_off_before_setup test_prev_kept_and_private_state"
for t in $TESTS; do
  setup
  if ( "$t" ); then echo "PASS $t"; else echo "FAIL $t"; cat "$T/err" >&2; FAILED=$((FAILED + 1)); fi
done
# The temp folders stay in the system's temp folder (no rm, per AGENTS.md).
[ "$FAILED" -eq 0 ] || { echo "$FAILED test(s) failed"; exit 1; }
echo "all tests passed"
