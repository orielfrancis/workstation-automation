#!/bin/bash
# setup-map-build.sh - hourly build of the Setup Map page (Mac Mini).
#
# The Setup Map is a private, interactive page that shows how the AI stack connects: where each
# part runs, what it talks to, and where things end up. Its source of truth is an inventory file
# in the private stack-map repo (shared/setup-map.yaml). This script:
#   0. pulls the stack-map clone (fast-forward only, read-only deploy key). If that fails, it
#      builds from the last good copy and the log line says WARN,
#   1. converts the inventory from YAML to JSON (yq) and checks it (every id unique, every
#      reference known, every journey says where it lands),
#   2. runs a read-only drift check: things found on the machines that the inventory does not
#      describe ("unmapped"), and inventory parts that are no longer found ("missing"),
#   3. puts the data into the page template and checks the result,
#   4. only then swaps it in (the previous page is kept as index.prev.html) and copies it into
#      the AI-Vault for offline reading.
#   5. then runs system-map-build.sh, which builds the System Map page the same way, and adds
#      its result to this run's log line (an error in one map never blocks the other),
#   6. then runs network-map-build.py in the same way for the Network Map page,
#   7. firewall-map-build.py for the Firewall Map page, and notes-map-build.py for the Notes Map page.
# If any check fails the old page stays live. Nothing outside its own output folders is changed.
# It rebuilds only when the inventory, template or drift result changed (--force always does).
#
# Usage:   setup-map-build.sh [--force]    (launchd com.oriel.setup-map-build, hourly)
# Install: ~/ai/sysadmin/setup-map/setup-map-build.sh and template.html (deployed by auto-deploy)
# Output:  ~/ai/setup-map/site/index.html (served by com.oriel.setup-map-serve on 127.0.0.1:8787,
#          which Tailscale Serve forwards to the tailnet at /map), index.prev.html,
#          and a copy at ~/syncshared/AI-Vault/10-AI-Stack/setup-map.html
# Log:     ~/ai/notes/health/setup-map-<host>.log, one line per run:
#            OK rebuilt|unchanged parts=N journeys=N unmapped=N missing=N
#            WARN ... (unmapped or missing above 0, the vault copy was skipped, or the page
#                     server did not answer)
#            FAIL <reason> (old page kept)
#          " ; data=<commit>" names the stack-map commit the pages were built from.
# Alerts:  a notice on FAIL (not repeated while the same FAIL repeats), when the number of
#          unmapped things goes up, when the page server stops answering (once per outage), and
#          when the pull fails: on the second network failure in a row, at once for anything else.
# Test overrides: SM_INVENTORY, SM_TEMPLATE, SM_SITE, SM_VAULT_COPY, SM_STATE, SM_LOG,
#          SM_NOTIFY (command called with TITLE MESSAGE), SM_HOME (root of the drift sources),
#          SM_SERVE_URL (page-server address to check; empty skips the check),
#          SM_SYSTEM_SCRIPT (the System Map build; empty skips it),
#          SM_NETWORK_SCRIPT (the Network Map build; empty skips it; a preview skips it by default),
#          SM_FIREWALL_SCRIPT (the Firewall Map build; the same rules as SM_NETWORK_SCRIPT),
#          SM_NOTES_SCRIPT (the Notes Map build; the same rules as SM_NETWORK_SCRIPT),
#          SM_REPO (the stack-map clone; empty skips the pull, and so does setting SM_INVENTORY).
#          Tests: mac/tests/setup-map-build.test.sh
# Exit:    0 on OK and WARN, 1 on FAIL.
# macOS system bash 3.2: no mapfile, no associative arrays.

set -u
set -o pipefail
export PATH="/opt/homebrew/bin:/usr/local/bin:/usr/bin:/bin"

HERE=$(cd "$(dirname "$0")" && pwd)
# A preview (SM_INVENTORY set) never pulls, unless SM_REPO is set as well.
if [ -n "${SM_INVENTORY:-}" ]; then REPO="${SM_REPO-}"; else REPO="${SM_REPO-$HOME/dev/stack-map}"; fi
INV="${SM_INVENTORY:-$REPO/shared/setup-map.yaml}"
TEMPLATE="${SM_TEMPLATE:-$HERE/template.html}"
SITE="${SM_SITE:-$HOME/ai/setup-map/site}"
VAULT_COPY="${SM_VAULT_COPY:-$HOME/syncshared/AI-Vault/10-AI-Stack/setup-map.html}"
STATE="${SM_STATE:-$HOME/ai/setup-map/state}"
LOG="${SM_LOG:-$HOME/ai/notes/health/setup-map-$(hostname -s).log}"
NOTIFY="${SM_NOTIFY:-notify_osascript}"
SHOME="${SM_HOME:-$HOME}"
SERVE_URL="${SM_SERVE_URL-http://127.0.0.1:8787/}"   # set it empty to skip the page-server check
SYSTEM_SCRIPT="${SM_SYSTEM_SCRIPT-$HERE/system-map-build.sh}"   # empty skips the System Map stage
NETWORK_SCRIPT="${SM_NETWORK_SCRIPT-$HERE/network-map-build.py}"   # empty skips the Network Map stage
FIREWALL_SCRIPT="${SM_FIREWALL_SCRIPT-$HERE/firewall-map-build.py}"   # empty skips the Firewall Map stage
NOTES_SCRIPT="${SM_NOTES_SCRIPT-$HERE/notes-map-build.py}"   # empty skips the Notes Map stage
FORCE=0; FORCE_ARG=""
[ "${1:-}" = "--force" ] && { FORCE=1; FORCE_ARG="--force"; }
mkdir -p "$(dirname "$LOG")"

log() { printf '%s %s\n' "$(date +%Y-%m-%dT%H:%M:%S%z)" "$1" >> "$LOG"; }
notify_osascript() {
  osascript -e 'on run argv' -e 'display notification (item 2 of argv) with title (item 1 of argv)' \
    -e 'end run' "$1" "$2" >/dev/null 2>&1 || true
}
notify() { "$NOTIFY" "$1" "$2" >/dev/null 2>&1 || true; }
# pull_stage: bring the stack-map clone up to date. It never commits, pushes, merges or repairs: a
# clone that can't be fast-forwarded stays as it is. Sets PULL_NOTE and PULL_WARN (0 or 1).
PULL_NOTE=""; PULL_WARN=0
pull_problem() {  # pull_problem REASON [network]: note it; notify once per problem
  local prev
  PULL_WARN=1; PULL_NOTE=" ; pull failed, built from the last copy: $1"
  prev=$(cat "$STATE/pull.problem" 2>/dev/null)
  if [ "${2:-}" = network ]; then
    # Quiet the first time; a notice on the second failure in a row, then quiet again.
    case "$prev" in
      network1) notify "Setup map" "The stack-map pull failed twice in a row: $1. The pages use the last copy. See $LOG"
                echo network2 > "$STATE/pull.problem" ;;
      network2) ;;
      *) echo network1 > "$STATE/pull.problem" ;;
    esac
  elif [ "$prev" != "$1" ]; then
    notify "Setup map" "The stack-map pull needs you: $1. The pages use the last copy. See $LOG"
    printf '%s\n' "$1" > "$STATE/pull.problem"
  fi
}
pull_stage() {
  local branch out
  [ -n "$REPO" ] || return 0
  mkdir -p "$STATE"
  if [ ! -d "$REPO/.git" ]; then pull_problem "no clone at $REPO"; return 0; fi
  branch=$(git -C "$REPO" symbolic-ref --short HEAD 2>/dev/null)
  if [ "$branch" != "main" ]; then
    pull_problem "the clone is on branch ${branch:-(none)}, not main"
  elif [ -n "$(git -C "$REPO" status --porcelain --untracked-files=no 2>&1)" ]; then
    pull_problem "the clone has local changes, but it is pull-only"
  elif ! out=$(GIT_TERMINAL_PROMPT=0 GIT_SSH_COMMAND="ssh -o BatchMode=yes -o ConnectTimeout=20" \
                 git -C "$REPO" fetch -q origin 2>&1); then
    pull_problem "$(printf '%s\n' "$out" | grep -m 1 -E '^(fatal|error|ERROR|ssh):' | cut -c1-120)" network
  elif ! git -C "$REPO" merge-base --is-ancestor HEAD origin/main 2>/dev/null; then
    pull_problem "history on GitHub was rewritten, or the clone has its own commits"
  elif ! git -C "$REPO" merge -q --ff-only origin/main >/dev/null 2>&1; then
    pull_problem "git could not fast-forward the clone"
  else
    : > "$STATE/pull.problem"
  fi
  PULL_NOTE=" ; data=$(git -C "$REPO" rev-parse --short HEAD 2>/dev/null)$PULL_NOTE"
}
# system_stage: build the System Map once per run (system-map-build.sh, which swaps its own page).
# Sets SYS_NOTE (" ; <its log fragment>") and SYS_RC (0 OK, 3 WARN, 1 FAIL).
SYS_DONE=0; SYS_NOTE=""; SYS_RC=0
system_stage() {
  local frag
  [ "$SYS_DONE" -eq 1 ] && return 0
  SYS_DONE=1
  [ -n "$SYSTEM_SCRIPT" ] || return 0
  frag=$(SY_SETUP_JSON="$STATE/setup-inventory.json" /bin/bash "$SYSTEM_SCRIPT" ${FORCE_ARG:+"$FORCE_ARG"} 2>/dev/null)
  SYS_RC=$?
  frag=$(printf '%s\n' "$frag" | head -n 1)
  case "$SYS_RC" in 0|3) ;; *) SYS_RC=1 ;; esac
  [ -n "$frag" ] || { frag="system FAIL no output (exit $SYS_RC)"; SYS_RC=1; }
  SYS_NOTE=" ; $frag"
}
# network_stage: build the Network Map once per run (network-map-build.py, which swaps its own page).
# Sets NET_NOTE and NET_RC in the same way. A preview skips it, because it would ask the router.
NET_DONE=0; NET_NOTE=""; NET_RC=0
[ -n "${SM_INVENTORY:-}" ] && [ -z "${SM_NETWORK_SCRIPT:-}" ] && NETWORK_SCRIPT=""
network_stage() {
  local frag
  [ "$NET_DONE" -eq 1 ] && return 0
  NET_DONE=1
  [ -n "$NETWORK_SCRIPT" ] && [ -f "$NETWORK_SCRIPT" ] || return 0
  frag=$("$NETWORK_SCRIPT" 2>/dev/null)
  NET_RC=$?
  frag=$(printf '%s\n' "$frag" | head -n 1)
  case "$NET_RC" in 0|3) ;; *) NET_RC=1 ;; esac
  [ -n "$frag" ] || { frag="network FAIL no output (exit $NET_RC)"; NET_RC=1; }
  NET_NOTE=" ; $frag"
}
# firewall_stage: build the Firewall Map once per run (firewall-map-build.py, which swaps its own page).
# Sets FW_NOTE and FW_RC in the same way. A preview skips it, because it would try the real doors.
FW_DONE=0; FW_NOTE=""; FW_RC=0
[ -n "${SM_INVENTORY:-}" ] && [ -z "${SM_FIREWALL_SCRIPT:-}" ] && FIREWALL_SCRIPT=""
firewall_stage() {
  local frag
  [ "$FW_DONE" -eq 1 ] && return 0
  FW_DONE=1
  [ -n "$FIREWALL_SCRIPT" ] && [ -f "$FIREWALL_SCRIPT" ] || return 0
  frag=$("$FIREWALL_SCRIPT" 2>/dev/null)
  FW_RC=$?
  frag=$(printf '%s\n' "$frag" | head -n 1)
  case "$FW_RC" in 0|3) ;; *) FW_RC=1 ;; esac
  [ -n "$frag" ] || { frag="firewall FAIL no output (exit $FW_RC)"; FW_RC=1; }
  FW_NOTE=" ; $frag"
}
# notes_stage: build the Notes Map once per run (notes-map-build.py, which swaps its own page).
# Sets NOTES_NOTE and NOTES_RC in the same way. A preview skips it, because it would change the live page.
NOTES_DONE=0; NOTES_NOTE=""; NOTES_RC=0
[ -n "${SM_INVENTORY:-}" ] && [ -z "${SM_NOTES_SCRIPT:-}" ] && NOTES_SCRIPT=""
notes_stage() {
  local frag
  [ "$NOTES_DONE" -eq 1 ] && return 0
  NOTES_DONE=1
  [ -n "$NOTES_SCRIPT" ] && [ -f "$NOTES_SCRIPT" ] || return 0
  frag=$("$NOTES_SCRIPT" 2>/dev/null)
  NOTES_RC=$?
  frag=$(printf '%s\n' "$frag" | head -n 1)
  case "$NOTES_RC" in 0|3) ;; *) NOTES_RC=1 ;; esac
  [ -n "$frag" ] || { frag="notes FAIL no output (exit $NOTES_RC)"; NOTES_RC=1; }
  NOTES_NOTE=" ; $frag"
}
fail() {  # fail REASON: log, notify unless the previous run failed the same way, exit 1
  local prev
  prev=$(tail -n 1 "$LOG" 2>/dev/null | cut -d' ' -f2-)
  system_stage
  network_stage
  firewall_stage
  notes_stage
  log "FAIL $1$PULL_NOTE$SYS_NOTE$NET_NOTE$FW_NOTE$NOTES_NOTE"
  case "$prev" in "FAIL $1"|"FAIL $1 ; "*) ;; *) notify "Setup map build failed" "$1. The old page stays live. See $LOG" ;; esac
  exit 1
}

# One jq program that prints the first problem in the inventory, or nothing.
VALIDATE='
def has_in($l): . as $x | $l | any(. == $x);
def arr(f): (f // []) | if type == "array" then .[] else empty end;
def notlist(f): (f != null) and ((f | type) != "array");
. as $r
| if ($r | type) != "object" then "the file is not a map of sections (zones, places, parts, ...)" else
  [ ("zones","places","parts","connections","journeys","ignore") as $k
      | select(notlist($r[$k])) | "section \($k) must be a list" ] as $sections
  | if ($sections | length) > 0 then $sections[0] else
  ([arr($r.zones)] | map(.id)) as $zones
  | ([arr($r.places)] | map(.id)) as $places
  | ([arr($r.parts)] | map(.id)) as $parts
  | ([arr($r.connections)] | map(.id)) as $conns
  | ($zones + $places + $parts + $conns + ([arr($r.journeys)] | map(.id))) as $ids
  | [
      ($ids | map(select(. == null or . == "")) | if length > 0 then "an entry has no id" else empty end),
      ($ids[] | select(. != null and . != "") | select((type != "string") or (test("^[A-Za-z0-9._-]+$") | not))
        | "bad id \(tojson): use only letters, digits, dots, dashes and underscores"),
      ($ids | map(select(. != null)) | group_by(.) | map(select(length > 1) | .[0]) | .[] | "duplicate id \(.)"),
      (arr($r.parts) | select(notlist(.match)) | "part \(.id): match must be a list"),
      (arr($r.parts) | select(notlist(.backup_to)) | "part \(.id): backup_to must be a list"),
      (arr($r.journeys) | select(notlist(.lands_in)) | "journey \(.id): lands_in must be a list"),
      (arr($r.journeys) | select(notlist(.steps)) | "journey \(.id): steps must be a list"),
      (arr($r.places) | select(.zone | has_in($zones) | not) | "place \(.id): unknown zone \(.zone)"),
      (arr($r.parts) | select(.place | has_in($places) | not) | "part \(.id): unknown place \(.place)"),
      (arr($r.parts) | select(.kind | has_in(["agent","store","automation","service","rule"]) | not)
        | "part \(.id): unknown kind \(.kind)"),
      (arr($r.parts) | . as $p | arr(.backup_to) | select(has_in($parts) | not)
        | "part \($p.id): backup_to unknown part \(.)"),
      (arr($r.connections) | . as $c | (.from, .to) | select(has_in($parts) | not)
        | "connection \($c.id): unknown part \(.)"),
      (arr($r.connections) | select(.type | has_in(["sync","ai","backup","git","message","publish","deploy","rule"]) | not)
        | "connection \(.id): unknown type \(.type)"),
      (arr($r.journeys) | select(.lands_in == null or .lands_in == []) | "journey \(.id) has no lands_in"),
      (arr($r.journeys) | . as $j | arr(.lands_in) | select(has_in($parts) | not)
        | "journey \($j.id): lands_in unknown part \(.)"),
      (arr($r.journeys) | . as $j | arr(.steps) | select(.part != null and (.part | has_in($parts) | not))
        | "journey \($j.id): step with unknown part \(.part)"),
      (arr($r.journeys) | . as $j | arr(.steps) | select(.via != null and (.via | has_in($conns) | not))
        | "journey \($j.id): step with unknown connection \(.via)")
    ] | .[0] // empty
  end end'

# drift_keys HOSTNAME...: print, sorted, what this machine shows (read-only):
#   launchd:<label>   ~/Library/LaunchAgents/com.oriel.*.plist
#   deployed:<path>   lines of the synced auto-deploy-*.status files (both machines)
#   log:<job>         ~/ai/notes/health/*.log, without "-<hostname>" when the hostname is known
#   obsidian:<dir>    folders in ~/obsidian
drift_keys() {
  local f base key h
  {
    for f in "$SHOME"/Library/LaunchAgents/com.oriel.*.plist; do
      [ -e "$f" ] && echo "launchd:$(basename "$f" .plist)"
    done
    for f in "$SHOME"/ai/notes/health/auto-deploy-*.status; do
      # status words as written by shared/scripts/auto-deploy.sh ("deployed" has one space)
      [ -e "$f" ] && sed -n -E 's#^(in sync|deployed|DRIFT|WOULD DEPLOY)[[:space:]]+([~/][^[:space:]]*).*$#deployed:\2#p' "$f"
    done
    for f in "$SHOME"/ai/notes/health/*.log; do
      [ -e "$f" ] || continue
      base=$(basename "$f" .log); key=$base
      for h in "$@"; do
        case "$base" in *-"$h") key=${base%-"$h"}; break ;; esac
      done
      echo "log:$key"
    done
    for f in "$SHOME"/obsidian/*/; do
      [ -d "$f" ] && echo "obsidian:$(basename "$f")"
    done
  } | sort -u
}

# drift_json INVENTORY_JSON: {"unmapped":[keys no part claims or ignores],
#                             "missing":[{"part":id,"key":key} for match keys not found]}
drift_json() {
  local hosts found
  hosts=$(printf '%s' "$1" | jq -r '.places // [] | .[].hostname // empty')
  # shellcheck disable=SC2086  # one word per hostname is intended
  found=$(drift_keys $hosts | jq -R -s -c 'split("\n") | map(select(length > 0))')
  printf '%s' "$1" | jq -c --argjson found "$found" '
    ([.parts // [] | .[] | (.match // [])[]] + (.ignore // [])) as $known
    | {unmapped: [$found[] | select(. as $k | $known | any(. == $k) | not)],
       missing: [.parts // [] | .[] | . as $p | (.match // [])[]
                 | select(. as $k | $found | any(. == $k) | not) | {part: $p.id, key: .}]}'
}

# ---------- 0. Pull the data ----------
pull_stage

# ---------- 1. Read and check the inventory ----------
[ -f "$INV" ] || fail "inventory not found: $INV"
[ -f "$TEMPLATE" ] || fail "template not found: $TEMPLATE"
command -v yq >/dev/null && command -v jq >/dev/null || fail "yq or jq is missing (brew install yq jq)"
mkdir -p "$SITE" "$STATE" || fail "cannot create $SITE or $STATE"

# One compact JSON line per YAML document; empty documents (a trailing ---) are dropped.
if ! json=$(yq -o=json -I=0 'select(. != null)' "$INV" 2>"$STATE/yq.err"); then
  fail "yaml: $(grep -m 1 -v '^$' "$STATE/yq.err" | sed "s#$INV#the inventory#" | cut -c1-200)"
fi
docs=$(printf '%s\n' "$json" | grep -c .)
[ "$docs" -eq 1 ] || fail "invalid inventory: more than one YAML document ($docs), or none (a stray --- line?)"
problem=$(printf '%s' "$json" | jq -r "$VALIDATE" 2>&1) || fail "invalid inventory: could not be read as data"
[ -z "$problem" ] || fail "invalid inventory: $problem"
printf '%s\n' "$json" > "$STATE/setup-inventory.json"   # for the System Map's cross-check

# ---------- 2. Drift check ----------
drift=$(drift_json "$json") || fail "drift check failed"
unmapped=$(printf '%s' "$drift" | jq '.unmapped | length')
before=$(cat "$STATE/unmapped.count" 2>/dev/null || echo 0)
if [ "$unmapped" -gt "${before:-0}" ] 2>/dev/null; then
  notify "Setup map" "$unmapped unmapped: $(printf '%s' "$drift" | jq -r '.unmapped[:3] | join(", ")'). Add them to shared/setup-map.yaml in stack-map (or its ignore list)."
fi
printf '%s\n' "$unmapped" > "$STATE/unmapped.count"

counts=$(printf '%s' "$json" | jq -r --argjson d "$drift" \
  '"parts=\(.parts // [] | length) journeys=\(.journeys // [] | length) unmapped=\($d.unmapped | length) missing=\($d.missing | length)"')
level=OK
case "$counts" in *"unmapped=0 missing=0") ;; *) level=WARN ;; esac

# ---------- 3. Rebuild only when something changed ----------
sum=$( { printf '%s\n' "$json" "$drift"; cat "$TEMPLATE"; } | shasum -a 256 | cut -d' ' -f1)
action=rebuilt
if [ "$FORCE" -eq 0 ] && [ -s "$SITE/index.html" ] && [ "$(cat "$STATE/inputs.sha" 2>/dev/null)" = "$sum" ]; then
  action=unchanged
else
  # Every "<" in the data is written as <, so no text in the inventory can end the <script>.
  data="$STATE/data.js"
  jq -c -n --arg g "$(date +%Y-%m-%dT%H:%M:%S%z)" --argjson inv "$json" --argjson d "$drift" \
    '{generated: $g, inventory: $inv, drift: $d}' | sed 's/</\\u003c/g' > "$data" ||
    fail "could not write $data"
  tmp="$SITE/.index.tmp"
  awk 'FNR == NR { d = d $0; next }
       /^[ \t]*\/\*__SETUP_MAP_DATA__\*\/[ \t]*$/ { print "window.SETUP_MAP = " d ";"; found = 1; next }
       { print }
       END { if (!found) exit 3 }' "$data" "$TEMPLATE" > "$tmp" ||
    fail "the template has no /*__SETUP_MAP_DATA__*/ line"

  # Check the result before it goes live.
  size=$(wc -c < "$tmp" | tr -d ' ')
  [ "$size" -ge 1024 ] && [ "$size" -le 5242880 ] || fail "built page has an odd size ($size bytes)"
  grep -q 'window.SETUP_MAP = {' "$tmp" || fail "built page has no data"
  grep -q '</html>' "$tmp" || fail "built page is cut short (no </html>)"
  while IFS= read -r id; do
    grep -qF "\"$id\"" "$tmp" || fail "built page is missing part $id"
  done < <(printf '%s' "$json" | jq -r '.parts // [] | .[].id')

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
  level=WARN; note=" ; vault copy skipped ($vdir missing)"
elif ! cmp -s "$SITE/index.html" "$VAULT_COPY"; then
  if ! { cp "$SITE/index.html" "$VAULT_COPY.tmp" && mv "$VAULT_COPY.tmp" "$VAULT_COPY"; }; then
    level=WARN; note=" ; vault copy failed"
  fi
fi

# ---------- 5. Is the page being served? ----------
# com.oriel.setup-map-serve serves the site folder on 127.0.0.1:8787 and Tailscale Serve forwards
# /map to it. Read-only check: the page must answer and carry the map data.
if [ -n "$SERVE_URL" ]; then
  # Read the whole page first: "curl | grep -q" fails under pipefail when grep stops early.
  page=$(curl -fsS -m 5 "$SERVE_URL" 2>/dev/null) || page=""
  if case "$page" in *'window.SETUP_MAP = {'*) true ;; *) false ;; esac; then
    [ -e "$STATE/serve.down" ] && mv "$STATE/serve.down" "$STATE/serve.down.cleared"
  else
    level=WARN; note="$note ; page server not answering at $SERVE_URL"
    if [ ! -e "$STATE/serve.down" ]; then
      notify "Setup map" "The page server is not answering at $SERVE_URL, so /map is down. See $LOG"
      : > "$STATE/serve.down"
    fi
  fi
fi

# ---------- 6. The System Map (same run, its own page) ----------
system_stage
case "$SYS_RC" in
  1) level=FAIL ;;
  3) [ "$level" = OK ] && level=WARN ;;
esac

# ---------- 7. The Network Map (same run, its own page) ----------
network_stage
case "$NET_RC" in
  1) level=FAIL ;;
  3) [ "$level" = OK ] && level=WARN ;;
esac

# ---------- 8. The Firewall Map (same run, its own page) ----------
firewall_stage
case "$FW_RC" in
  1) level=FAIL ;;
  3) [ "$level" = OK ] && level=WARN ;;
esac

# ---------- 9. The Notes Map (same run, its own page) ----------
notes_stage
case "$NOTES_RC" in
  1) level=FAIL ;;
  3) [ "$level" = OK ] && level=WARN ;;
esac

[ "$PULL_WARN" -eq 1 ] && [ "$level" = OK ] && level=WARN
log "$level $action $counts$note$PULL_NOTE$SYS_NOTE$NET_NOTE$FW_NOTE$NOTES_NOTE"
[ "$level" = FAIL ] && exit 1
exit 0
