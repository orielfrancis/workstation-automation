#!/bin/bash
# Tests for mac/scripts/notes-map-build.py. They run on the Mac and on Linux.
# Each test gets its own mktemp -d folder with a made-up plan, a small Git repo as the hub, and
# made-up folders and logs. Needs yq, git and python3. Run: bash mac/tests/notes-map-build.test.sh
# Prints PASS/FAIL per test; exits non-zero if any test failed.
# shellcheck disable=SC2329,SC2120  # the tests are called by name; run takes optional arguments
set -u
HERE=$(cd "$(dirname "$0")" && pwd)
PY=/usr/bin/python3
FAILED=0; T=""; RC=0
NOW=1893456000   # 2030-01-01T00:00:00Z

hgit() { git -C "$T/work" -c commit.gpgsign=false -c core.hooksPath=/dev/null "$@" >/dev/null 2>&1; }
# save AUTHOR SUBJECT SECONDS_AGO: upload the work copy to the hub
save() {
  local when="$((NOW - $3)) +0000"
  hgit add -A
  GIT_AUTHOR_NAME="$1" GIT_AUTHOR_EMAIL=t@example.com GIT_COMMITTER_NAME="$1" GIT_COMMITTER_EMAIL=t@example.com \
    GIT_AUTHOR_DATE="$when" GIT_COMMITTER_DATE="$when" hgit commit -m "$2"
  git --git-dir "$T/home/hub.git" fetch -q "$T/work" "+main:refs/remotes/origin/main" 2>/dev/null
}
fill() { cp "$T"/work/notes/*.md "$T/home/copy/"; }   # the folder gets every note
short_hash() { "$PY" -c 'import hashlib,sys; print(hashlib.sha256(open(sys.argv[1],"rb").read()).hexdigest()[:16])' "$1"; }
craft_knows() {  # craft_knows NOTE...: the nightly check has seen these notes as they are now
  local n out=""
  for n in "$@"; do out="$out${out:+,}\"$n.md\": {\"id\": \"X\", \"note\": \"$(short_hash "$T/work/notes/$n.md")\", \"page\": \"p\"}"; done
  printf '{%s}\n' "$out" > "$T/work/craft/state.json"
}

setup() {
  T=$(mktemp -d)
  mkdir -p "$T/home/copy" "$T/home/logs" "$T/work/notes" "$T/work/craft"
  cat > "$T/plan.yaml" <<'Y'
page: {title: Notes Map, reviewed: "2030-01-01"}
hosts: {host-a: The First Computer}
boxes:
  - {id: apps-box, kind: app, name: Apps, x: 0, y: 0, w: 200, h: 90, color: sand, chips: [web]}
  - {id: hub-box, kind: hub, name: The Hub, x: 300, y: 0, w: 320, h: 140, color: violet, chips: [hub]}
  - {id: copy-box, kind: place, name: Copies, x: 700, y: 0, w: 320, h: 200, color: teal, chips: [copy, twin, pages, safe]}
apps:
  - {id: web, name: Web, journey: trip}
places:
  - {id: hub, name: Repo, check: hub, path: ~/hub.git, where: somewhere, what: The truth, filled: Apps, open: "https://example.com/x"}
  - {id: copy, name: Folder, check: folder, path: ~/copy, late: 15, where: a folder, what: A copy, filled: A job}
  - {id: twin, name: Twin, check: follows, follows: copy, where: elsewhere, what: A twin, filled: A job}
  - {id: pages, name: Pages, check: craft, late: 1560, where: Craft, what: To read, filled: Claude}
  - {id: safe, name: Backup, check: job, job: backup, where: far away, what: Safe, filled: A job}
jobs:
  - {id: backup, name: The backup, when: Each night, log: ~/logs/backup.log, late: 26, does: Saves all, runbook: a-runbook}
  - {id: mover, name: The mover, when: Every 5 minutes, log: ~/logs/mover.log, stamp: ~/logs/stamp, late: 2, does: Moves notes, runbook: a-runbook}
  - {id: night, name: The night check, when: "02:20", hub_file: craft/last-report.md, late: 30, does: Compares, runbook: a-runbook}
links:
  - {id: up, pts: [[200, 40], [300, 40]], label: [directly, at once], at: [210, 20]}
  - {id: down, both: true, pts: [[620, 60], [700, 60]], label: [job], at: [630, 50]}
journeys:
  - id: trip
    name: From the web
    steps:
      - {box: apps-box, when: You ask, text: You ask}
      - {box: hub-box, links: [up], when: At once, text: It is saved}
      - {box: copy-box, links: [down], when: Soon, text: It is copied}
whatif:
  - {q: What if it rains, a: Nothing is lost}
Y
  printf '2029-12-31T21:30:00+0000 OK saved\n' > "$T/home/logs/backup.log"
  printf '2029-12-31T10:00:00+0000 OK unchanged\n' > "$T/home/logs/mover.log"
  printf '2029-12-31T23:58:00+0000\n' > "$T/home/logs/stamp"
  git init -q -b main "$T/work" 2>/dev/null; git init -q --bare "$T/home/hub.git" 2>/dev/null
  printf '# First\n' > "$T/work/notes/first-note.md"; printf '# Second\n' > "$T/work/notes/second-note.md"
  printf '# Extra\n' > "$T/work/notes/EXTRA.md"
  printf '{"skip_notes": ["EXTRA.md"]}\n' > "$T/work/craft/settings.json"; printf 'report\n' > "$T/work/craft/last-report.md"
  craft_knows first-note second-note
  save "notes-sync host-a" "notes: 2 notes" 7200
  fill
  printf '#!/bin/sh\necho "$1|$2" >> "%s/notices"\n' "$T" > "$T/notify.sh"; chmod +x "$T/notify.sh"
  export NF_HOME="$T/home" NF_INVENTORY="$T/plan.yaml" NF_SITE="$T/site" NF_STATE="$T/state" NF_NOW="$NOW" TZ=UTC \
    NF_TEMPLATE="$HERE/../setup-map/notes-template.html" NF_FONTS="$HERE/../setup-map/system-template.html" SM_NOTIFY="$T/notify.sh"
}
run() { PYTHONDONTWRITEBYTECODE=1 "$PY" -I "$HERE/../scripts/notes-map-build.py" "$@" > "$T/out" 2>"$T/err"; RC=$?; }
out() { cat "$T/out"; }
page() { cat "$T/site/index.html" 2>/dev/null; }
notices() { if [ -f "$T/notices" ]; then wc -l < "$T/notices" | tr -d ' '; else echo 0; fi; }
edit() { sed "$1" "$T/$2" > "$T/edit.tmp" && cat "$T/edit.tmp" > "$T/$2"; }
check() { local what=$1; shift; if ! "$@"; then echo "    assertion failed: $what (output: $(out))" >&2; return 1; fi; }
has() { case "$1" in *"$2"*) return 0 ;; esac; return 1; }
hasnt() { ! has "$1" "$2"; }
eq() { [ "$1" = "$2" ]; }

test_builds_page() {
  run
  check "line" eq "$(out) $RC" "notes rebuilt notes=2 places=4/4 jobs=3/3 0" && check "note" has "$(page)" "second-note" &&
  check "source" has "$(page)" "The First Computer" && check "fonts" has "$(page)" "fonts:start" &&
  check "all there" has "$(page)" "All 2 notes" && check "skipped note" hasnt "$(page)" "EXTRA" &&
  check "filled in" hasnt "$(page)" "{{" && check "quiet" eq "$(notices)" 0
}
test_missing_old_note_warns_once() {
  mv "$T/home/copy/first-note.md" "$T/gone.md"; run
  check "warn" eq "$(out) $RC" "notes rebuilt notes=2 places=3/4 jobs=3/3 3" && check "named" has "$(page)" "Missing or old: first-note" &&
  check "notice" eq "$(notices)" 1 && { run; check "no second notice" eq "$(notices)" 1; }
}
test_changed_copy_is_found() {
  printf 'old text\n' > "$T/home/copy/second-note.md"; run; check "warn" eq "$RC" 3 && check "named" has "$(page)" "Missing or old: second-note"
}
test_fresh_note_is_on_the_way() {
  printf '# Third\n' > "$T/work/notes/third-note.md"; save Claude "notes: third-note.md from the Claude phone app" 300; run
  check "no warning" eq "$(out) $RC" "notes rebuilt notes=3 places=4/4 jobs=3/3 0" && check "way" has "$(page)" "2 of 3 notes, 1 on the way" &&
  check "tonight" has "$(page)" "2 pages checked, 1 for tonight" && check "phone" has "$(page)" "Phone app" && check "quiet" eq "$(notices)" 0
}
test_old_unchecked_craft_page_warns() {
  craft_knows first-note; save Claude "craft: check" 3600; run
  check "still in time" eq "$RC" 0 || return 1
  NF_NOW=$((NOW + 100000)); export NF_NOW
  edit 's/late: 26/late: 99/; s/late: 2,/late: 99,/; s/late: 30/late: 99/' plan.yaml; run
  check "warn" eq "$RC" 3 && check "said" has "$(page)" "1 not checked yet"
}
test_late_and_failed_jobs_warn() {
  printf '2029-12-30T02:30:00+0000 OK saved\n' > "$T/home/logs/backup.log"; run
  check "late" has "$(out) $RC" "jobs=2/3 3" && check "word" has "$(page)" ">Late<" || return 1
  printf '2029-12-31T23:30:00+0000 FAIL no network\n' > "$T/home/logs/backup.log"; run; check "failed" has "$(page)" ">Failed<"
}
test_stamp_counts_as_a_run() {
  mv "$T/home/logs/stamp" "$T/stamp2"; run; check "late without the stamp" has "$(out)" "jobs=2/3"
}
test_conflict_in_the_hub_warns() {
  mkdir -p "$T/work/conflicts"; printf 'x\n' > "$T/work/conflicts/a.md"; save "notes-sync host-a" "conflict" 60; run
  check "warn" eq "$RC" 3 && check "said" has "$(page)" "1 conflict to combine"
}
test_hostile_text_is_escaped() {
  edit 's#text: You ask}#text: "</script><b>x"}#; s#name: Folder#name: "<i>Folder"#' plan.yaml; run
  check "built" eq "$RC" 0 && check "script" hasnt "$(page)" "</script><b>x" && check "name" hasnt "$(page)" "<i>Folder"
}
test_bad_plan_keeps_old_page() {
  run; cp "$T/site/index.html" "$T/first"; edit 's/links: \[up\]/links: [nowhere]/' plan.yaml; run
  check "fail" eq "$(out) $RC" "notes FAIL invalid plan: journey trip: unknown link in nowhere (old page kept) 1" &&
  check "old page" cmp -s "$T/first" "$T/site/index.html" && { run; check "one notice" eq "$(notices)" 1; }
}
test_chip_without_a_box_is_refused() {
  edit 's/chips: \[web\]/chips: []/' plan.yaml; run; check "named" has "$(out)" "each app and each place must be a chip in exactly one box"
}
test_missing_hub_keeps_old_page() {
  run; mv "$T/home/hub.git" "$T/away"; run; check "fail" has "$(out) $RC" "notes FAIL the hub copy could not be read" && check "page" has "$(page)" "second-note"
}
test_check_only_and_off() {
  run --check; check "check" eq "$(out) $RC" "notes plan OK 0" && check "no page" eq "$(page)" "" || return 1
  mv "$T/plan.yaml" "$T/p2"; run; check "off" eq "$(out) $RC" "notes off (no plan) 0"
}
test_only_reads() {
  (cd "$T/home" && find . -type f -not -path './hub.git/*' -exec cksum {} + | sort) > "$T/before"; run
  (cd "$T/home" && find . -type f -not -path './hub.git/*' -exec cksum {} + | sort) > "$T/after"; check "nothing changed" cmp -s "$T/before" "$T/after"
}

TESTS="test_builds_page test_missing_old_note_warns_once test_changed_copy_is_found test_fresh_note_is_on_the_way
test_old_unchecked_craft_page_warns test_late_and_failed_jobs_warn test_stamp_counts_as_a_run test_conflict_in_the_hub_warns
test_hostile_text_is_escaped test_bad_plan_keeps_old_page test_chip_without_a_box_is_refused test_missing_hub_keeps_old_page
test_check_only_and_off test_only_reads"
for t in $TESTS; do
  setup
  if ( "$t" ); then echo "PASS $t"; else echo "FAIL $t"; cat "$T/err" >&2; FAILED=$((FAILED + 1)); fi
done
# The temp folders stay in the system's temp folder (no rm, per AGENTS.md).
[ "$FAILED" -eq 0 ] || { echo "$FAILED test(s) failed"; exit 1; }
echo "all tests passed"
