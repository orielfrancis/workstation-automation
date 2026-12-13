#!/bin/bash
# system-map-build.sh - build the System Map page (Mac Mini), called by setup-map-build.sh.
#
# The System Map is the live version of the Nov 7, 2026 "AI Workstation Stack — System Map":
# a hand-placed map of the machines and services with status dots, plus the routing tiers,
# who-can-see-what, project status, a "what changed recently" timeline and the rules. Its
# hand-maintained content is an inventory in the private stack-map repo (shared/system-map.yaml),
# which setup-map-build.sh pulls first.
# This script:
#   1. converts the inventory from YAML to JSON (yq) and checks it (unique ids, known
#      references, every box inside its zone and not overlapping another, short subtitles),
#   2. adds the automatic parts: status from the health logs, the timeline (merged pull
#      requests and session summaries), and Setup Map parts this page does not show yet,
#      and the nightly facts: what each machine reported (branch facts of the stack-map clone,
#      written by stack-facts.sh), compared with the "expect" lines of the boxes,
#   3. puts the data into the page template and checks the result,
#   4. only then swaps it in (the previous page is kept as index.prev.html) and copies it into
#      the AI-Vault for offline reading.
# If any check fails the old page stays live. It reads the health logs, the notes folder and
# git history; it writes only its own output folders.
#
# Usage:   system-map-build.sh [--force]   (run each hour by setup-map-build.sh)
# Output:  ~/ai/setup-map/site/system/index.html (tailnet /map/system/), index.prev.html,
#          and a copy at ~/syncshared/AI-Vault/10-AI-Stack/system-map.html
# Prints one line for the caller's log:
#            system rebuilt|unchanged nodes=N edges=N offmap=N checks=N[ drift=N stale=N][ ; note]
#            (drift: differences between plan and facts; stale: machines without a fresh report)
#            system FAIL <reason> (old page kept)
#            system skipped (no inventory)
# Exit:    0 OK, 3 WARN (skipped, offmap, drift or stale above 0, vault copy skipped), 1 FAIL.
# Alerts:  a notice on FAIL, not repeated while the same FAIL repeats, and one when drift plus
#          stale goes up.
# Test overrides: SY_INVENTORY, SY_TEMPLATE, SY_SITE, SY_VAULT_COPY, SY_STATE,
#          SY_SETUP_JSON (Setup Map inventory as JSON; empty skips the cross-check),
#          SY_HOME (root for "~" in inventory paths, the health logs and the notes),
#          SY_NOW (epoch seconds), SM_NOTIFY (command called with TITLE MESSAGE).
#          Tests: mac/tests/system-map-build.test.sh
# macOS system bash 3.2: no mapfile, no associative arrays.

set -u
set -o pipefail
export PATH="/opt/homebrew/bin:/usr/local/bin:/usr/bin:/bin"

HERE=$(cd "$(dirname "$0")" && pwd)
INV="${SY_INVENTORY:-$HOME/dev/stack-map/shared/system-map.yaml}"
TEMPLATE="${SY_TEMPLATE:-$HERE/system-template.html}"
SITE="${SY_SITE:-$HOME/ai/setup-map/site/system}"
VAULT_COPY="${SY_VAULT_COPY:-$HOME/syncshared/AI-Vault/10-AI-Stack/system-map.html}"
STATE="${SY_STATE:-$HOME/ai/setup-map/state/system}"
SETUP_JSON="${SY_SETUP_JSON:-}"
SHOME="${SY_HOME:-$HOME}"
NOW="${SY_NOW:-$(date +%s)}"
NOTIFY="${SM_NOTIFY:-notify_osascript}"
FORCE=0
[ "${1:-}" = "--force" ] && FORCE=1

out() { printf 'system %s\n' "$1"; }
notify_osascript() {
  osascript -e 'on run argv' -e 'display notification (item 2 of argv) with title (item 1 of argv)' \
    -e 'end run' "$1" "$2" >/dev/null 2>&1 || true
}
notify() { "$NOTIFY" "$1" "$2" >/dev/null 2>&1 || true; }
fail() {  # fail REASON: print the FAIL fragment, notify unless the last run failed the same way
  if [ "$(cat "$STATE/last.fail" 2>/dev/null)" != "$1" ]; then
    notify "System map build failed" "$1. The old page stays live."
  fi
  printf '%s\n' "$1" > "$STATE/last.fail" 2>/dev/null
  out "FAIL $1 (old page kept)"
  exit 1
}

[ -f "$INV" ] || { out "skipped (no inventory)"; exit 3; }
mkdir -p "$SITE" "$STATE" || { out "FAIL could not create $SITE or $STATE (old page kept)"; exit 1; }
[ -f "$TEMPLATE" ] || fail "template not found: $TEMPLATE"

# ---------- 1. Read and check the inventory ----------
json=$(yq -o=json -I=0 'select(. != null)' "$INV" 2> "$STATE/yq.err") ||
  fail "yaml: $(tr '\n' ' ' < "$STATE/yq.err" | sed "s#$INV#the inventory#g" | cut -c1-200)"
docs=$(printf '%s\n' "$json" | grep -c .)
[ "$docs" -eq 1 ] || fail "invalid inventory: more than one YAML document ($docs), or none (a stray --- line?)"

VALIDATE='
def idok: type == "string" and test("^[A-Za-z0-9._-]+$");
def among($set): . as $v | ($set | index($v)) != null;
def textlist: type == "array" and all(.[]; type == "string");
def whole: type == "number" and . >= 0 and . == floor;
def shape:
  ( ["zones", "nodes", "edges", "rules", "changes", "not_shown", "start_here", "legend"][] as $k
      | select(has($k) and .[$k] != null and (.[$k] | type) != "array") | "\($k) must be a list" ),
  ( if (.nodes | type) != "array" or (.nodes | length) == 0 then "no nodes" else empty end ),
  ( if (.health_jobs // {} | type) != "object" then "health_jobs must be a map of job: hours" else empty end ),
  ( if (.facts // {} | type) != "object" then "facts must be a map" else empty end ),
  ( if (.timeline // {} | type) != "object" then "timeline must be a map" else empty end ),
  ( if (.timeline.skip_topics // [] | type) != "array" then "timeline.skip_topics must be a list" else empty end ),
  ( (.nodes // [])[] | select(type != "object") | "nodes must be a list of maps" ),
  ( (.zones // [])[] | select(type == "object") | select([.x, .y, .w, .h] | all(type == "number") | not)
      | "zone \(.id): x, y, w and h must be numbers" ),
  ( (.zones // [])[] | select(type == "object") | . as $z | ("notes", "subheads") as $k
      | select(($z[$k] // []) | type != "array") | "zone \($z.id): \($k) must be a list" ),
  ( (.nodes // [])[] | select(type == "object") | select([.x, .y, .w, .h] | all(type == "number") | not)
      | "node \(.id): x, y, w and h must be numbers" ),
  ( (.nodes // [])[] | select(type == "object") | select((.d // []) | textlist | not)
      | "node \(.id): d must be a list of text" ),
  ( (.nodes // [])[] | select(type == "object") | . as $n | ("health", "covers", "expect") as $k
      | select(($n[$k] // []) | textlist | not) | "node \($n.id): \($k) must be a list" ),
  ( if (.status_cards // {} | type) != "object" then "status_cards must be a map of lists"
    else (.status_cards // {}) | to_entries[] | select(.value | textlist | not)
      | "status_cards.\(.key) must be a list of text" end ),
  ( ("tiers", "access") as $k | .[$k] | select(. != null)
      | if type != "object" or ((.head // []) | type) != "array" then "\($k) must have a head list and rows"
        elif (.rows | type) != "array" or any(.rows[]; type != "array") then "\($k).rows must be a list of rows"
        else empty end ),
  ( (.changes // [])[] | if type != "object" then "changes must be a list of maps"
      elif (.items // []) | textlist | not then "changes: items must be a list of text" else empty end ),
  ( ("rules", "start_here", "legend") as $k | (.[$k] // [])[] | select(type != "object") | "\($k) must be a list of maps" ),
  ( if (.health_jobs // {} | type) == "object" then (.health_jobs // {}) | to_entries[] | select(.value | whole | not)
      | "health_jobs: \(.key) must be a whole number of hours" else empty end ),
  ( if (.facts // {} | type) == "object" then
      ( (.facts.stale_hours // 72) | select(whole | not) | "facts.stale_hours must be a whole number" ),
      ( (.facts.repo // "") | select(type != "string") | "facts.repo must be a path" )
    else empty end ),
  ( if (.timeline // {} | type) == "object" then
      ( (.timeline.days // 21) | select(whole | not) | "timeline.days must be a whole number" ),
      ( (.timeline.repos // []) | select(textlist | not) | "timeline.repos must be a list of paths" ),
      ( (.timeline.notes // "") | select(type != "string") | "timeline.notes must be a path" )
    else empty end );
def errs:
  ( (.zones // [])[], (.nodes // [])[] | select(.id | idok | not)
      | "bad id \(.id | tojson): use only letters, digits, dots, dashes and underscores" ),
  ( [(.zones // [])[].id] | group_by(.)[] | select(length > 1) | "duplicate id \(.[0])" ),
  ( [(.nodes // [])[].id] | group_by(.)[] | select(length > 1) | "duplicate id \(.[0])" ),
  ( (.zones // [])[] | select(.role | among(["bf", "mm", "net", "cloud", "dev", "lab"]) | not)
      | "zone \(.id): unknown role \(.role)" ),
  ( (.zones // []) as $Z | (.nodes // [])[] | . as $n
      | ([$Z[] | select(.id == $n.zone)][0]) as $z
      | if $z == null then "node \($n.id): unknown zone \($n.zone)"
        elif ($n.x < $z.x or $n.y < $z.y or ($n.x + $n.w) > ($z.x + $z.w) or ($n.y + $n.h) > ($z.y + $z.h))
          then "node \($n.id) lies outside zone \($z.id)"
        else empty end ),
  ( (.nodes // [])[] | select(.st | among(["ok", "check", "hold", "warn", "decide"]) | not)
      | "node \(.id): unknown status \(.st)" ),
  ( (.nodes // [])[] | select(((.s // "") | length) > 60) | "node \(.id): subtitle over 60 characters" ),
  ( (.health_jobs // {}) | keys[] | select(idok | not) | "bad health job name \(tojson)" ),
  ( (.health_jobs // {}) as $H | (.nodes // [])[] | . as $n | (.health // [])[] | sub("@.*$"; "") as $j
      | select($H | has($j) | not) | "node \($n.id): health job \($j) is not in health_jobs" ),
  ( [(.nodes // [])[].id] as $ids | (.edges // [])[] | . as $e
      | if ($e | type) != "array" or ($e | length) < 3 then "edge \($e | tojson): use [from, to, category, label]"
        elif ($e[0] | among($ids) | not) then "edge \($e[0])→\($e[1]): unknown node \($e[0])"
        elif ($e[1] | among($ids) | not) then "edge \($e[0])→\($e[1]): unknown node \($e[1])"
        elif ($e[2] | among(["inf", "sync", "ctl", "msg"]) | not) then "edge \($e[0])→\($e[1]): unknown category \($e[2])"
        else empty end ),
  ( (.zones // [])[] | select(.host != null) | select(.host | idok | not) | "zone \(.id): bad host name" ),
  ( (.zones // []) as $Z | (.nodes // [])[] | . as $n | (.expect // [])[] | . as $e
      | if test("^(apps|services|models|routes)\\.[a-z0-9-]+(@[A-Za-z0-9-]+)? (installed|absent|running|stopped|present|[0-9]+)$") | not
          then "node \($n.id): expect \($e | tojson): use an item and installed, absent, running, stopped, present or a port"
        elif (test("@") | not) and ([$Z[] | select(.id == $n.zone) | .host][0] == null)
          then "node \($n.id): expect \($e | tojson): its zone has no host, so add @host"
        else empty end ),
  ( (.timeline.skip_topics // [])[]
      | select(if type == "string" then (test("^[A-Za-z0-9-]+$") | not) else true end)
      | "skip topic \(tojson): use letters, digits and dashes" ),
  ( (.nodes // []) as $N | [range(0; $N | length)] as $r | $r[] as $i | $r[] as $j | select($i < $j)
      | $N[$i] as $a | $N[$j] as $b
      | select($a.x < $b.x + $b.w and $b.x < $a.x + $a.w and $a.y < $b.y + $b.h and $b.y < $a.y + $a.h)
      | "nodes \($a.id) and \($b.id) overlap" );
[shape] as $s | if ($s | length) > 0 then $s[0] else ([errs] | .[0] // empty) end'

problem=$(printf '%s' "$json" | jq -r "$VALIDATE" 2>&1) || fail "invalid inventory: $(printf '%s' "$problem" | head -n 1 | cut -c1-200)"
[ -n "$problem" ] && fail "$problem"

# ---------- 2. Automatic parts ----------
# shellcheck disable=SC2088  # the "~" patterns are literal on purpose: they match inventory text
expand() { case "$1" in "~") printf '%s' "$SHOME" ;; "~/"*) printf '%s/%s' "$SHOME" "${1#\~/}" ;; *) printf '%s' "$1" ;; esac; }

# health_json: one object per log of each job in health_jobs (the daily health report's rules):
# FAIL or ROLLBACK -> warn, WARN -> check, older than the job's limit (hours; 0 = never) -> check,
# a last line without a readable timestamp -> check. WAIT and anything else -> ok.
TS_RE='^[0-9]{4}-[0-9]{2}-[0-9]{2}T[0-9]{2}:[0-9]{2}:[0-9]{2}[+-][0-9]{4}$'
health_json() {
  local job limit f base host last first ts lvl why late
  while IFS=$(printf '\t') read -r job limit; do
    for f in "$SHOME/ai/notes/health/$job"-*.log; do
      [ -e "$f" ] || continue
      base=$(basename "$f" .log); host=${base#"$job"-}
      # The same last line the daily health report reads (tail -n 1, blank lines included).
      last=$(tail -n 1 "$f" | cut -c1-300)
      first=${last%% *}; ts=""
      if [[ $first =~ $TS_RE ]] && [ "$first" != "$last" ] && [ -n "${last#* }" ]; then
        ts=$(date -j -f '%Y-%m-%dT%H:%M:%S%z' "$first" +%s 2>/dev/null) || ts=""
      fi
      lvl=ok; why=""; late=false
      if [ -z "$ts" ]; then
        lvl=check; why=unreadable
      else
        # Like the report: FAIL or ROLLBACK anywhere in the line, or as the level word.
        case "$last" in
          *" FAIL "*|*" ROLLBACK "*|*" FAIL"|*" ROLLBACK") lvl=warn; why=fail ;;
          *" WARN "*|*" WARN") lvl=check; why=warn ;;
        esac
        if [ "$limit" -gt 0 ] && [ $((NOW - ts)) -gt $((limit * 3600)) ]; then
          late=true; [ "$lvl" = ok ] && { lvl=check; why=late; }
        fi
      fi
      jq -n -c --arg job "$job" --arg host "$host" --arg lvl "$lvl" --arg why "$why" --arg line "$last" \
        --argjson late "$late" --argjson age "$(( ts ? (NOW - ts) / 3600 : 0 ))" --argjson limit "$limit" \
        '{job: $job, host: $host, level: $lvl, why: $why, line: $line, late: $late, age_h: $age, limit_h: $limit}'
    done
  done < <(printf '%s' "$json" | jq -r '(.health_jobs // {}) | to_entries[] | "\(.key)\t\(.value)"')
}

# timeline_json: merged pull requests in timeline.repos, session summaries in timeline.notes and
# the hand-written highlights in "changes", from the last timeline.days days, one entry each.
timeline_json() {
  local days since sinceday r path notes f name topic title
  days=$(printf '%s' "$json" | jq -r '.timeline.days // 21')
  since=$((NOW - days * 86400)); sinceday=$(date -j -r "$since" +%Y-%m-%d)
  while IFS= read -r r; do
    path=$(expand "$r")
    git -C "$path" rev-parse --git-dir >/dev/null 2>&1 || { echo "FAIL timeline repo not found: $r"; return; }
    git -C "$path" log --merges --first-parent main --since="@$since" --format='%cs%x1f%s%x1f%b%x1e' 2>/dev/null |
      jq -R -s -c --arg repo "$(basename "$path")" '
        split("\u001e")[] | ltrimstr("\n") | select(test("\\S")) | split("\u001f")
        | {date: .[0], kind: "pr", repo: $repo,
           num: ((.[1] | capture("#(?<n>[0-9]+)").n | tonumber) // null),
           title: ((.[2] // "") | split("\n") | map(select(test("\\S"))) | .[0] // null)}
        | .title //= "(no title)"' || { echo "FAIL timeline: could not read git history in $r"; return; }
  done < <(printf '%s' "$json" | jq -r '.timeline.repos // [] | .[]')
  notes=$(expand "$(printf '%s' "$json" | jq -r '.timeline.notes // "~/ai/notes"')")
  if [ -d "$notes" ]; then
    for f in "$notes"/[0-9][0-9][0-9][0-9]-[0-9][0-9]-[0-9][0-9]-session-summary-*.md; do
      [ -e "$f" ] || continue
      name=$(basename "$f" .md)
      case "$name" in *"(conflicted)"*|*.sync-conflict-*|*" "*) continue ;; esac
      topic=${name#????-??-??-session-summary-}
      printf '%s' "$json" | jq -e --arg t "$topic" '(.timeline.skip_topics // []) | index($t)' >/dev/null && continue
      [ "${name:0:10}" \< "$sinceday" ] && continue
      title=$(head -n 1 "$f" | sed -E 's/^#+[[:space:]]*//' | cut -c1-140)
      jq -n -c --arg d "${name:0:10}" --arg t "${title:-$topic}" '{date: $d, kind: "summary", title: $t}'
    done
  fi
  printf '%s' "$json" | jq -c --arg s "$sinceday" \
    '(.changes // [])[] | select(.date >= $s) | {date, kind: "highlight", title, items: (.items // [])}'
}

# facts_json: one object per machine that a box or zone names: its newest report from the branch
# facts of the stack-map clone. A missing or damaged report is a finding, never a build failure.
# The report is data from a machine: only the known sections are kept, and text is cut short.
facts_json() {
  local repo limit host raw j at t state
  repo=$(expand "$(printf '%s' "$json" | jq -r '.facts.repo // "~/dev/stack-map"')")
  limit=$(printf '%s' "$json" | jq -r '.facts.stale_hours // 72')
  while IFS= read -r host; do
    [ -n "$host" ] || continue
    state=ok; j=""; t=0
    raw=$(git -C "$repo" show "origin/facts:machines/$host.yaml" 2>/dev/null | head -c 100000)
    if [ -z "$raw" ]; then state=missing
    else
      j=$(printf '%s\n' "$raw" | yq -o=json -I=0 '.' 2>/dev/null | jq -c --arg h "$host" '
        def flag($k): if type == "object" and (.[$k] | type) == "boolean" then .[$k] else null end;
        select(type == "object" and .host == $h and (.reported_at | type) == "string")
        | {at: .reported_at[0:30], os: ((.os // {}) | if type == "object" then "\(.name // "") \(.version // "")"[0:60] else "" end),
           items: ([ ((.apps // {}) | objects | to_entries[] | {key: "apps.\(.key)", value: {is: (if (.value | flag("installed")) == null then null elif .value.installed then "installed" else "absent" end), version: ((.value | objects | .version // "") | tostring | .[0:40])}}),
             ((.services // {}) | objects | to_entries[] | {key: "services.\(.key)", value: {is: (if (.value | flag("running")) == null then null elif .value.running then "running" else "stopped" end)}}),
             ((.models // {}) | objects | to_entries[] | {key: "models.\(.key)", value: {is: (if (.value | flag("present")) == null then null elif .value.present then "present" else "absent" end)}}),
             ((.routes // {}) | objects | to_entries[] | {key: "routes.\(.key)", value: {is: (.value | objects | .port // null | if type == "number" then tostring else null end)}}) ] | from_entries)}' 2>/dev/null)
      at=$(printf '%s' "$j" | jq -r '.at // empty' 2>/dev/null)
      if [[ "$at" =~ $TS_RE ]]; then t=$(date -j -f '%Y-%m-%dT%H:%M:%S%z' "$at" +%s 2>/dev/null || echo 0); fi
      if [ -z "$j" ] || [ "$t" -eq 0 ]; then state=unreadable; j=""
      elif [ $((NOW - t)) -gt $((limit * 3600)) ]; then state=stale; fi
    fi
    jq -n -c --arg host "$host" --arg state "$state" --argjson t "$t" --argjson r "${j:-null}" \
      '{host: $host, state: $state, epoch: $t, at: ($r.at // ""), os: ($r.os // ""), items: ($r.items // {})}'
  done < <(printf '%s' "$json" | jq -r '[((.zones // [])[] | .host // empty),
      ((.nodes // [])[] | (.expect // [])[] | select(test("@")) | capture("@(?<h>[A-Za-z0-9-]+)").h)] | unique[]')
}

health=$(health_json | jq -s -c '.') || fail "could not read the health logs"
facts='[]'
if printf '%s' "$json" | jq -e '.facts != null' >/dev/null; then
  facts=$(facts_json | jq -s -c '.') || fail "could not read the facts"
fi
tl=$(timeline_json)
fline=$(printf '%s\n' "$tl" | grep -m 1 '^FAIL ' || true)
[ -n "$fline" ] && fail "${fline#FAIL }"
weeks=$(printf '%s\n' "$tl" | { grep -v '^$' || true; } | jq -s -c '
  def monday: (. + "T00:00:00Z" | fromdateiso8601) as $t | ($t - ((((($t / 86400) | floor) + 3) % 7) * 86400)) | strftime("%Y-%m-%d");
  def rank: {"highlight": 0, "summary": 1, "pr": 2}[.kind];
  map(. + {week: (.date | monday)}) | group_by(.week) | map({week: .[0].week,
    items: (sort_by(.date) | reverse | sort_by(rank) | map(del(.week)))}) | sort_by(.week) | reverse') ||
  fail "could not build the timeline"

setup='{"parts":[]}'
if [ -n "$SETUP_JSON" ] && [ -s "$SETUP_JSON" ]; then setup=$(cat "$SETUP_JSON"); fi
problem=$(jq -r -n --argjson i "$json" --argjson s "$setup" '
  if ($s.parts | length) == 0 then empty else
  [$s.parts[].id] as $ids | [$i.nodes[] | . as $n | (.covers // [])[] | select(. as $c | $ids | index($c) | not)
    | "node \($n.id): covers unknown Setup Map part \(.)"] | .[0] // empty end') || fail "could not read the Setup Map inventory"
[ -n "$problem" ] && fail "$problem"

# A node's health entry is "job" (every machine's log of that job) or "job@host" (one machine's).
auto=$(jq -n -c --argjson i "$json" --argjson h "$health" --argjson w "$weeks" --argjson s "$setup" --argjson F "$facts" '
  # A health entry is "job" (the log of every machine) or "job@host" (one machine only).
  def matches($entries): .job as $j | .host as $o | $entries | any(. == $j or . == "\($j)@\($o)");
  def nolog: . as $e | [$h[] | select([$e] as $one | matches($one))] | length == 0;
  def text: "\(.job) (\(.host)): " + (if .why == "late" then "last ran \(.age_h)h ago (expected within \(.limit_h)h)"
    elif .why == "unreadable" then "unreadable last line: \(.line)"
    else (.line | sub("^[^ ]+ "; "")) end) | .[0:140];
  # Each expect line becomes {item, host, want, got, version, ok}; ok is null when it was not judged.
  ([$F[] | {key: .host, value: .}] | from_entries) as $by
  | ([$i.nodes[] | . as $n | select((.expect // []) | length > 0)
      | {key: .id, value: [.expect[] | capture("^(?<item>[^@ ]+)(@(?<host>[^ ]+))? (?<want>.+)$")
          | .host = (.host // ([$i.zones[] | select(.id == $n.zone) | .host][0])) | . as $x
          | $by[$x.host] as $r | ($r.items[$x.item] // null) as $v
          | {item, host, want, got: ($v.is // null), version: ($v.version // ""),
             ok: (if ($r.state // "missing") != "ok" then null else (($v.is // "") == $x.want) end)}]}]
     | from_entries) as $nf
  | (if $i.facts == null then {} else $nf end) as $nf
  | [$i.nodes[] | . as $n | ($nf[$n.id] // [])[] | select(.ok == false)
      | {node: $n.id, text: "\($n.t): \(.item | sub("^[a-z]+\\."; "")) should be \(.want), but \(if .got == null then "it is not in the report" else "the machine reports \(.got)" end)"}] as $drift
  | [$F[] | select(.state != "ok") | . as $m | ([$i.zones[] | select(.host == $m.host) | .title][0] // $m.host) as $t
      | {host, text: (if .state == "stale" then "\($t): the last report is from \(.at[0:10])" elif .state == "missing" then "\($t): no report found" else "\($t): the report is not readable" end)}] as $stale
  | {health: $h,
   facts: {on: ($i.facts != null), stale_hours: ($i.facts.stale_hours // 72),
     hosts: [$F[] | . as $m | {host, state, epoch, at, os, name: ([$i.zones[] | select(.host == $m.host) | .title][0] // $m.host)}]},
   node_facts: $nf, drift: $drift, stale: $stale,
   node_status: ([$i.nodes[] | select(.health) | . as $n | [$h[] | select(matches($n.health))] as $hs
     | [$n.health[] | select(nolog)] as $miss
     | select(($hs | length) + ($miss | length) > 0)
     | {key: $n.id, value: ({lines: ([$hs[] | "Last run, \(.job) (\(.host)): \(.line | .[0:200])"]
           + [$miss[] | "No health log found for \(.)"])}
         + (if any($hs[]; .level == "warn") then {st: "warn"}
            elif any($hs[]; .level == "check") or ($miss | length) > 0 then {st: "check"} else {} end))}]
     | from_entries),
   checks: ([$h[] | select(.level != "ok") | {job, host, text: text}]
     + ([$i.nodes[] | (.health // [])[] | select(nolog)] | unique
        | map({job: ., host: "", text: "\(.): no health log found"}))),
   weeks: $w,
   offmap: ([($i.nodes[] | (.covers // [])[]), ($i.not_shown // [])[]] as $c
     | [$s.parts[] | select(.id as $p | $c | index($p) | not) | {id, name}])}
  | reduce .drift[] as $d (.; .node_status[$d.node] |= ((. // {}) | if .st == "warn" then . else .st = "check" end))') ||
  fail "could not combine the automatic data"

counts=$(jq -r -n --argjson i "$json" --argjson a "$auto" \
  '"nodes=\($i.nodes | length) edges=\($i.edges // [] | length) offmap=\($a.offmap | length) checks=\($a.checks | length)"
   + (if $a.facts.on then " drift=\($a.drift | length) stale=\($a.stale | length)" else "" end)')
rc=0
differ=$(printf '%s' "$auto" | jq '(.drift | length) + (.stale | length)')
differ_before=$(cat "$STATE/differ.count" 2>/dev/null || echo 0)
[ "$differ" -gt 0 ] && rc=3
[ "$(printf '%s' "$auto" | jq '.offmap | length')" -gt 0 ] && rc=3

# ---------- 3. Rebuild only when something changed ----------
sum=$( { printf '%s\n' "$json" "$auto"; cat "$TEMPLATE"; } | shasum -a 256 | cut -d' ' -f1)
action=rebuilt
if [ "$FORCE" -eq 0 ] && [ -s "$SITE/index.html" ] && [ "$(cat "$STATE/inputs.sha" 2>/dev/null)" = "$sum" ]; then
  action=unchanged
else
  # Every "<" in the data is written as \u003c, so no text in the inventory can end the <script>.
  data="$STATE/data.js"
  jq -c -n --arg g "$(date +%Y-%m-%dT%H:%M:%S%z)" --argjson inv "$json" --argjson a "$auto" \
    '{generated: $g, inv: $inv, auto: $a}' | sed 's/</\\u003c/g' > "$data" ||
    fail "could not write $data"
  tmp="$SITE/.index.tmp"
  awk 'FNR == NR { d = d $0; next }
       /^[ \t]*\/\*__SYSTEM_MAP_DATA__\*\/[ \t]*$/ { print "window.SYSTEM_MAP = " d ";"; found = 1; next }
       { print }
       END { if (!found) exit 3 }' "$data" "$TEMPLATE" > "$tmp" ||
    fail "the template has no /*__SYSTEM_MAP_DATA__*/ line"

  # Check the result before it goes live.
  size=$(wc -c < "$tmp" | tr -d ' ')
  [ "$size" -ge 1024 ] && [ "$size" -le 5242880 ] || fail "built page has an odd size ($size bytes)"
  grep -q 'window.SYSTEM_MAP = {' "$tmp" || fail "built page has no data"
  grep -q '</html>' "$tmp" || fail "built page is cut short (no </html>)"
  while IFS= read -r id; do
    grep -qF "\"$id\"" "$tmp" || fail "built page is missing node $id"
  done < <(printf '%s' "$json" | jq -r '.nodes[].id')

  if [ -f "$SITE/index.html" ]; then
    cp -p "$SITE/index.html" "$SITE/index.prev.html" || fail "could not keep the previous page"
  fi
  mv "$tmp" "$SITE/index.html" || fail "could not swap in the new page"
  printf '%s\n' "$sum" > "$STATE/inputs.sha"
fi

# ---------- 4. Offline copy in the AI-Vault ----------
note=""
vdir=$(dirname "$VAULT_COPY")
if [ ! -d "$vdir" ]; then
  rc=3; note=" ; vault copy skipped ($vdir missing)"
elif ! cmp -s "$SITE/index.html" "$VAULT_COPY"; then
  if ! { cp "$SITE/index.html" "$VAULT_COPY.tmp" && mv "$VAULT_COPY.tmp" "$VAULT_COPY"; }; then
    rc=3; note=" ; vault copy failed"
  fi
fi

if [ "$differ" -gt "${differ_before:-0}" ] 2>/dev/null; then
  notify "System map" "$differ to look at: $(printf '%s' "$auto" | jq -r '[.drift[].text, .stale[].text] | .[:2] | join("; ")')"
fi
printf '%s\n' "$differ" > "$STATE/differ.count"
[ -e "$STATE/last.fail" ] && mv "$STATE/last.fail" "$STATE/last.fail.cleared"
out "$action $counts$note"
exit "$rc"
