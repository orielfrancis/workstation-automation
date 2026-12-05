#!/bin/bash
# system-map-build.sh - build the System Map page (Mac Mini), called by setup-map-build.sh.
#
# The System Map is the live version of the Nov 7, 2026 "AI Workstation Stack — System Map":
# a hand-placed map of the machines and services with status dots, plus the routing tiers,
# who-can-see-what, project status, a "what changed recently" timeline and the rules. Its
# hand-maintained content is an inventory in the private ai-config repo (map/system-map.yaml).
# This script:
#   1. converts the inventory from YAML to JSON (yq) and checks it (unique ids, known
#      references, every box inside its zone and not overlapping another, short subtitles),
#   2. adds the automatic parts: status from the health logs, the timeline (merged pull
#      requests and session summaries), and Setup Map parts this page does not show yet,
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
#            system rebuilt|unchanged nodes=N edges=N offmap=N checks=N[ ; note]
#            system FAIL <reason> (old page kept)
#            system skipped (no inventory)
# Exit:    0 OK, 3 WARN (skipped, offmap above 0, vault copy skipped), 1 FAIL.
# Alerts:  a notice on FAIL, not repeated while the same FAIL repeats.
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
INV="${SY_INVENTORY:-$HOME/dev/ai-config/map/system-map.yaml}"
TEMPLATE="${SY_TEMPLATE:-$HERE/system-template.html}"
SITE="${SY_SITE:-$HOME/ai/setup-map/site/system}"
VAULT_COPY="${SY_VAULT_COPY:-$HOME/syncshared/AI-Vault/10-AI-Stack/system-map.html}"
STATE="${SY_STATE:-$HOME/ai/setup-map/state/system}"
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
def shape:
  ( ["zones", "nodes", "edges", "rules", "changes", "not_shown", "start_here", "legend"][] as $k
      | select(has($k) and .[$k] != null and (.[$k] | type) != "array") | "\($k) must be a list" ),
  ( if (.nodes | type) != "array" or (.nodes | length) == 0 then "no nodes" else empty end ),
  ( if (.health_jobs // {} | type) != "object" then "health_jobs must be a map of job: hours" else empty end ),
  ( if (.timeline // {} | type) != "object" then "timeline must be a map" else empty end ),
  ( if (.timeline.skip_topics // [] | type) != "array" then "timeline.skip_topics must be a list" else empty end ),
  ( (.nodes // [])[] | select(type != "object") | "nodes must be a list of maps" );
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
  ( (.health_jobs // {}) as $H | (.nodes // [])[] | . as $n | (.health // [])[] as $j
      | select($H | has($j) | not) | "node \($n.id): health job \($j) is not in health_jobs" ),
  ( [(.nodes // [])[].id] as $ids | (.edges // [])[] | . as $e
      | if ($e | type) != "array" or ($e | length) < 3 then "edge \($e | tojson): use [from, to, category, label]"
        elif ($e[0] | among($ids) | not) then "edge \($e[0])→\($e[1]): unknown node \($e[0])"
        elif ($e[1] | among($ids) | not) then "edge \($e[0])→\($e[1]): unknown node \($e[1])"
        elif ($e[2] | among(["inf", "sync", "ctl", "msg"]) | not) then "edge \($e[0])→\($e[1]): unknown category \($e[2])"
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
auto='{"health":[],"node_status":{},"checks":[],"weeks":[],"offmap":[]}'

counts=$(jq -r -n --argjson i "$json" --argjson a "$auto" \
  '"nodes=\($i.nodes | length) edges=\($i.edges // [] | length) offmap=\($a.offmap | length) checks=\($a.checks | length)"')
rc=0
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

[ -e "$STATE/last.fail" ] && mv "$STATE/last.fail" "$STATE/last.fail.cleared"
out "$action $counts$note"
exit "$rc"
