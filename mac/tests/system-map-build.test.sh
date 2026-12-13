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
  export SY_NOW="$NOW0"
  logline job-a host1 0 OK baseline   # n-one's health job has a fresh log unless a test says otherwise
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


# ---------- Task 2 helpers ----------
NOW0=$(date -j -u -f '%Y-%m-%d %H:%M:%S' '2026-12-05 12:00:00' +%s)
ts_ago() { date -j -r $((NOW0 - $1 * 3600)) +%Y-%m-%dT%H:%M:%S%z; }   # ts_ago HOURS
logline() {  # logline JOB HOST HOURS_AGO LEVEL TEXT...: append a health log line
  local job=$1 host=$2 ago=$3; shift 3
  printf '%s %s\n' "$(ts_ago "$ago")" "$*" >> "$T/home/ai/notes/health/$job-$host.log"
}
summary() {  # summary DATE TOPIC TITLE: write a session summary note
  printf '# %s\n\nbody\n' "$3" > "$T/home/ai/notes/$1-session-summary-$2.md"
}
mkrepo() {  # mkrepo DIR: a repo on main with one merged pull request (#7) a day before NOW0
  local d=$1 when="@$((NOW0 - 86400)) +0000"
  mkdir -p "$d"
  ( cd "$d" || exit 1
    export GIT_AUTHOR_DATE="$when" GIT_COMMITTER_DATE="$when"
    g() { git -c user.name=t -c user.email=t@example.invalid -c commit.gpgsign=false "$@" >/dev/null 2>&1; }
    g init -b main; echo a > a; g add a; g commit -m first
    g checkout -b feat-y; echo b > b; g add b; g commit -m second
    g checkout main; g merge --no-ff feat-y -m "Merge pull request #7 from x/feat-y" -m "Add the thing" )
}
auto() { data | jq -c "$1"; }   # auto JQ: query the embedded data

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

# ---------- Task 2: health, timeline, cross-check ----------

test_health_fail_turns_node_red() {
  logline job-a host1 1 FAIL disk full
  run
  check "node red" eq "$(auto '.auto.node_status["n-one"].st')" '"warn"' &&
  check "check text" has "$(auto '.auto.checks[0].text')" "disk full" &&
  check "panel line" has "$(auto '.auto.node_status["n-one"].lines[0]')" "job-a (host1)" &&
  check "checks=1" has "$(frag)" "checks=1" && check "rc 0" eq "$RC" 0
}

test_health_warn_is_check() {
  logline job-a host1 1 WARN something odd
  run
  check "check" eq "$(auto '.auto.node_status["n-one"].st')" '"check"'
}

test_worst_status_wins() {
  logline job-a host1 1 WARN odd; logline job-a host2 1 FAIL broken
  run
  check "warn wins" eq "$(auto '.auto.node_status["n-one"].st')" '"warn"' &&
  check "two lines" eq "$(auto '.auto.node_status["n-one"].lines | length')" 2
}

test_wait_not_flagged() {
  logline job-a host1 1 WAIT holding for 3 days
  run
  check "no status colour" eq "$(auto '.auto.node_status["n-one"].st')" null &&
  check "checks=0" has "$(frag)" "checks=0"
}

test_ok_shows_last_run_only() {
  logline job-a host1 1 OK all good
  run
  check "status stays" eq "$(auto '.auto.node_status["n-one"].st')" null &&
  check "last run line" has "$(auto '.auto.node_status["n-one"].lines[0]')" "all good"
}

test_late_hourly_job_is_check() {
  logline job-a host1 4 OK fine
  run
  check "check" eq "$(auto '.auto.node_status["n-one"].st')" '"check"' &&
  check "says late" has "$(auto '.auto.checks[0].text')" "last ran 4h ago"
}

test_daily_limit_26() {
  logline job-b host1 20 OK fine
  run
  check "not late" has "$(frag)" "checks=0"
}

test_zero_limit_never_late() {
  logline job-c host1 100 OK fine
  run
  check "not late" has "$(frag)" "checks=0"
}

test_rollback_is_fail() {
  logline job-a host1 1 ROLLBACK went back
  run
  check "red" eq "$(auto '.auto.node_status["n-one"].st')" '"warn"'
}

test_unlisted_log_ignored() {
  logline other host1 1 FAIL broken
  run
  check "checks=0" has "$(frag)" "checks=0"
}

test_health_unreadable_line() {
  printf 'no timestamp here\n\n' > "$T/home/ai/notes/health/job-a-host1.log"
  run
  check "rc 0" eq "$RC" 0 &&
  check "check" eq "$(auto '.auto.node_status["n-one"].st')" '"check"' &&
  check "says unreadable" has "$(auto '.auto.checks[0].text')" "unreadable last line"
}

test_timeline_from_merges() {
  mkrepo "$T/home/dev/repo-one"
  yq -i '.timeline.repos = ["~/dev/repo-one"]' "$T/inv.yaml"
  run
  check "pr item" eq "$(auto '[.auto.weeks[].items[] | select(.kind == "pr")][0] | [.num, .title, .repo]')" '[7,"Add the thing","repo-one"]'
}

test_timeline_summaries_and_skip() {
  summary 2026-12-01 good "Good work"
  summary 2026-12-02 skipme "Private"
  printf '# Copy\n' > "$T/home/ai/notes/2026-12-03-session-summary-good (conflicted).md"
  yq -i '.timeline.skip_topics = ["skipme"]' "$T/inv.yaml"
  run
  check "good shown" eq "$(auto '[.auto.weeks[].items[] | select(.kind == "summary") | .title]')" '["Good work"]'
}

test_timeline_window() {
  summary 2026-11-04 old "Too old"
  summary 2026-11-20 recent "Recent"
  run
  check "only recent" eq "$(auto '[.auto.weeks[].items[].title]')" '["Recent"]'
}

test_week_groups_across_year_end() {
  SY_NOW=$(date -j -u -f '%Y-%m-%d %H:%M:%S' '2027-01-02 12:00:00' +%s); export SY_NOW
  summary 2026-12-31 a "Last day"
  summary 2027-01-01 b "First day"
  run
  check "one week" eq "$(auto '[.auto.weeks[].week]')" '["2026-12-28"]' &&
  check "newest first" eq "$(auto '[.auto.weeks[0].items[].title]')" '["First day","Last day"]'
}

test_highlights_first_in_week() {
  summary 2026-12-04 s "A summary"
  yq -i '.changes = [{"date": "2026-12-01", "title": "Big change", "items": ["one"]}]' "$T/inv.yaml"
  run
  check "highlight first" eq "$(auto '[.auto.weeks[0].items[].kind]')" '["highlight","summary"]'
}

test_weeks_newest_first() {
  summary 2026-11-25 a "Earlier"
  summary 2026-12-02 b "Later"
  run
  check "order" eq "$(auto '[.auto.weeks[].week]')" '["2026-11-30","2026-11-23"]'
}

test_timeline_repo_missing_fails() {
  build_then_break
  yq -i '.timeline.repos = ["~/dev/gone"]' "$T/inv.yaml"
  run
  check "rc 1" eq "$RC" 1 &&
  check "reason" has "$(frag)" "timeline repo not found: ~/dev/gone" &&
  check "old page kept" kept_old_page
}

test_offmap_counts() {
  printf '{"parts":[{"id":"part-x","name":"X"},{"id":"part-y","name":"Y"},{"id":"part-z","name":"Z"}]}' > "$T/setup.json"
  export SY_SETUP_JSON="$T/setup.json"
  run
  check "rc 3" eq "$RC" 3 &&
  check "offmap=1" has "$(frag)" "offmap=1" &&
  check "lists Y" eq "$(auto '.auto.offmap')" '[{"id":"part-y","name":"Y"}]'
}

test_covers_unknown_part_fails() {
  printf '{"parts":[{"id":"part-y","name":"Y"}]}' > "$T/setup.json"
  export SY_SETUP_JSON="$T/setup.json"
  run
  check "rc 1" eq "$RC" 1 &&
  check "reason" has "$(frag)" "node n-one: covers unknown Setup Map part part-x"
}

test_health_host_limits_node() {
  yq -i '.nodes[0].health = ["job-a@host1"]' "$T/inv.yaml"
  logline job-a host1 1 OK fine; logline job-a host2 1 FAIL broken
  run
  check "other host ignored" eq "$(auto '.auto.node_status["n-one"].st // "none"')" '"none"' &&
  check "one line" eq "$(auto '.auto.node_status["n-one"].lines | length')" 1 &&
  check "still in checks" has "$(auto '.auto.checks[0].text')" "job-a (host2)"
}

test_health_host_job_must_be_listed() {
  build_then_break
  yq -i '.nodes[0].health = ["job-q@host1"]' "$T/inv.yaml"
  run
  check "reason" has "$(frag)" "node n-one: health job job-q is not in health_jobs"
}

# ---------- Final review fixes ----------

test_cards_must_be_lists() {
  build_then_break
  yq -i '.status_cards.ok = "fine"' "$T/inv.yaml"
  run
  check "reason" has "$(frag)" "status_cards.ok must be a list of text" && check "old page kept" kept_old_page
}

test_node_details_must_be_list() {
  build_then_break
  yq -i '.nodes[0].d = "one line"' "$T/inv.yaml"
  run
  check "reason" has "$(frag)" "node n-one: d must be a list of text"
}

test_node_size_must_be_numbers() {
  build_then_break
  yq -i 'del(.nodes[0].w)' "$T/inv.yaml"
  run
  check "reason" has "$(frag)" "node n-one: x, y, w and h must be numbers"
}

test_table_rows_must_be_lists() {
  build_then_break
  yq -i '.tiers = {"head": ["a"], "rows": ["not a row"]}' "$T/inv.yaml"
  run
  check "reason" has "$(frag)" "tiers.rows must be a list of rows"
}

test_change_items_must_be_list() {
  build_then_break
  yq -i '.changes = [{"date": "2026-12-01", "title": "x", "items": "y"}]' "$T/inv.yaml"
  run
  check "reason" has "$(frag)" "changes: items must be a list of text"
}

test_health_hours_must_be_whole() {
  build_then_break
  yq -i '.health_jobs.job-a = "3h"' "$T/inv.yaml"
  run
  check "reason" has "$(frag)" "health_jobs: job-a must be a whole number of hours"
}

test_timeline_days_must_be_whole() {
  build_then_break
  yq -i '.timeline.days = "3w"' "$T/inv.yaml"
  run
  check "reason" has "$(frag)" "timeline.days must be a whole number"
}

test_timeline_repos_must_be_list() {
  build_then_break
  yq -i '.timeline.repos = "~/repo"' "$T/inv.yaml"
  run
  check "reason" has "$(frag)" "timeline.repos must be a list of paths"
}

test_health_entry_without_log_is_check() {
  yq -i '.nodes[0].health = ["job-a@nohost"]' "$T/inv.yaml"
  run
  check "rc 0" eq "$RC" 0 &&
  check "node check" eq "$(auto '.auto.node_status["n-one"].st')" '"check"' &&
  check "says no log" has "$(auto '.auto.checks[0].text')" "job-a@nohost: no health log found"
}

test_blank_last_line_is_unreadable() {
  printf '\n' >> "$T/home/ai/notes/health/job-a-host1.log"
  run
  check "check" eq "$(auto '.auto.node_status["n-one"].st')" '"check"' &&
  check "says unreadable" has "$(auto '.auto.checks[0].text')" "unreadable last line"
}

test_timestamp_with_junk_is_unreadable() {
  printf '%sjunk OK fine\n' "$(ts_ago 0)" >> "$T/home/ai/notes/health/job-a-host1.log"
  run
  check "says unreadable" has "$(auto '.auto.checks[0].text')" "unreadable last line"
}

test_timestamp_only_is_unreadable() {
  printf '%s\n' "$(ts_ago 0)" >> "$T/home/ai/notes/health/job-a-host1.log"
  run
  check "says unreadable" has "$(auto '.auto.checks[0].text')" "unreadable last line"
}

test_fail_anywhere_in_line_is_red() {
  logline job-a host1 0 OK rebuilt but FAIL in a later step
  run
  check "red" eq "$(auto '.auto.node_status["n-one"].st')" '"warn"'
}

# ---------- Facts: plan against reports ----------
# facts_on: hosts for both zones, expect lines, and a local clone with a facts branch
facts_on() {
  sed -e 's/id: left, title/id: left, host: host-a, title/' -e 's/id: right, title/id: right, host: host-b, title/' \
    -e 's/covers: \[part-x\]/covers: [part-x], expect: ["apps.tool installed", "services.web running"]/' \
    -e 's/d: \["Plain line."\]/d: ["Plain line."], expect: ["apps.old absent", "routes.map 8787", "models.m1 present"]/' \
    "$T/inv.yaml" > "$T/edit"
  echo 'facts: {repo: "~/sm", stale_hours: 72}' >> "$T/edit"; cp "$T/edit" "$T/inv.yaml"
  mkdir -p "$T/home/sm/machines"; git -C "$T/home/sm" init -q -b facts
  report host-a 8 'apps: {tool: {installed: true, version: 1.2.3}}
services: {web: {running: true}}'
  report host-b 8 'apps: {old: {installed: false}}
routes: {map: {port: 8787}}
models: {m1: {present: true}}'
}
report() {  # report HOST HOURS_AGO YAML: the newest report of that machine
  printf 'schema: 1\nhost: %s\nreported_at: %s\nos: {name: X, version: "1"}\n%s\n' "$1" "$(ts_ago "$2")" "$3" > "$T/home/sm/machines/$1.yaml"
  save_reports
}
save_reports() {
  ( cd "$T/home/sm" && git add -A && git -c user.name=t -c user.email=t@example.invalid -c commit.gpgsign=false \
    -c core.hooksPath=/dev/null commit -qm r && git update-ref refs/remotes/origin/facts HEAD ) >/dev/null 2>&1
}
test_facts_match_is_quiet() {
  facts_on; run
  check "exit 0" eq "$RC" 0 && check "fragment" has "$(frag)" "drift=0 stale=0" && check "no notice" eq "$(notices)" 0 &&
  check "version kept" eq "$(auto '.auto.node_facts["n-one"][0].version')" '"1.2.3"' &&
  check "status unchanged" eq "$(auto '.auto.node_status["n-two"]')" null &&
  check "report time" eq "$(auto '.auto.facts.hosts[0].state')" '"ok"'
}
test_facts_difference_is_shown() {
  facts_on; report host-a 8 'apps: {tool: {installed: true}}
services: {web: {running: false}}'; run
  check "exit 3" eq "$RC" 3 && check "fragment" has "$(frag)" "drift=1 stale=0" &&
  check "text" eq "$(auto '.auto.drift[0].text')" '"Node one: web should be running, but the machine reports stopped"' &&
  check "dot" eq "$(auto '.auto.node_status["n-one"].st')" '"check"' &&
  check "one notice" eq "$(notices)" 1 && { run; check "no second notice" eq "$(notices)" 1; }
}
test_facts_item_not_reported_is_a_difference() {
  facts_on; report host-b 8 'apps: {old: {installed: false}}
models: {m1: {present: true}}'; run
  check "fragment" has "$(frag)" "drift=1" && check "text" has "$(auto '.auto.drift[0].text')" "map should be 8787, but it is not in the report"
}
test_facts_late_machine_is_stale_not_different() {
  facts_on; report host-a 73 'services: {web: {running: false}}'; run
  check "exit 3" eq "$RC" 3 && check "fragment" has "$(frag)" "drift=0 stale=1" &&
  check "not judged" eq "$(auto '.auto.node_facts["n-one"][1].ok')" null &&
  check "text" has "$(auto '.auto.stale[0].text')" "Left box: the last report is from"
}
test_facts_72_hours_is_still_fresh() {
  facts_on; report host-a 72 'apps: {tool: {installed: true}}
services: {web: {running: true}}'; run
  check "fragment" has "$(frag)" "drift=0 stale=0"
}
test_facts_missing_report() {
  facts_on; mv "$T/home/sm/machines/host-b.yaml" "$T/gone.yaml"; save_reports; run
  check "exit 3" eq "$RC" 3 && check "fragment" has "$(frag)" "drift=0 stale=1" && check "text" has "$(auto '.auto.stale[0].text')" "no report found"
}
test_facts_damaged_report_keeps_the_page() {
  facts_on; printf 'host: [host-a\n  }: :\n' > "$T/home/sm/machines/host-a.yaml"; save_reports; run
  check "exit 3" eq "$RC" 3 && check "rebuilt" has "$(frag)" "system rebuilt" && check "text" has "$(auto '.auto.stale[0].text')" "not readable"
}
test_facts_report_of_another_host_is_unreadable() {
  facts_on; cp "$T/home/sm/machines/host-b.yaml" "$T/home/sm/machines/host-a.yaml"; save_reports; run
  check "state" eq "$(auto '.auto.facts.hosts[0].state')" '"unreadable"'
}
test_facts_no_clone() {
  facts_on; mv "$T/home/sm" "$T/home/sm-gone"; run
  check "exit 3" eq "$RC" 3 && check "fragment" has "$(frag)" "drift=0 stale=2"
}
test_facts_markup_is_inert() {
  facts_on; report host-a 8 'apps: {tool: {installed: true, version: "</script><b>x"}}
services: {web: {running: true}}'; run
  check "no raw markup" hasnt "$(page)" "</script><b>x" && check "kept as text" has "$(auto '.auto.node_facts["n-one"][0].version')" "<b>x"
}
test_facts_odd_shapes_do_not_break() {
  facts_on; report host-a 8 'apps: [1, 2]
services: {web: "yes", other: {running: "maybe"}}'; run
  check "rebuilt" has "$(frag)" "system rebuilt" && check "both different" has "$(frag)" "drift=2"
}
test_facts_keep_a_red_dot_red() {
  facts_on; logline job-a host1 0 FAIL broke; report host-a 8 'services: {web: {running: false}}'; run
  check "red" eq "$(auto '.auto.node_status["n-one"].st')" '"warn"'
}
test_facts_bad_expect_fails() {
  facts_on; build_then_break
  sed 's/"apps.tool installed"/"apps.tool is there"/' "$T/inv.yaml" > "$T/edit"; cp "$T/edit" "$T/inv.yaml"; run
  check "exit 1" eq "$RC" 1 && check "names it" has "$(frag)" "node n-one: expect" && check "old page" kept_old_page
}
test_facts_expect_needs_a_host() {
  facts_on; sed 's/host: host-b, //' "$T/inv.yaml" > "$T/edit"; cp "$T/edit" "$T/inv.yaml"; run
  check "exit 1" eq "$RC" 1 && check "says so" has "$(frag)" "its zone has no host, so add @host"
}
test_facts_host_on_the_line() {
  facts_on; sed -e 's/host: host-b, //' -e 's/"apps.old absent", "routes.map 8787", "models.m1 present"/"routes.map@host-b 8787"/' "$T/inv.yaml" > "$T/edit"
  cp "$T/edit" "$T/inv.yaml"; run
  check "exit 0" eq "$RC" 0 && check "judged" eq "$(auto '.auto.node_facts["n-two"][0].ok')" true
}
test_no_facts_section_is_fine() {
  run; check "exit 0" eq "$RC" 0 && check "no counts" hasnt "$(frag)" "drift="
}

TESTS="test_builds_page test_unchanged_skips test_force_rebuilds test_prev_kept
test_missing_inventory_skips test_yaml_error_keeps_old test_same_fail_no_second_notice test_success_clears_fail
test_duplicate_id_fails test_edge_unknown_node_fails test_unknown_status_fails test_unknown_category_fails
test_node_outside_zone_fails test_overlap_fails test_unknown_zone_fails test_health_job_not_listed_fails
test_bad_topic_fails test_long_subtitle_fails test_bad_id_fails test_nodes_must_be_list
test_markup_in_text_is_inert test_missing_vault_dir_warns test_template_missing_fails
test_health_fail_turns_node_red test_health_warn_is_check test_worst_status_wins test_wait_not_flagged
test_ok_shows_last_run_only test_late_hourly_job_is_check test_daily_limit_26 test_zero_limit_never_late
test_rollback_is_fail test_unlisted_log_ignored test_health_unreadable_line test_timeline_from_merges
test_timeline_summaries_and_skip test_timeline_window test_week_groups_across_year_end
test_highlights_first_in_week test_weeks_newest_first test_timeline_repo_missing_fails test_offmap_counts
test_covers_unknown_part_fails test_health_host_limits_node test_health_host_job_must_be_listed
test_cards_must_be_lists test_node_details_must_be_list test_node_size_must_be_numbers
test_table_rows_must_be_lists test_change_items_must_be_list test_health_hours_must_be_whole
test_timeline_days_must_be_whole test_timeline_repos_must_be_list test_health_entry_without_log_is_check
test_blank_last_line_is_unreadable test_timestamp_with_junk_is_unreadable test_timestamp_only_is_unreadable
test_fail_anywhere_in_line_is_red $(sed -n 's/^\(test_[a-z0-9_]*facts[a-z0-9_]*\)() {$/\1/p' "$0" | tr '\n' ' ')"

for t in $TESTS; do
  setup
  if ( "$t" ); then echo "PASS $t"; else echo "FAIL $t"; FAILED=$((FAILED + 1)); fi
done
# The temp folders are left in $TMPDIR, which macOS empties by itself (no rm, per AGENTS.md).
[ "$FAILED" -eq 0 ] || { echo "$FAILED test(s) failed"; exit 1; }
echo "all tests passed"
