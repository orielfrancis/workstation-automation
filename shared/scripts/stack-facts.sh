#!/bin/bash
# stack-facts.sh - report what is really installed and running on this machine (both machines).
#
# The private stack-map repo describes what the setup is meant to be (branch main). This job adds
# what each machine really has: once a night it writes machines/<host>.yaml on the branch facts.
#   1. Fetch stack-map (its own clone, with a deploy key that reaches only that repo).
#   2. Read this machine's watch list, collect/<host>.yaml, and the allowlist, schema/facts.yaml,
#      both from origin/main, where only a merged pull request can change them.
#   3. Look up only the listed items, read-only.
#   4. Refuse the result if a field is not on the allowlist, or if a value looks like a secret, an
#      address or a file path. Nothing is written in that case.
#   5. Commit and push this machine's own file, and nothing else.
# A watch list can choose only from the kinds below. It can't contain a command, and no listed
# program is ever run: versions come from file names, app bundles and package databases.
#   apps:      mac-app NAME | brew NAME | flatpak ID | rpm NAME | link PATH | file PATH
#   services:  systemd-user UNIT | systemd UNIT | launchd LABEL | process NAME | port N | container NAME
#   models:    ollama NAME          routes:  tailscale MOUNT (reports only the local port)
#
# Usage:   stack-facts.sh              (stack-facts.timer on Bluefin, launchd com.oriel.stack-facts on the Mac)
#          stack-facts.sh --dry-run    print the file that would be pushed; write nothing
# Install: ~/ai/sysadmin/stack-facts/stack-facts.sh (deployed by auto-deploy)
# Clone:   ~/.local/share/stack-facts/repo, on the branch facts (setup: README "Stack facts")
# Log:     ~/ai/notes/health/stack-facts-<host>.log, one line per run:
#            OK pushed <commit> apps=N services=N models=N routes=N
#            WARN pushed ... ; not checked: <ids>   (a tool was missing, so the item is left out)
#            FAIL <reason>
# Alerts:  a desktop notice on FAIL, and on WARN when the list of unchecked items changes.
# Test overrides: SF_REPO, SF_HOST, SF_LOG, SF_STATE, SF_NOTIFY (command called with TITLE MESSAGE),
#          SF_RETRY_WAIT (seconds between network tries). Tests: shared/tests/stack-facts.test.sh
# Exit:    0 on OK and WARN, 1 on FAIL.
# macOS system bash 3.2: no mapfile, no associative arrays.

set -u
set -o pipefail
export PATH="/opt/homebrew/bin:/home/linuxbrew/.linuxbrew/bin:/usr/local/bin:/usr/bin:/bin:/usr/sbin:/sbin"
export GIT_TERMINAL_PROMPT=0 LC_ALL=C

HOST="${SF_HOST:-$(hostname -s)}"
REPO="${SF_REPO:-$HOME/.local/share/stack-facts/repo}"
LOG="${SF_LOG:-$HOME/ai/notes/health/stack-facts-$HOST.log}"
STATE="${SF_STATE:-$HOME/.local/state/stack-facts}"
NOTIFY="${SF_NOTIFY:-notify_desktop}"
WAIT="${SF_RETRY_WAIT:-60}"
OWN="machines/$HOST.yaml"
TAB=$(printf '\t')
DRY=0; [ "${1:-}" = "--dry-run" ] && DRY=1
mkdir -p "$(dirname "$LOG")" "$STATE"

log() {
  if [ "$DRY" -eq 1 ]; then echo "$1" >&2
  else printf '%s %s\n' "$(date +%Y-%m-%dT%H:%M:%S%z)" "$1" >> "$LOG"; fi
}
notify_desktop() {
  if command -v notify-send >/dev/null 2>&1; then
    notify-send -u critical -a "Stack facts" "$1" "$2" 2>/dev/null || true
  elif command -v osascript >/dev/null 2>&1; then
    osascript -e 'on run argv' -e 'display notification (item 2 of argv) with title (item 1 of argv)' \
      -e 'end run' "$1" "$2" >/dev/null 2>&1 || true
  fi
}
notify() { [ "$DRY" -eq 1 ] || "$NOTIFY" "$1" "$2" >/dev/null 2>&1 || true; }
fail() { log "FAIL $1"; notify "Stack facts failed on $HOST" "$1. See $LOG"; exit 1; }
g() { git -C "$REPO" "$@"; }

# ---------- 1. Fetch ----------
[[ "$HOST" =~ ^[A-Za-z0-9][A-Za-z0-9-]{0,62}$ ]] || fail "odd host name"
command -v yq >/dev/null && command -v jq >/dev/null || fail "yq or jq is missing (brew install yq jq)"
[ -d "$REPO/.git" ] || fail "no clone at $REPO"
[ "$(g symbolic-ref --short HEAD 2>/dev/null)" = facts ] || fail "the clone is not on the branch facts"
others=$(g status --porcelain --untracked-files=no | cut -c4- | grep -vxF "$OWN" | head -n 1)
[ -z "$others" ] || fail "the clone has changes outside $OWN"

NET_ERR=""
try_net() {  # try_net COMMAND...: up to 3 tries; the last error goes to NET_ERR
  local n=1 out
  while :; do
    if out=$("$@" 2>&1); then return 0; fi
    NET_ERR=$(printf '%s\n' "$out" | grep -m 1 -E 'fatal:|error:|ERROR:|rejected|ssh:' | cut -c1-140)
    [ "$n" -ge 3 ] && return 1
    n=$((n + 1)); sleep "$WAIT"
  done
}
try_net g fetch -q origin || fail "git fetch: $NET_ERR"
# The own file is rebuilt below, so what an unfinished run left behind is dropped.
g reset -q; g checkout -q -- . 2>/dev/null
g rebase -q origin/facts >/dev/null 2>&1 ||
  { g rebase --abort >/dev/null 2>&1; fail "the clone does not fit on origin/facts"; }

# ---------- 2. Watch list and allowlist, from main ----------
from_main() {  # from_main FILE: the file as one line of JSON; nothing if it is missing or empty
  g show "origin/main:$1" 2>/dev/null | yq -o=json -I=0 'select(. != null)' 2>/dev/null
}
list=$(from_main "collect/$HOST.yaml"); [ -n "$list" ] || fail "no readable watch list collect/$HOST.yaml on main"
schema=$(from_main schema/facts.yaml); [ -n "$schema" ] || fail "no readable allowlist schema/facts.yaml on main"
items=$(printf '%s' "$list" | jq -r '
  . as $l | ("apps","services","models","routes") as $s | ($l[$s] // {}) | to_entries[]
  | [$s, .key, (.value.kind // "" | tostring), (.value.name // "" | tostring)] | @tsv' 2>/dev/null) ||
  fail "the watch list has the wrong shape"
bad=$(printf '%s\n' "$items" | awk -F'\t' '
  NF && ($2 !~ /^[a-z0-9][a-z0-9-]*$/ || $4 !~ /^[A-Za-z0-9~\/][A-Za-z0-9 ~._@()+:\/-]*$/ || $4 ~ /\.\./) {print $2; exit}')
[ -z "$bad" ] || fail "watch list: bad id or name at $bad"

# ---------- 3. Look up the items (read-only) ----------
have() { command -v "$1" >/dev/null 2>&1; }
# shellcheck disable=SC2088  # a literal "~/" from the watch list is meant here
home() { case "$1" in "~/"*) printf '%s' "$HOME/${1#"~/"}" ;; *) printf '%s' "$1" ;; esac; }
row() { printf '%s\t%s\t%s\t%s\n' "$1" "$2" "$3" "$4"; }   # SECTION ID FIELD VALUE
app() {  # app ID FOUND(0 or 1) VERSION
  if [ "$2" -eq 1 ]; then
    row apps "$1" installed true
    [ -n "$3" ] && row apps "$1" version "$3"
  else row apps "$1" installed false; fi
  return 0
}
yesno() { if "$@" >/dev/null 2>&1; then echo true; else echo false; fi; }
skip() { row unchecked "$1" - -; }
TS=/Applications/Tailscale.app/Contents/MacOS/Tailscale
[ -x "$TS" ] || TS=tailscale

look_up() {  # look_up SECTION ID KIND NAME
  local p v d
  case "$1:$3" in
    apps:mac-app)
      p="/Applications/$4.app/Contents/Info.plist"
      if [ -e "$p" ]; then
        app "$2" 1 "$(/usr/libexec/PlistBuddy -c 'Print :CFBundleShortVersionString' "$p" 2>/dev/null)"
      else app "$2" 0 ""; fi ;;
    apps:brew)
      v=""; p=0
      for d in /opt/homebrew /home/linuxbrew/.linuxbrew; do
        if [ -L "$d/opt/$4" ]; then p=1; v=$(basename "$(readlink "$d/opt/$4")"); fi
        if [ -d "$d/Caskroom/$4" ]; then
          p=1
          v=$(find "$d/Caskroom/$4" -mindepth 1 -maxdepth 1 -type d ! -name '.*' | sort | tail -n 1)
          v=$(basename "${v:-unknown}")
        fi
      done
      app "$2" "$p" "$v" ;;
    apps:flatpak)
      have flatpak || { skip "$2"; return; }
      if v=$(flatpak info "$4" 2>/dev/null); then
        app "$2" 1 "$(printf '%s\n' "$v" | sed -n 's/^ *Version: *//p' | sed -n 1p)"
      else app "$2" 0 ""; fi ;;
    apps:rpm)
      have rpm || { skip "$2"; return; }
      if v=$(rpm -q --qf '%{VERSION}\n' "$4" 2>/dev/null); then app "$2" 1 "$(printf '%s\n' "$v" | tail -n 1)"
      else app "$2" 0 ""; fi ;;
    apps:link)   # a link whose target is named after the version
      p=$(home "$4"); v=$(readlink "$p" 2>/dev/null); v=$(basename "${v:-x}")
      [[ "$v" =~ ^[0-9][0-9.]*$ ]] || v=""
      if [ -e "$p" ]; then app "$2" 1 "$v"; else app "$2" 0 ""; fi ;;
    apps:file)
      if [ -e "$(home "$4")" ]; then app "$2" 1 ""; else app "$2" 0 ""; fi ;;
    services:systemd-user)
      have systemctl || { skip "$2"; return; }
      row services "$2" running "$(yesno systemctl --user is-active --quiet "$4")" ;;
    services:systemd)
      have systemctl || { skip "$2"; return; }
      row services "$2" running "$(yesno systemctl is-active --quiet "$4")" ;;
    services:launchd)
      have launchctl || { skip "$2"; return; }
      row services "$2" running "$(yesno launchctl list "$4")" ;;
    services:process) row services "$2" running "$(yesno pgrep -x "$4")" ;;
    services:port)
      case "$4" in *[!0-9]*) skip "$2"; return ;; esac
      row services "$2" running "$(yesno /bin/bash -c "exec 3<>/dev/tcp/127.0.0.1/$4")" ;;
    services:container)
      if have docker && docker ps >/dev/null 2>&1; then d=docker
      elif have podman && podman ps >/dev/null 2>&1; then d=podman
      else skip "$2"; return; fi
      v=$("$d" inspect -f '{{.State.Running}}' "$4" 2>/dev/null)
      [ "$v" = true ] || v=false
      row services "$2" running "$v" ;;
    models:ollama)
      v=$(curl -fsS -m 5 http://127.0.0.1:11434/api/tags 2>/dev/null) || { skip "$2"; return; }
      row models "$2" present "$(printf '%s' "$v" |
        jq --arg n "$4" '[.models[]?.name] | any(.[]; . == $n or . == ($n + ":latest"))')" ;;
    routes:tailscale)
      v=$("$TS" serve status --json 2>/dev/null) || { skip "$2"; return; }
      v=$(printf '%s' "$v" | jq -r --arg m "$4" \
        '[(.Web // {})[].Handlers[$m].Proxy // empty | capture(":(?<p>[0-9]+)/?$").p] | first // empty')
      [ -n "$v" ] && row routes "$2" port "$v" ;;
    *) skip "$2" ;;
  esac
  return 0
}
rows=$(printf '%s\n' "$items" | while IFS="$TAB" read -r s i k n; do
  [ -n "$s" ] && look_up "$s" "$i" "$k" "$n" </dev/null
done)
unchecked=$(printf '%s\n' "$rows" | awk -F'\t' '$1 == "unchecked" {printf "%s%s", sep, $2; sep = ","}')

if [ -r /etc/os-release ]; then
  # shellcheck disable=SC1091  # the file is on the machine, not in this repo
  os=$(. /etc/os-release; printf '%s\t%s' "$NAME" "${OSTREE_VERSION:-${VERSION_ID:-unknown}}")
else
  os=$(printf 'macOS\t%s' "$(sw_vers -productVersion)")
fi
json=$(printf '%s\n' "$rows" | jq -R -s -c --arg host "$HOST" --arg at "$(date +%Y-%m-%dT%H:%M:%S%z)" --arg os "$os" '
  ($os | split("\t")) as $o
  | reduce (split("\n")[] | select(length > 0) | split("\t") | select(.[0] != "unchecked")) as $r
      ({schema: 1, host: $host, reported_at: $at, os: {name: $o[0], version: $o[1]}};
       setpath([$r[0], $r[1], $r[2]];
         if $r[2] == "version" then $r[3] elif $r[2] == "port" then ($r[3] | tonumber) else $r[3] == "true" end))') ||
  fail "could not build the report"

# ---------- 4. Check the result ----------
# Every value must have an allowlist entry (the id counts as <name>), the right type and, for text,
# fit its pattern. Secrets, private addresses and paths are refused whatever the allowlist says.
# The message names the field, never the value.
SECRET_RE='gh[pousr]_[A-Za-z0-9]{30,}|github_pat_|sk-[A-Za-z0-9_-]{16,}|AKIA[0-9A-Z]{16}|AIza[A-Za-z0-9_-]{30,}|xox[abprs]-|tvly-|tskey-|AGE-SECRET-KEY|PRIVATE KEY'
PLACE_RE='[/~@]|\.ts\.net|^(10|127)(\.[0-9]+){3}$|^(192\.168|169\.254)(\.[0-9]+){2}$|^172\.(1[6-9]|2[0-9]|3[01])(\.[0-9]+){2}$|^100\.(6[4-9]|[7-9][0-9]|1[01][0-9]|12[0-7])(\.[0-9]+){2}$'
problem=$(printf '%s' "$json" | jq -r --argjson s "$schema" --arg secret "$SECRET_RE" --arg place "$PLACE_RE" '
  . as $doc | ($s.fields // {}) as $f
  | [ ( paths(type != "object" and type != "array") as $p
        | ($doc | getpath($p)) as $v
        | ($p | map(tostring) | join(".")) as $at
        | (if ($p | length) == 3 then "\($p[0]).<name>.\($p[2])" else $at end) as $key
        | $f[$key] as $rule
        | if $rule == null then "\($at) is not on the allowlist"
          elif ($v | type) != ({integer: "number", boolean: "boolean", string: "string"}[$rule.type // ""] // "none")
            then "\($at) has the wrong type"
          elif ($v | type) != "string" then empty
          elif ($rule.pattern // "") == "" or ($v | test("^(" + $rule.pattern + ")$") | not)
            then "\($at) does not fit its pattern"
          elif ($v | test($secret)) then "\($at) looks like a secret"
          elif ($v | test($place)) then "\($at) looks like an address or a path"
          else empty end ),
      ( $f | to_entries[] | select(.value.required == true) | .key as $k
        | select(($doc | getpath($k | split("."))) == null) | "\($k) is missing" )
    ] | first // empty') || fail "the result could not be checked"
[ -z "$problem" ] || fail "refused: $problem"
yaml=$(printf '%s' "$json" | yq -p=json -o=yaml -P '.') || fail "could not write YAML"
if [ "$DRY" -eq 1 ]; then
  printf '%s\n' "$yaml"
  [ -z "$unchecked" ] || echo "not checked: $unchecked" >&2
  exit 0
fi

# ---------- 5. Commit and push this machine's own file ----------
mkdir -p "$REPO/machines"
{ echo "# Written by stack-facts.sh on $HOST. Do not edit."; printf '%s\n' "$yaml"; } > "$REPO/$OWN" ||
  fail "could not write $OWN"
g add -- "$OWN"
staged=$(g diff --cached --name-only)
case "$staged" in
  "$OWN") g commit -q -m "facts: $HOST $(date '+%Y-%m-%d %H:%M')" >/dev/null 2>&1 || fail "git commit failed" ;;
  "") ;;   # the same report was already committed in this second
  *) g reset -q; fail "refused: the commit would touch more than $OWN" ;;
esac
push_once() {
  g push -q origin facts && return 0
  # The other machine may have pushed in between: take its commit, then try again.
  g fetch -q origin && g rebase -q origin/facts && g push -q origin facts
}
try_net push_once || fail "git push: $NET_ERR"

counts=$(printf '%s' "$json" | jq -r '[("apps","services","models","routes") as $k | "\($k)=\(.[$k] // {} | length)"] | join(" ")')
before=$(cat "$STATE/unchecked" 2>/dev/null)
printf '%s' "$unchecked" > "$STATE/unchecked"
if [ -n "$unchecked" ]; then
  log "WARN pushed $(g rev-parse --short HEAD) $counts ; not checked: $unchecked"
  [ "$unchecked" = "$before" ] || notify "Stack facts on $HOST" "Not checked: $unchecked. See $LOG"
else
  log "OK pushed $(g rev-parse --short HEAD) $counts"
fi
exit 0
