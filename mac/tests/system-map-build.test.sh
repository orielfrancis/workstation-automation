#!/bin/bash
# Tests for mac/scripts/system-map-build.sh (macOS system bash 3.2).
#
# Each test copies the sample inventory (made-up names) into a mktemp -d folder, points the
# script at it through its SY_* overrides, and builds into that folder. A fake home ($T/home)
# holds the health logs and notes; notices go to a file instead of the notification centre.
# Needs yq, jq and git.
#
# Run: bash mac/tests/system-map-build.test.sh
# Prints PASS/FAIL per test; exits non-zero if any test failed.

set -u
export PATH="/opt/homebrew/bin:/usr/local/bin:/usr/bin:/bin"

HERE=$(cd "$(dirname "$0")" && pwd)
SCRIPT="$HERE/../scripts/system-map-build.sh"
FIXTURE="$HERE/fixtures/system-map.sample.yaml"
FAILED=0
T=""
RC=0

setup() {
  T=$(mktemp -d)
  cp "$FIXTURE" "$T/inv.yaml"
  mkdir -p "$T/home/ai/notes/health" "$T/vault"
  printf '#!/bin/bash\nprintf "%%s|%%s\\n" "$1" "$2" >> "%s/notices"\n' "$T" > "$T/notify.sh"
  chmod +x "$T/notify.sh"
  export SY_INVENTORY="$T/inv.yaml" SY_SITE="$T/site" SY_VAULT_COPY="$T/vault/system-map.html" \
    SY_STATE="$T/state" SY_HOME="$T/home" SM_NOTIFY="$T/notify.sh" SY_SETUP_JSON=""
  export SY_TEMPLATE="$HERE/../setup-map/system-template.html"
  unset SY_NOW
}

# run [ARGS]: build; the fragment goes to $T/out, the exit code to $RC
run() { /bin/bash "$SCRIPT" "$@" > "$T/out" 2>/dev/null; RC=$?; }
frag() { cat "$T/out" 2>/dev/null; }
page() { cat "$T/site/index.html" 2>/dev/null; }
mtime() { stat -f %m "$1" 2>/dev/null; }
notices() { if [ -f "$T/notices" ]; then wc -l < "$T/notices" | tr -d ' '; else echo 0; fi; }
data() {  # the embedded data as JSON (with < turned back into <)
  sed -n 's/^window.SYSTEM_MAP = \(.*\);$/\1/p' "$T/site/index.html" | sed 's/\\u003c/</g'
}

check() {  # check DESCRIPTION CONDITION...: record a failed assertion
  local what=$1; shift
  if ! "$@"; then echo "    assertion failed: $what (fragment: $(frag))" >&2; return 1; fi
}
has() { printf '%s' "$1" | /usr/bin/grep -qF -- "$2"; }   # literal match (bash 3.2 case and ugrep both treat backslashes)
hasnt() { ! has "$1" "$2"; }
eq() { [ "$1" = "$2" ]; }
same() { cmp -s "$1" "$2"; }

# fails_with REASON: the build failed with REASON and kept the page built before the change
build_then_break() { run; cp "$T/site/index.html" "$T/good.html"; }
kept_old_page() { same "$T/site/index.html" "$T/good.html"; }

# ---------- Task 1: build, validate, verify, swap ----------

test_builds_page() {
  run
  check "exit 0" eq "$RC" 0 &&
  check "has n-one" has "$(page)" '"n-one"' &&
  check "has n-two" has "$(page)" '"n-two"' &&
  check "placeholder replaced" hasnt "$(page)" "__SYSTEM_MAP_DATA__" &&
  check "vault copy identical" same "$T/site/index.html" "$T/vault/system-map.html" &&
  check "fragment" has "$(frag)" "system rebuilt nodes=2 edges=2 offmap=0 checks=0" &&
  check "one line" eq "$(frag | wc -l | tr -d ' ')" 1
}

test_unchanged_skips() {
  run; before=$(mtime "$T/site/index.html"); sleep 1
  run
  check "unchanged" has "$(frag)" "system unchanged nodes=2" &&
  check "not rewritten" eq "$(mtime "$T/site/index.html")" "$before"
}

test_force_rebuilds() {
  run; run --force
  check "rebuilt" has "$(frag)" "system rebuilt"
}

test_prev_kept() {
  run; cp "$T/site/index.html" "$T/first.html"
  yq -i '.nodes[1].s = "changed"' "$T/inv.yaml"
  run
  check "prev is old page" same "$T/site/index.prev.html" "$T/first.html" &&
  check "change live" has "$(page)" '"changed"'
}

test_missing_inventory_skips() {
  mv "$T/inv.yaml" "$T/elsewhere.yaml"
  run
  check "rc 3" eq "$RC" 3 &&
  check "skipped" eq "$(frag)" "system skipped (no inventory)" &&
  check "no page" test ! -e "$T/site/index.html"
}

test_yaml_error_keeps_old() {
  build_then_break
  printf 'nodes: [ {id: oops\n' >> "$T/inv.yaml"
  run
  check "rc 1" eq "$RC" 1 &&
  check "yaml reason" has "$(frag)" "system FAIL yaml:" &&
  check "old page kept" kept_old_page &&
  check "one notice" eq "$(notices)" 1
}

test_same_fail_no_second_notice() {
  build_then_break
  yq -i '.nodes[1].st = "maybe"' "$T/inv.yaml"
  run; run
  check "one notice" eq "$(notices)" 1 &&
  check "still failing" has "$(frag)" "system FAIL"
}

test_success_clears_fail() {
  build_then_break
  yq -i '.nodes[1].st = "maybe"' "$T/inv.yaml"; run
  yq -i '.nodes[1].st = "hold"' "$T/inv.yaml"; run
  yq -i '.nodes[1].st = "maybe"' "$T/inv.yaml"; run
  check "notice again after recovery" eq "$(notices)" 2
}

test_duplicate_id_fails() {
  build_then_break
  yq -i '.nodes[1].id = "n-one" | .edges = []' "$T/inv.yaml"
  run
  check "reason" has "$(frag)" "system FAIL duplicate id n-one (old page kept)" &&
  check "old page kept" kept_old_page && check "rc 1" eq "$RC" 1
}

test_edge_unknown_node_fails() {
  build_then_break
  yq -i '.edges[0][1] = "nope"' "$T/inv.yaml"
  run
  check "reason" has "$(frag)" "edge n-one→nope: unknown node nope" && check "old page kept" kept_old_page
}

test_unknown_status_fails() {
  build_then_break
  yq -i '.nodes[1].st = "maybe"' "$T/inv.yaml"
  run
  check "reason" has "$(frag)" "node n-two: unknown status maybe" && check "old page kept" kept_old_page
}

test_unknown_category_fails() {
  build_then_break
  yq -i '.edges[0][2] = "smoke"' "$T/inv.yaml"
  run
  check "reason" has "$(frag)" "edge n-one→n-two: unknown category smoke" && check "old page kept" kept_old_page
}

test_node_outside_zone_fails() {
  build_then_break
  yq -i '.nodes[1].x = 500' "$T/inv.yaml"
  run
  check "reason" has "$(frag)" "node n-two lies outside zone right" && check "old page kept" kept_old_page
}

test_overlap_fails() {
  build_then_break
  yq -i '.nodes += [{"id": "n-three", "zone": "left", "x": 100, "y": 80, "w": 170, "h": 52, "t": "Three", "s": "x", "st": "ok", "where": "Left", "d": []}]' "$T/inv.yaml"
  run
  check "reason" has "$(frag)" "nodes n-one and n-three overlap" && check "old page kept" kept_old_page
}

test_unknown_zone_fails() {
  build_then_break
  yq -i '.nodes[1].zone = "middle"' "$T/inv.yaml"
  run
  check "reason" has "$(frag)" "node n-two: unknown zone middle"
}

test_health_job_not_listed_fails() {
  build_then_break
  yq -i '.nodes[0].health = ["job-q"]' "$T/inv.yaml"
  run
  check "reason" has "$(frag)" "node n-one: health job job-q is not in health_jobs" && check "old page kept" kept_old_page
}

test_bad_topic_fails() {
  build_then_break
  yq -i '.timeline.skip_topics = ["a b"]' "$T/inv.yaml"
  run
  check "reason" has "$(frag)" 'skip topic "a b": use letters, digits and dashes' && check "old page kept" kept_old_page
}

test_long_subtitle_fails() {
  build_then_break
  yq -i '.nodes[0].s = "this subtitle is far too long to fit inside a box on the map at all"' "$T/inv.yaml"
  run
  check "reason" has "$(frag)" "node n-one: subtitle over 60 characters" && check "old page kept" kept_old_page
}

test_bad_id_fails() {
  build_then_break
  yq -i '.nodes[1].id = "two words" | .edges = []' "$T/inv.yaml"
  run
  check "reason" has "$(frag)" 'bad id "two words"'
}

test_nodes_must_be_list() {
  build_then_break
  yq -i '.edges = "n-one"' "$T/inv.yaml"
  run
  check "reason" has "$(frag)" "edges must be a list"
}

test_markup_in_text_is_inert() {
  yq -i '.nodes[1].d = ["</script><b>x</b>"]' "$T/inv.yaml"
  run
  check "rc 0" eq "$RC" 0 &&
  check "escaped" has "$(page)" '\u003c/script>\u003cb>x\u003c/b>' &&
  check "no raw markup" hasnt "$(page)" '</script><b>'
}

test_missing_vault_dir_warns() {
  export SY_VAULT_COPY="$T/no-such-dir/system-map.html"
  run
  check "rc 3" eq "$RC" 3 &&
  check "note" has "$(frag)" "; vault copy skipped" &&
  check "page built" test -s "$T/site/index.html"
}

test_template_missing_fails() {
  export SY_TEMPLATE="$T/none.html"
  run
  check "rc 1" eq "$RC" 1 && check "reason" has "$(frag)" "template not found"
}

TESTS="test_builds_page test_unchanged_skips test_force_rebuilds test_prev_kept
test_missing_inventory_skips test_yaml_error_keeps_old test_same_fail_no_second_notice test_success_clears_fail
test_duplicate_id_fails test_edge_unknown_node_fails test_unknown_status_fails test_unknown_category_fails
test_node_outside_zone_fails test_overlap_fails test_unknown_zone_fails test_health_job_not_listed_fails
test_bad_topic_fails test_long_subtitle_fails test_bad_id_fails test_nodes_must_be_list
test_markup_in_text_is_inert test_missing_vault_dir_warns test_template_missing_fails"

for t in $TESTS; do
  setup
  if ( "$t" ); then echo "PASS $t"; else echo "FAIL $t"; FAILED=$((FAILED + 1)); fi
done
# The temp folders are left in $TMPDIR, which macOS empties by itself (no rm, per AGENTS.md).
[ "$FAILED" -eq 0 ] || { echo "$FAILED test(s) failed"; exit 1; }
echo "all tests passed"
