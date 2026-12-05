#!/bin/bash
# Tests for mac/scripts/setup-map-build.sh (macOS system bash 3.2).
#
# Each test copies the sample inventory (made-up names) into a mktemp -d folder, points the
# script at it through its SM_* overrides, and builds into that folder. A fake home ($T/home)
# holds the drift sources; notices go to a file instead of the macOS notification centre.
# Needs yq and jq (Homebrew).
#
# Run: bash mac/tests/setup-map-build.test.sh
# Prints PASS/FAIL per test; exits non-zero if any test failed.

set -u
export PATH="/opt/homebrew/bin:/usr/local/bin:/usr/bin:/bin"

HERE=$(cd "$(dirname "$0")" && pwd)
SCRIPT="$HERE/../scripts/setup-map-build.sh"
FIXTURE="$HERE/fixtures/setup-map.sample.yaml"
FAILED=0
T=""

setup() {
  T=$(mktemp -d)
  cp "$FIXTURE" "$T/inv.yaml"
  mkdir -p "$T/home/Library/LaunchAgents" "$T/home/ai/notes/health" "$T/home/obsidian" \
    "$T/vault"
  printf '#!/bin/bash\nprintf "%%s|%%s\\n" "$1" "$2" >> "%s/notices"\n' "$T" > "$T/notify.sh"
  chmod +x "$T/notify.sh"
  export SM_INVENTORY="$T/inv.yaml" SM_SITE="$T/site" SM_VAULT_COPY="$T/vault/setup-map.html" \
    SM_STATE="$T/state" SM_LOG="$T/build.log" SM_NOTIFY="$T/notify.sh" SM_HOME="$T/home"
  export SM_TEMPLATE="$HERE/../setup-map/template.html"
}

run() { /bin/bash "$SCRIPT" "$@" >/dev/null 2>&1; }
last_line() { tail -n 1 "$T/build.log" 2>/dev/null; }
notices() { if [ -f "$T/notices" ]; then wc -l < "$T/notices" | tr -d ' '; else echo 0; fi; }
page() { cat "$T/site/index.html" 2>/dev/null; }
mtime() { stat -f %m "$1" 2>/dev/null; }

check() {  # check DESCRIPTION CONDITION...: record a failed assertion
  local what=$1; shift
  if ! "$@"; then echo "    assertion failed: $what" >&2; return 1; fi
}
has() { case "$1" in *"$2"*) return 0 ;; esac; return 1; }
hasnt() { ! has "$1" "$2"; }
eq() { [ "$1" = "$2" ]; }
same() { cmp -s "$1" "$2"; }

# ---------- Task 1: build, validate, verify, swap ----------

test_builds_page_from_valid_inventory() {
  run; rc=$?
  check "exit 0" eq "$rc" 0 &&
  check "page exists" test -s "$T/site/index.html" &&
  check "has agent-one" has "$(page)" '"agent-one"' &&
  check "has store-rnd" has "$(page)" '"store-rnd"' &&
  check "has store-cloud" has "$(page)" '"store-cloud"' &&
  check "placeholder replaced" hasnt "$(page)" "__SETUP_MAP_DATA__" &&
  check "vault copy identical" same "$T/site/index.html" "$T/vault/setup-map.html" &&
  check "OK rebuilt line" has "$(last_line)" "OK rebuilt parts=3 journeys=1 unmapped=0 missing=0"
}

test_unchanged_inputs_skip_rebuild() {
  run; before=$(mtime "$T/site/index.html"); sleep 1
  run
  check "OK unchanged" has "$(last_line)" "OK unchanged" &&
  check "page not rewritten" eq "$(mtime "$T/site/index.html")" "$before"
}

test_force_rebuilds() {
  run; run --force
  check "rebuilt" has "$(last_line)" "OK rebuilt"
}

test_prev_kept_on_change() {
  run; cp "$T/site/index.html" "$T/first.html"
  yq -i '.connections[0].label = "writes a longer note"' "$T/inv.yaml"
  run
  check "prev is the old page" same "$T/site/index.prev.html" "$T/first.html" &&
  check "new label live" has "$(page)" "writes a longer note"
}

test_bad_reference_keeps_old_page() {
  run; cp "$T/site/index.html" "$T/first.html"
  yq -i '.connections[0].to = "nope"' "$T/inv.yaml"
  run; rc=$?
  check "exit 1" eq "$rc" 1 &&
  check "FAIL reason" has "$(last_line)" "FAIL invalid inventory: connection c1: unknown part nope" &&
  check "old page kept" same "$T/site/index.html" "$T/first.html" &&
  check "one notice" eq "$(notices)" 1
}

test_duplicate_id_fails() {
  yq -i '.parts[1].id = "agent-one"' "$T/inv.yaml"
  run
  check "FAIL duplicate" has "$(last_line)" "FAIL invalid inventory: duplicate id"
}

test_journey_without_lands_in_fails() {
  yq -i 'del(.journeys[0].lands_in)' "$T/inv.yaml"
  run
  check "FAIL lands_in" has "$(last_line)" "FAIL invalid inventory: journey j1 has no lands_in"
}

test_yaml_syntax_error_keeps_old() {
  run; cp "$T/site/index.html" "$T/first.html"
  printf 'parts: [unclosed\n' >> "$T/inv.yaml"
  run; rc=$?
  check "exit 1" eq "$rc" 1 &&
  check "FAIL yaml" has "$(last_line)" "FAIL yaml:" &&
  check "old page kept" same "$T/site/index.html" "$T/first.html"
}

test_missing_inventory_fails() {
  export SM_INVENTORY="$T/nowhere.yaml"
  run; rc=$?
  check "exit 1" eq "$rc" 1 &&
  check "FAIL not found" has "$(last_line)" "FAIL inventory not found"
}

test_script_tag_in_text_is_escaped() {
  yq -i '.connections[0].label = "evil </script> label"' "$T/inv.yaml"
  run
  check "escaped form present" has "$(page)" '\u003c/script> label' &&
  check "no raw closing tag in data" eq "$(grep -c 'evil </script>' "$T/site/index.html")" 0
}

test_missing_vault_dir_warns() {
  export SM_VAULT_COPY="$T/not-mounted/AI-Vault/setup-map.html"
  run; rc=$?
  check "exit 0" eq "$rc" 0 &&
  check "WARN vault skipped" has "$(last_line)" "vault copy skipped" &&
  check "WARN level" has "$(last_line)" " WARN " &&
  check "page built" test -s "$T/site/index.html"
}

test_one_line_per_run() {
  run; run; run --force
  check "three lines" eq "$(wc -l < "$T/build.log" | tr -d ' ')" 3 &&
  check "line format" grep -qE '^[0-9]{4}-[0-9]{2}-[0-9]{2}T[0-9:]{8}[+-][0-9]{4} (OK|WARN|FAIL) ' "$T/build.log"
}

TESTS="test_builds_page_from_valid_inventory test_unchanged_inputs_skip_rebuild test_force_rebuilds
test_prev_kept_on_change test_bad_reference_keeps_old_page test_duplicate_id_fails
test_journey_without_lands_in_fails test_yaml_syntax_error_keeps_old test_missing_inventory_fails
test_script_tag_in_text_is_escaped test_missing_vault_dir_warns test_one_line_per_run"

for t in $TESTS; do
  setup
  if ( "$t" ); then echo "PASS $t"; else echo "FAIL $t"; FAILED=$((FAILED + 1)); fi
done
# The temp folders are left in $TMPDIR, which macOS empties by itself (no rm, per AGENTS.md).
[ "$FAILED" -eq 0 ] || { echo "$FAILED test(s) failed"; exit 1; }
echo "all tests passed"
