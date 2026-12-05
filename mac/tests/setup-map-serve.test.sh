#!/bin/bash
# Tests for mac/scripts/setup-map-serve.py, the Setup Map page server (macOS system bash 3.2).
#
# Why it exists: Tailscale Serve forwards https://<mac>/map/... to this server and strips "/map".
# Python's stock http.server answers a folder address without its final slash (/system) with an
# absolute redirect (Location: /system/), which drops the /map prefix. This server answers with a
# relative one (Location: ./system/), which the browser resolves under whatever prefix it used.
#
# Each test starts the server on a free 127.0.0.1 port over a throwaway site folder (mktemp -d).
#
# Run: bash mac/tests/setup-map-serve.test.sh
# Prints PASS/FAIL per test; exits non-zero if any test failed.

set -u
export PATH=/usr/bin:/bin:/usr/sbin:/sbin

HERE=$(cd "$(dirname "$0")" && pwd)
SCRIPT="$HERE/../scripts/setup-map-serve.py"
FAILED=0
T=""
PORT=""
PID=""

free_port() {
  /usr/bin/python3 -I -c 'import socket; s = socket.socket(); s.bind(("127.0.0.1", 0)); print(s.getsockname()[1])'
}

setup() {
  T=$(mktemp -d)
  mkdir -p "$T/site/system" "$T/site/a/b"
  printf '<p>setup map</p>\n' > "$T/site/index.html"
  printf '<p>system map</p>\n' > "$T/site/system/index.html"
  printf '<p>nested</p>\n' > "$T/site/a/b/index.html"
  PORT=$(free_port)
  /usr/bin/python3 -I "$SCRIPT" "$PORT" "$T/site" 2>"$T/serve.log" &
  PID=$!
  local i=0
  while [ "$i" -lt 50 ]; do
    curl -s -o /dev/null "http://127.0.0.1:$PORT/" && return 0
    sleep 0.1; i=$((i + 1))
  done
  return 0  # the tests report the failure
}

teardown() { [ -n "$PID" ] && kill "$PID" 2>/dev/null; wait "$PID" 2>/dev/null; PID=""; }

status_of() { curl -s -o /dev/null -w '%{http_code}' "http://127.0.0.1:$PORT$1"; }
location_of() { curl -sI "http://127.0.0.1:$PORT$1" | tr -d '\r' | sed -n 's/^[Ll]ocation: //p'; }
body_of() { curl -s "http://127.0.0.1:$PORT$1"; }

check() {  # check DESCRIPTION CONDITION...: record a failed assertion
  local what=$1; shift
  if ! "$@"; then echo "    assertion failed: $what" >&2; return 1; fi
}
has() { case "$1" in *"$2"*) return 0 ;; esac; return 1; }
eq() { [ "$1" = "$2" ]; }

test_folder_without_slash_redirects_relative() {
  check "301" eq "$(status_of /system)" 301 &&
  check "relative Location" eq "$(location_of /system)" "./system/"
}
test_redirect_keeps_query() {
  check "query kept" eq "$(location_of '/system?x=1')" "./system/?x=1"
}
test_nested_folder_redirects_to_last_part() {
  check "last part only" eq "$(location_of /a/b)" "./b/"
}
test_redirect_resolves_under_prefix() {
  # What the browser does with the answer when it asked for https://<mac>/map/system
  local url
  url=$(/usr/bin/python3 -I -c 'import sys, urllib.parse as u; print(u.urljoin(sys.argv[1], sys.argv[2]))' \
    "https://mac.example/map/system" "$(location_of /system)")
  check "lands on /map/system/" eq "$url" "https://mac.example/map/system/"
}
test_folder_with_slash_serves_its_page() {
  check "200" eq "$(status_of /system/)" 200 &&
  check "system page" has "$(body_of /system/)" "system map"
}
test_root_serves_setup_map() {
  check "200" eq "$(status_of /)" 200 &&
  check "setup page" has "$(body_of /)" "setup map"
}
test_file_is_served() {
  check "200" eq "$(status_of /system/index.html)" 200
}
test_missing_is_404() {
  check "404" eq "$(status_of /nothing-here)" 404
}
test_outside_site_is_not_served() {
  printf 'secret\n' > "$T/outside.txt"
  check "no escape" eq "$(curl -s --path-as-is -o /dev/null -w '%{http_code}' "http://127.0.0.1:$PORT/../outside.txt")" 404
}
test_requests_are_logged() {
  status_of /system/ >/dev/null
  check "log line" grep -q 'GET /system/ ' "$T/serve.log"
}
test_listens_on_localhost_only() {
  check "bound to 127.0.0.1" eq "$(lsof -nP -a -p "$PID" -iTCP -sTCP:LISTEN -Fn | sed -n 's/^n//p')" "127.0.0.1:$PORT"
}
test_without_arguments_shows_usage() {
  local out rc
  out=$(/usr/bin/python3 -I "$SCRIPT" 2>&1); rc=$?
  check "non-zero exit" eq "$rc" 2 &&
  check "usage text" has "$out" "usage"
}

for t in test_folder_without_slash_redirects_relative test_redirect_keeps_query \
  test_nested_folder_redirects_to_last_part test_redirect_resolves_under_prefix \
  test_folder_with_slash_serves_its_page test_root_serves_setup_map test_file_is_served \
  test_missing_is_404 test_outside_site_is_not_served test_requests_are_logged \
  test_listens_on_localhost_only test_without_arguments_shows_usage; do
  setup
  if ( "$t" ); then echo "PASS $t"; else echo "FAIL $t"; FAILED=$((FAILED + 1)); fi
  teardown
done
# The temp folders are left in $TMPDIR, which macOS empties by itself (no rm, per AGENTS.md).
[ "$FAILED" -eq 0 ] || { echo "$FAILED test(s) failed"; exit 1; }
echo "all tests passed"
