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
  : > "$T/home/ai/notes/health/notes-sync-host-a.log"   # claimed by the fixture's store-rnd
  export SM_INVENTORY="$T/inv.yaml" SM_SITE="$T/site" SM_VAULT_COPY="$T/vault/setup-map.html" \
    SM_STATE="$T/state" SM_LOG="$T/build.log" SM_NOTIFY="$T/notify.sh" SM_HOME="$T/home"
  export SM_TEMPLATE="$HERE/../setup-map/template.html"
  export SM_SERVE_URL=""   # page-server check off, except in the tests that turn it on
  export SM_SYSTEM_SCRIPT=""   # System Map stage off, except in the tests that turn it on
  export SM_NETWORK_SCRIPT=""   # Network Map stage off, except in the tests that turn it on
  export SM_FIREWALL_SCRIPT=""  # Firewall Map stage off in the same way
  export SM_NOTES_SCRIPT=""     # Notes Map stage off in the same way
  export SM_REPO=""   # pull off, except in the tests that turn it on
}

# stub_system FRAGMENT RC: a stand-in for system-map-build.sh that prints FRAGMENT, exits RC and
# saves what it was given in $T/stub.args and $T/stub.setup.json
stub_system() {
  printf '#!/bin/bash\necho "$*" > "%s/stub.args"\ncat "$SY_SETUP_JSON" > "%s/stub.setup.json" 2>/dev/null\necho "%s"\nexit %s\n' \
    "$T" "$T" "$1" "$2" > "$T/stub.sh"
  export SM_SYSTEM_SCRIPT="$T/stub.sh"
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

test_rule_connection_type_accepted() {
  yq -i '.connections[0].type = "rule"' "$T/inv.yaml"
  run
  check "OK rebuilt" has "$(last_line)" "OK rebuilt"
}

test_unknown_connection_type_fails() {
  yq -i '.connections[0].type = "teleport"' "$T/inv.yaml"
  run
  check "FAIL type" has "$(last_line)" "FAIL invalid inventory: connection c1: unknown type teleport"
}

# ---------- Final review: clear reasons for shape mistakes ----------

test_extra_yaml_document_named() {
  printf -- '---\nfoo: 1\n' >> "$T/inv.yaml"
  run; rc=$?
  check "exit 1" eq "$rc" 1 &&
  check "FAIL names it" has "$(last_line)" "FAIL invalid inventory: more than one YAML document"
}

test_trailing_document_marker_ok() {
  printf -- '---\n' >> "$T/inv.yaml"
  run
  check "OK rebuilt" has "$(last_line)" "OK rebuilt"
}

test_id_with_space_named() {
  yq -i '.parts[0].id = "agent one"' "$T/inv.yaml"
  run
  check "FAIL names the id" has "$(last_line)" 'FAIL invalid inventory: bad id "agent one"'
}

test_numeric_id_named() {
  yq -i '.parts[0].id = 42' "$T/inv.yaml"
  run
  check "FAIL names the id" has "$(last_line)" 'FAIL invalid inventory: bad id 42'
}

test_lands_in_must_be_list() {
  yq -i '.journeys[0].lands_in = "store-rnd"' "$T/inv.yaml"
  run
  check "FAIL shape" has "$(last_line)" "FAIL invalid inventory: journey j1: lands_in must be a list"
}

test_match_must_be_list() {
  yq -i '.parts[1].match = "log:notes-sync"' "$T/inv.yaml"
  run
  check "FAIL shape" has "$(last_line)" "FAIL invalid inventory: part store-rnd: match must be a list"
}

test_backup_to_must_be_list() {
  yq -i '.parts[1].backup_to = "store-cloud"' "$T/inv.yaml"
  run
  check "FAIL shape" has "$(last_line)" "FAIL invalid inventory: part store-rnd: backup_to must be a list"
}

# ---------- Task 2: drift check ----------

agent() { : > "$T/home/Library/LaunchAgents/$1.plist"; }

test_unmapped_launchd_agent() {
  agent com.oriel.newjob
  run; rc=$?
  check "exit 0" eq "$rc" 0 &&
  check "WARN rebuilt" has "$(last_line)" "WARN rebuilt" &&
  check "unmapped=1" has "$(last_line)" "unmapped=1" &&
  check "key on page" has "$(page)" '"launchd:com.oriel.newjob"' &&
  check "one notice" eq "$(notices)" 1 &&
  check "notice text" has "$(cat "$T/notices")" "Setup map|1 unmapped"
}

test_unmapped_notice_only_on_rise() {
  agent com.oriel.newjob
  run; run
  check "still one notice" eq "$(notices)" 1 || return 1
  agent com.oriel.another
  run
  check "second notice on rise" eq "$(notices)" 2
}

test_ignore_list_suppresses() {
  agent com.oriel.newjob
  yq -i '.ignore = ["launchd:com.oriel.newjob"]' "$T/inv.yaml"
  run
  check "unmapped=0" has "$(last_line)" "unmapped=0" &&
  check "OK" has "$(last_line)" " OK "
}

test_missing_part_reported() {
  yq -i '.parts[0].match = ["launchd:com.oriel.gone"]' "$T/inv.yaml"
  run
  check "missing=1" has "$(last_line)" "missing=1" &&
  check "WARN" has "$(last_line)" " WARN " &&
  check "part on page" has "$(page)" '"part":"agent-one"'
}

test_log_key_strips_known_host() {
  h="$T/home/ai/notes/health"
  : > "$h/restic-backup-host-a.log"; : > "$h/odd-thing.log"; : > "$h/mac-2026-12-04.md"
  run
  check "host stripped" has "$(page)" '"log:restic-backup"' &&
  check "unknown host kept whole" has "$(page)" '"log:odd-thing"' &&
  check "dated report ignored" hasnt "$(page)" 'log:mac-2026' &&
  check "unmapped=2" has "$(last_line)" "unmapped=2"
}

test_deployed_key_from_status() {
  printf 'updated: x\nhost: host-a\nresult: OK\nin sync  ~/ai/sysadmin/x.sh\nDRIFT    ~/Library/LaunchAgents/y.plist\n' \
    > "$T/home/ai/notes/health/auto-deploy-host-a.status"
  run
  check "in sync key" has "$(page)" '"deployed:~/ai/sysadmin/x.sh"' &&
  check "drift key" has "$(page)" '"deployed:~/Library/LaunchAgents/y.plist"' &&
  check "header lines ignored" hasnt "$(page)" 'deployed:x'
}

test_obsidian_dirs() {
  mkdir -p "$T/home/obsidian/llm-wiki"; : > "$T/home/obsidian/loose-file.md"
  run
  check "dir key" has "$(page)" '"obsidian:llm-wiki"' &&
  check "files ignored" hasnt "$(page)" 'obsidian:loose-file'
}

test_deployed_key_single_space() {
  # auto-deploy writes "deployed <path>" with ONE space in the hour a file is installed
  printf 'deployed ~/ai/sysadmin/z.sh  (new file)\nWOULD DEPLOY  ~/ai/sysadmin/w.sh\nERROR    mac/x.sh is missing from the repo\nrepo: /Users/someone/dev at abc\n' \
    > "$T/home/ai/notes/health/auto-deploy-host-a.status"
  run
  check "deployed key" has "$(page)" '"deployed:~/ai/sysadmin/z.sh"' &&
  check "would-deploy key" has "$(page)" '"deployed:~/ai/sysadmin/w.sh"' &&
  check "header line ignored" hasnt "$(page)" 'deployed:/Users/someone'
}

# ---------- Page server check ----------

test_serve_check_ok_when_page_answers() {
  run   # first build creates the page
  SM_SERVE_URL="file://$T/site/index.html" run --force
  check "no serve warning" hasnt "$(last_line)" "page server" &&
  check "still OK" has "$(last_line)" "OK rebuilt"
}

test_serve_check_warns_when_down() {
  SM_SERVE_URL="http://127.0.0.1:1/" run; rc=$?
  check "exit 0" eq "$rc" 0 &&
  check "WARN line" has "$(last_line)" "WARN rebuilt" &&
  check "reason named" has "$(last_line)" "page server not answering at http://127.0.0.1:1/" &&
  check "page still built" test -s "$T/site/index.html"
}

test_serve_down_notice_once() {
  SM_SERVE_URL="http://127.0.0.1:1/" run
  SM_SERVE_URL="http://127.0.0.1:1/" run
  n1=$(grep -c 'page server' "$T/notices" 2>/dev/null)
  SM_SERVE_URL="file://$T/site/index.html" run   # answering again: resets
  SM_SERVE_URL="http://127.0.0.1:1/" run
  n2=$(grep -c 'page server' "$T/notices" 2>/dev/null)
  check "one notice for two down runs" eq "$n1" 1 &&
  check "notice again after recovery" eq "$n2" 2
}

test_serve_check_large_page_ok() {
  # the marker comes early in a page larger than a pipe buffer (the real page is ~58 KB)
  mkdir -p "$T/big"
  { echo '<script>window.SETUP_MAP = {};</script>'; head -c 300000 /dev/zero | tr '\0' 'x'; } \
    > "$T/big/index.html"
  SM_SERVE_URL="file://$T/big/index.html" run
  check "no serve warning" hasnt "$(last_line)" "page server"
}

test_serve_check_needs_page_content() {
  mkdir -p "$T/other"; printf 'not the map\n' > "$T/other/index.html"
  SM_SERVE_URL="file://$T/other/index.html" run
  check "wrong content warns" has "$(last_line)" "page server not answering"
}

# ---------- System Map stage ----------

test_system_stage_fragment_appended() {
  stub_system "system rebuilt nodes=1 edges=0 offmap=0 checks=0" 0
  run; rc=$?
  check "exit 0" eq "$rc" 0 &&
  check "fragment appended" has "$(last_line)" "OK rebuilt parts=3 journeys=1 unmapped=0 missing=0 ; system rebuilt nodes=1"
}

test_system_warn_makes_warn() {
  stub_system "system skipped (no inventory)" 3
  run; rc=$?
  check "exit 0" eq "$rc" 0 &&
  check "WARN" has "$(last_line)" "WARN rebuilt" && check "reason" has "$(last_line)" "; system skipped (no inventory)"
}

test_system_fail_makes_fail_but_setup_swaps() {
  stub_system "system FAIL duplicate id x (old page kept)" 1
  run; rc=$?
  check "exit 1" eq "$rc" 1 &&
  check "FAIL line" has "$(last_line)" "FAIL rebuilt parts=3" &&
  check "system reason" has "$(last_line)" "; system FAIL duplicate id x" &&
  check "setup page built" test -s "$T/site/index.html"
}

test_setup_fail_still_runs_system() {
  stub_system "system rebuilt nodes=1 edges=0 offmap=0 checks=0" 0
  yq -i '.connections[0].to = "nope"' "$T/inv.yaml"
  run; rc=$?
  check "exit 1" eq "$rc" 1 &&
  check "setup reason first" has "$(last_line)" "FAIL invalid inventory" &&
  check "system part" has "$(last_line)" "; system rebuilt nodes=1"
}

test_setup_fail_notice_not_repeated_with_system_part() {
  stub_system "system rebuilt nodes=1 edges=0 offmap=0 checks=0" 0
  yq -i '.connections[0].to = "nope"' "$T/inv.yaml"
  run; run
  check "one notice" eq "$(notices)" 1
}

test_setup_json_passed() {
  stub_system "system rebuilt nodes=1 edges=0 offmap=0 checks=0" 0
  run
  check "setup json given" has "$(cat "$T/stub.setup.json" 2>/dev/null)" '"agent-one"'
}

test_force_passed_to_system() {
  stub_system "system rebuilt nodes=1 edges=0 offmap=0 checks=0" 0
  run --force
  check "--force passed" eq "$(cat "$T/stub.args")" "--force"
}

test_system_no_output_is_fail() {
  stub_system "" 0
  run; rc=$?
  check "exit 1" eq "$rc" 1 && check "named" has "$(last_line)" "; system FAIL no output"
}

test_real_system_stage_end_to_end() {
  # the real system-map-build.sh with its made-up fixture, built beside the Setup Map
  cp "$HERE/fixtures/system-map.sample.yaml" "$T/sys.yaml"
  yq -i '.nodes[0].covers = ["agent-one"] | .not_shown = ["store-rnd", "store-cloud"]' "$T/sys.yaml"
  mkdir -p "$T/sysvault" "$T/home/ai/notes/health"
  printf '%s OK fine\n' "$(date +%Y-%m-%dT%H:%M:%S%z)" > "$T/home/ai/notes/health/job-a-host1.log"
  yq -i '.ignore += ["log:job-a-host1"]' "$T/inv.yaml"   # the Setup Map's drift check sees the log too
  export SM_SYSTEM_SCRIPT="$HERE/../scripts/system-map-build.sh" SY_INVENTORY="$T/sys.yaml" \
    SY_SITE="$T/site/system" SY_STATE="$T/state/system" SY_VAULT_COPY="$T/sysvault/system-map.html" \
    SY_HOME="$T/home" SY_TEMPLATE="$HERE/../setup-map/system-template.html"
  run; rc=$?
  check "exit 0" eq "$rc" 0 &&
  check "both in one line" has "$(last_line)" "OK rebuilt parts=3 journeys=1 unmapped=0 missing=0 ; system rebuilt nodes=2 edges=2 offmap=0 checks=0" &&
  check "system page" test -s "$T/site/system/index.html" &&
  check "system vault copy" test -s "$T/sysvault/system-map.html"
}

stub_network() {  # stub_network FRAGMENT RC: a stand-in for network-map-build.py
  printf '#!/bin/bash\necho x >> "%s/net.runs"\necho "%s"\nexit %s\n' "$T" "$1" "$2" > "$T/net.sh"
  chmod +x "$T/net.sh"; export SM_NETWORK_SCRIPT="$T/net.sh"
}
test_network_fragment_appended() {
  stub_network "network rebuilt look=2 router=5/5" 0; run; rc=$?
  check "exit 0" eq "$rc" 0 && check "OK" has "$(last_line)" " OK rebuilt" &&
  check "fragment last" has "$(last_line)" " ; network rebuilt look=2 router=5/5"
}
test_network_warn_and_fail_levels() {
  stub_network "network rebuilt look=0 router=4/5" 3; run
  check "WARN" has "$(last_line)" " WARN " &&
  { stub_network "network FAIL x (old page kept)" 1; run --force; rc=$?
    check "exit 1" eq "$rc" 1 && check "FAIL" has "$(last_line)" " FAIL " &&
    check "Setup Map still built" has "$(page)" '"agent-one"'; }
}
test_network_runs_once_when_setup_fails() {
  stub_network "network rebuilt look=0 router=5/5" 0
  printf 'parts: [\n' > "$T/inv.yaml"; run
  check "FAIL" has "$(last_line)" " FAIL " && check "network still ran" has "$(last_line)" "network rebuilt" &&
  check "once" eq "$(wc -l < "$T/net.runs" | tr -d ' ')" 1
}
stub_firewall() {  # stub_firewall FRAGMENT RC: a stand-in for firewall-map-build.py
  printf '#!/bin/bash\necho x >> "%s/fw.runs"\necho "%s"\nexit %s\n' "$T" "$1" "$2" > "$T/fw.sh"
  chmod +x "$T/fw.sh"; export SM_FIREWALL_SCRIPT="$T/fw.sh"
}
test_firewall_fragment_and_levels() {
  stub_firewall "firewall rebuilt doors=2/2" 0; run; rc=$?
  check "exit 0" eq "$rc" 0 && check "fragment last" has "$(last_line)" " ; firewall rebuilt doors=2/2" &&
  { stub_firewall "firewall rebuilt doors=1/2" 3; run; check "WARN" has "$(last_line)" " WARN "; } &&
  { stub_firewall "firewall FAIL x (old page kept)" 1; run --force; rc=$?
    check "exit 1" eq "$rc" 1 && check "Setup Map still built" has "$(page)" '"agent-one"'; }
}
test_firewall_runs_once_when_setup_fails() {
  stub_firewall "firewall rebuilt doors=2/2" 0
  printf 'parts: [\n' > "$T/inv.yaml"; run
  check "still ran" has "$(last_line)" "firewall rebuilt" && check "once" eq "$(wc -l < "$T/fw.runs" | tr -d ' ')" 1
}
stub_notes() {  # stub_notes FRAGMENT RC: a stand-in for notes-map-build.py
  printf '#!/bin/bash\necho x >> "%s/notes.runs"\necho "%s"\nexit %s\n' "$T" "$1" "$2" > "$T/notes.sh"
  chmod +x "$T/notes.sh"; export SM_NOTES_SCRIPT="$T/notes.sh"
}
test_notes_fragment_and_levels() {
  stub_notes "notes rebuilt notes=2 places=3/3 jobs=1/1" 0; run; rc=$?
  check "exit 0" eq "$rc" 0 && check "fragment last" has "$(last_line)" " ; notes rebuilt notes=2 places=3/3 jobs=1/1" &&
  { stub_notes "notes rebuilt notes=2 places=2/3 jobs=1/1" 3; run; check "WARN" has "$(last_line)" " WARN "; } &&
  { stub_notes "notes FAIL x (old page kept)" 1; run --force; rc=$?
    check "exit 1" eq "$rc" 1 && check "Setup Map still built" has "$(page)" '"agent-one"'; }
}
test_notes_runs_once_when_setup_fails() {
  stub_notes "notes rebuilt notes=2 places=3/3 jobs=1/1" 0
  printf 'parts: [\n' > "$T/inv.yaml"; run
  check "still ran" has "$(last_line)" "notes rebuilt" && check "once" eq "$(wc -l < "$T/notes.runs" | tr -d ' ')" 1
}
test_preview_never_builds_the_notes_map() {
  unset SM_NOTES_SCRIPT; run
  check "no notes part" hasnt "$(last_line)" "; notes"
}
test_preview_never_tries_the_doors() {
  unset SM_FIREWALL_SCRIPT; run
  check "no firewall part" hasnt "$(last_line)" "firewall"
}
test_preview_never_asks_the_router() {
  unset SM_NETWORK_SCRIPT; run
  check "no network part" hasnt "$(last_line)" "network"
}

test_page_links_to_system_map() {
  run
  check "system map link" has "$(page)" 'id="systemLink"' &&
  check "vault copy target" has "$(page)" '"system-map.html"'
}

# ---------- Pull of the stack-map clone ----------

tgit() { git -c user.name=t -c user.email=t@example.com -c commit.gpgsign=false -c core.hooksPath=/dev/null "$@" >/dev/null 2>&1; }
# make_repo: a bare "GitHub" ($T/hub.git), a work copy that pushes ($T/work), and the pull-only
# clone that the script uses ($T/clone)
make_repo() {
  tgit init --bare -b main "$T/hub.git"
  tgit clone "$T/hub.git" "$T/work"; tgit -C "$T/work" checkout -b main
  mkdir -p "$T/work/shared"; cp "$FIXTURE" "$T/work/shared/setup-map.yaml"
  tgit -C "$T/work" add -A; tgit -C "$T/work" commit -m one; tgit -C "$T/work" push origin main
  tgit clone "$T/hub.git" "$T/clone"
  unset SM_INVENTORY; export SM_REPO="$T/clone"
}
change_hub() {  # change_hub OLD NEW: edit the inventory and push it
  sed "s/$1/$2/" "$T/work/shared/setup-map.yaml" > "$T/edit"; cp "$T/edit" "$T/work/shared/setup-map.yaml"
  tgit -C "$T/work" commit -am change; tgit -C "$T/work" push origin main
}
head_of() { git -C "$1" rev-parse --short "${2:-HEAD}"; }

test_pull_brings_a_change_to_the_page() {
  make_repo; run; change_hub "Agent One" "Agent Renamed"
  run; rc=$?
  check "exit 0" eq "$rc" 0 && check "page shows the change" has "$(page)" "Agent Renamed" &&
  check "clone follows the hub" eq "$(head_of "$T/clone")" "$(head_of "$T/hub.git" main)" &&
  check "OK line" has "$(last_line)" " OK rebuilt" &&
  check "names the commit" has "$(last_line)" "data=$(head_of "$T/hub.git" main)"
}
test_pull_unchanged_is_ok() {
  make_repo; run; run
  check "OK unchanged" has "$(last_line)" "OK unchanged" && check "no notice" eq "$(notices)" 0
}
test_pull_network_failure_builds_and_notifies_second_time() {
  make_repo; run; mv "$T/hub.git" "$T/hub.gone"
  run; rc=$?
  check "exit 0" eq "$rc" 0 && check "WARN" has "$(last_line)" " WARN " &&
  check "says why" has "$(last_line)" "pull failed, built from the last copy" &&
  check "quiet the first time" eq "$(notices)" 0 &&
  { run; check "notice the second time" eq "$(notices)" 1; } &&
  { run; check "quiet after that" eq "$(notices)" 1; } &&
  { mv "$T/hub.gone" "$T/hub.git"; run; check "OK again" has "$(last_line)" " OK "; }
}
test_pull_refuses_local_changes() {
  make_repo; run; echo "# edit" >> "$T/clone/shared/setup-map.yaml"; change_hub "journeys:" "journeys: "
  run
  check "WARN" has "$(last_line)" " WARN " && check "says why" has "$(last_line)" "local changes" &&
  check "edit still there" grep -q '^# edit' "$T/clone/shared/setup-map.yaml" &&
  check "clone not moved" hasnt "$(head_of "$T/clone")" "$(head_of "$T/hub.git" main)" &&
  check "notice at once" eq "$(notices)" 1 && { run; check "only one notice" eq "$(notices)" 1; }
}
test_pull_refuses_rewritten_history() {
  make_repo; run; old=$(head_of "$T/clone")
  tgit -C "$T/work" commit --amend -m rewritten; tgit -C "$T/work" push -f origin main
  run
  check "WARN" has "$(last_line)" " WARN " && check "says why" has "$(last_line)" "rewritten" &&
  check "clone not moved" eq "$(head_of "$T/clone")" "$old" && check "notice at once" eq "$(notices)" 1
}
test_pull_refuses_another_branch() {
  make_repo; tgit -C "$T/clone" checkout -b other; run
  check "WARN" has "$(last_line)" " WARN " && check "says why" has "$(last_line)" "branch other"
}
test_pull_missing_clone_fails() {
  make_repo; export SM_REPO="$T/nowhere"; run; rc=$?
  check "exit 1" eq "$rc" 1 && check "FAIL" has "$(last_line)" "FAIL inventory not found"
}
test_preview_never_pulls() {
  make_repo; old=$(head_of "$T/clone"); change_hub "journeys:" "journeys: "
  unset SM_REPO; export SM_INVENTORY="$T/inv.yaml"; run
  check "no data note" hasnt "$(last_line)" "data=" && check "clone not moved" eq "$(head_of "$T/clone")" "$old"
}

TESTS="test_builds_page_from_valid_inventory test_unchanged_inputs_skip_rebuild test_force_rebuilds
test_prev_kept_on_change test_bad_reference_keeps_old_page test_duplicate_id_fails
test_journey_without_lands_in_fails test_yaml_syntax_error_keeps_old test_missing_inventory_fails
test_script_tag_in_text_is_escaped test_missing_vault_dir_warns test_one_line_per_run
test_rule_connection_type_accepted test_unknown_connection_type_fails
test_extra_yaml_document_named test_trailing_document_marker_ok test_id_with_space_named test_numeric_id_named
test_lands_in_must_be_list test_match_must_be_list test_backup_to_must_be_list
test_unmapped_launchd_agent test_unmapped_notice_only_on_rise test_ignore_list_suppresses
test_missing_part_reported test_log_key_strips_known_host test_deployed_key_from_status test_obsidian_dirs
test_deployed_key_single_space test_serve_check_ok_when_page_answers test_serve_check_warns_when_down
test_serve_down_notice_once test_serve_check_needs_page_content test_serve_check_large_page_ok
test_system_stage_fragment_appended test_system_warn_makes_warn test_system_fail_makes_fail_but_setup_swaps
test_setup_fail_still_runs_system test_setup_fail_notice_not_repeated_with_system_part test_setup_json_passed
test_force_passed_to_system test_system_no_output_is_fail
test_real_system_stage_end_to_end test_page_links_to_system_map
test_pull_brings_a_change_to_the_page test_pull_unchanged_is_ok
test_pull_network_failure_builds_and_notifies_second_time test_pull_refuses_local_changes
test_pull_refuses_rewritten_history test_pull_refuses_another_branch test_pull_missing_clone_fails
test_preview_never_pulls
test_network_fragment_appended test_network_warn_and_fail_levels test_network_runs_once_when_setup_fails
test_preview_never_asks_the_router test_firewall_fragment_and_levels test_firewall_runs_once_when_setup_fails
test_preview_never_tries_the_doors
test_notes_fragment_and_levels test_notes_runs_once_when_setup_fails test_preview_never_builds_the_notes_map"

for t in $TESTS; do
  setup
  if ( "$t" ); then echo "PASS $t"; else echo "FAIL $t"; FAILED=$((FAILED + 1)); fi
done
# The temp folders are left in $TMPDIR, which macOS empties by itself (no rm, per AGENTS.md).
[ "$FAILED" -eq 0 ] || { echo "$FAILED test(s) failed"; exit 1; }
echo "all tests passed"
