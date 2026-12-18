#!/bin/bash
# Tests for shared/scripts/notes-sync.py, together with the real publish-notes.sh.
#
# Each test makes a pretend GitHub (a bare repo), a pretend web session (a clone), and two pretend
# machines, "mac" and "xps", in a mktemp -d folder. Nothing syncs between the machines by itself,
# except where a test copies a file the way pCloud would. The secret scanner is a small stand-in
# that looks for the word TOPSECRET; one test uses the real gitleaks if it is installed.
#
# Run: bash shared/tests/notes-sync.test.sh
# Prints PASS/FAIL per test; exits non-zero if any test failed.

set -u
export GIT_AUTHOR_NAME=test GIT_AUTHOR_EMAIL=test@example.invalid
export GIT_COMMITTER_NAME=test GIT_COMMITTER_EMAIL=test@example.invalid
export GIT_CONFIG_GLOBAL=/dev/null GIT_CONFIG_NOSYSTEM=1 PYTHONDONTWRITEBYTECODE=1

HERE=$(cd "$(dirname "$0")" && pwd)
SCRIPT="${NS_SCRIPT:-$HERE/../scripts/notes-sync.py}"
PUB="$HERE/../scripts/publish-notes.sh"
FAILED=0; T=""; OUT=""; RC=0
A=2026-12-18-alpha.md
B=2026-12-17-beta.md

setup() {
  T=$(mktemp -d)
  git init -q --bare -b main "$T/origin.git"
  git init -q -b main "$T/web"
  git -C "$T/web" remote add origin "$T/origin.git"
  mkdir -p "$T/web/notes/lab"
  printf '# %s\n\none\ntwo\nthree\nfour\nfive\nsix\nseven\n' alpha > "$T/web/notes/$A"
  printf '# Beta title\n\nbeta text\n' > "$T/web/notes/$B"
  printf '# Living\n\ntext\n' > "$T/web/notes/living-note.md"
  printf 'kind: Pod\n' > "$T/web/notes/lab/pod.yaml"
  printf '# comment\nhealth/\nbank*\n*conflicted*\n' > "$T/web/hub-excludes.txt"
  printf 'hub\n' > "$T/web/README.md"
  web_push "start"
  # shellcheck disable=SC2016  # the $ signs belong to the stand-in scripts
  { printf '#!/bin/bash\nroot=$2\nwhile [ $# -gt 0 ]; do [ "$1" = --report-path ] && r=$2; shift; done\n'
    printf 'hits=$(grep -rl TOPSECRET "$root") || exit 0\n'
    printf 'printf "%%s\\n" "$hits" | sed "s/.*/{\\"File\\": \\"&\\"}/" | paste -sd, - | sed "s/.*/[&]/" > "$r"; exit 9\n'
  } > "$T/gitleaks"
  printf '#!/bin/bash\nprintf "%%s|%%s\\n" "$1" "$2" >> "%s/notices"\n' "$T" > "$T/notify"
  chmod +x "$T/gitleaks" "$T/notify"
  local m
  for m in mac xps; do
    mkdir -p "$T/$m/notes" "$T/$m/sync/AI-Vault"
    git init -q --bare "$T/$m/hub.git"
    git --git-dir "$T/$m/hub.git" remote add origin "$T/origin.git"
  done
}
web_push() {  # the web session commits everything and uploads
  git -C "$T/web" add -A && git -C "$T/web" commit -q -m "${1:-web}" && git -C "$T/web" push -q origin main
}
web_pull() { git -C "$T/web" pull -q --ff-only origin main; }
on() {  # on MACHINE COMMAND...: run with the folders of that machine
  local m=$1; shift
  OUT=$(PN_NOTES="$T/$m/notes" PN_SYNC="$T/$m/sync" PN_VAULT="$T/$m/sync/AI-Vault" PN_HOST="$m" \
    NS_NOTES="$T/$m/notes" NS_HUB="$T/$m/hub.git" NS_STATE="$T/$m/state" NS_LOG="$T/$m/sync.log" NS_HOST="$m" \
    NS_NOTIFY="$T/notify" NS_PUBLISH="$PUB" NS_GITLEAKS="${LEAKS:-$T/gitleaks}" NS_RETRY_WAIT=0 "$@" 2>&1)
  RC=$?
}
run() { local m=$1; shift; on "$m" python3 "$SCRIPT" "$@"; }
pub() { local m=$1; shift; on "$m" /bin/bash "$PUB" "$@"; }
both() { run mac; run xps; }
change() { sed "s/^$2\$/$3/" "$1" > "$T/tmp" && cat "$T/tmp" > "$1"; }   # change FILE OLDLINE NEWLINE
hub_text() { git --git-dir "$T/origin.git" show "main:$1" 2>/dev/null; }
hub_count() { git --git-dir "$T/origin.git" rev-list --count main; }
notices() { if [ -f "$T/notices" ]; then wc -l < "$T/notices" | tr -d ' '; else echo 0; fi; }
has() { grep -qxF -- "$2" "$1" 2>/dev/null; }
hub_has() { hub_text "$1" | grep -qxF -- "$2"; }
hub_lacks_file() { ! git --git-dir "$T/origin.git" cat-file -e "main:$1" 2>/dev/null; }
all_places() {  # all_places MACHINE NAME: the three local places and the hub are equal
  hub_text "notes/$2" > "$T/want"
  cmp -s "$T/want" "$T/$1/notes/$2" && cmp -s "$T/want" "$T/$1/sync/ai-notes/$2" &&
    cmp -s "$T/want" "$T/$1/sync/AI-Vault/AI Sessions/$2"
}
check() {
  local what=$1; shift
  if ! "$@"; then echo "    failed: $what" >&2; BAD=1; fi
}
contains() { case "$1" in *"$2"*) return 0 ;; esac; return 1; }

t_new_computer_gets_everything() {
  run mac
  check "exit 0" [ "$RC" -eq 0 ]
  check "alpha in all places" all_places mac "$A"
  check "subfolder file" cmp -s "$T/web/notes/lab/pod.yaml" "$T/mac/notes/lab/pod.yaml"
  check "subfolder file only in the notes folder" [ ! -e "$T/mac/sync/ai-notes/pod.yaml" ]
  check "nothing uploaded" [ "$(hub_count)" -eq 1 ]
  run mac
  check "second run: unchanged" contains "$OUT" "unchanged"
  check "quiet second line" [ "$(wc -l < "$T/mac/sync.log")" -eq 1 ]
}
t_dry_run_changes_nothing() {
  run mac --dry-run
  check "says what it would do" contains "$OUT" "would write here: 4"
  check "no note written" [ -z "$(ls -A "$T/mac/notes")" ]
  check "no state" [ ! -e "$T/mac/state/last-sync.json" ]
  check "no log" [ ! -e "$T/mac/sync.log" ]
  run mac; printf 'local\n' > "$T/mac/notes/new.md"; run mac --dry-run
  check "would upload" contains "$OUT" "would upload: 1"
  check "nothing uploaded" [ "$(hub_count)" -eq 1 ]
}
t_web_edit_reaches_both() {
  both; change "$T/web/notes/$A" two TWO; web_push; both
  check "mac" all_places mac "$A"; check "xps" all_places xps "$A"
  check "new text" has "$T/xps/notes/$A" TWO
  check "no extra commits" [ "$(hub_count)" -eq 2 ]
}
t_machine_edit_reaches_the_other() {
  both; change "$T/mac/notes/$A" two MAC; pub mac "$T/mac/notes/$A"; both
  check "hub" hub_has "notes/$A" MAC; check "xps" all_places xps "$A"; check "xps text" has "$T/xps/notes/$A" MAC
}
t_edit_in_the_syncthing_folder_travels() {
  both; change "$T/mac/sync/ai-notes/$A" two SYNC; run mac
  check "hub" hub_has "notes/$A" SYNC; check "places" all_places mac "$A"
}
t_new_note_and_index() {
  both; printf '# A fresh title\n\nx\n' > "$T/xps/notes/2026-12-19-fresh.md"; run xps; run mac
  check "mac has it" all_places mac 2026-12-19-fresh.md
  check "index" hub_has INDEX.md "- [2026-12-19-fresh.md](notes/2026-12-19-fresh.md): A fresh title"
  check "README kept" hub_has README.md hub
}
t_different_parts_are_joined() {
  both; change "$T/web/notes/$A" one WEB; web_push; change "$T/mac/notes/$A" seven MAC; both; run mac
  check "web line" hub_has "notes/$A" WEB; check "mac line" hub_has "notes/$A" MAC
  check "mac" all_places mac "$A"; check "xps" all_places xps "$A"; check "no notice" [ "$(notices)" -eq 0 ]
}
t_same_line_keeps_both_versions() {
  both; change "$T/web/notes/$A" two WEB; web_push; change "$T/mac/notes/$A" two MAC; run mac
  check "hub version stays" hub_has "notes/$A" WEB
  check "mac follows the hub" all_places mac "$A"
  local c; c=$(git --git-dir "$T/origin.git" ls-tree -r --name-only main conflicts/ | head -n 1)
  check "other version saved" hub_has "$c" MAC
  check "one notice" [ "$(notices)" -eq 1 ]
  run mac; check "no second conflict" [ "$(git --git-dir "$T/origin.git" ls-tree -r --name-only main conflicts/ | wc -l)" -eq 1 ]
}
t_both_machines_edit_apart() {
  both; change "$T/mac/notes/$A" one MAC; pub mac "$T/mac/notes/$A"
  change "$T/xps/notes/$A" seven XPS; pub xps "$T/xps/notes/$A"; both; run mac
  check "both lines" [ "$(hub_text "notes/$A" | grep -cxE 'MAC|XPS')" -eq 2 ]
  check "mac" all_places mac "$A"; check "xps" all_places xps "$A"
}
t_places_with_different_edits_are_joined() {
  both; change "$T/mac/notes/$A" one NOTES; change "$T/mac/sync/ai-notes/$A" four SYNC
  change "$T/mac/sync/AI-Vault/AI Sessions/$A" seven VAULT; run mac
  check "all three edits" [ "$(hub_text "notes/$A" | grep -cxE 'NOTES|SYNC|VAULT')" -eq 3 ]
  check "places" all_places mac "$A"; check "nothing waits" [ "$(notices)" -eq 0 ]
}
t_places_with_the_same_line_keep_both() {
  both; change "$T/mac/notes/$A" one NOTES; change "$T/mac/sync/ai-notes/$A" one SYNC; run mac
  check "one in the note" [ "$(hub_text "notes/$A" | grep -cxE 'NOTES|SYNC')" -eq 1 ]
  local c; c=$(git --git-dir "$T/origin.git" ls-tree -r --name-only main conflicts/ | head -n 1)
  check "the other is saved" [ "$(hub_text "$c" | grep -cxE 'NOTES|SYNC')" -eq 1 ]
  check "places" all_places mac "$A"
}
t_late_old_copy_is_not_uploaded() {
  both; cp -p "$T/mac/notes/$A" "$T/old"; change "$T/web/notes/$A" two NEW; web_push; both
  cp "$T/old" "$T/mac/notes/$A"; cp "$T/old" "$T/mac/sync/ai-notes/$A"; cp "$T/old" "$T/mac/sync/AI-Vault/AI Sessions/$A"
  rm -rf "$T/mac/sync/.publish-history"          # even without the publish ledger
  run mac
  check "hub keeps the new one" hub_has "notes/$A" NEW; check "mac repaired" all_places mac "$A"
  check "no upload" [ "$(hub_count)" -eq 2 ]
}
t_late_middle_version_is_not_a_restore() {
  # The xps version reaches the mac by pCloud only after the web has already replaced it.
  both; change "$T/xps/notes/$A" two MIDDLE; pub xps "$T/xps/notes/$A"; run xps; cp "$T/xps/notes/$A" "$T/middle"
  git -C "$T/web" pull -q --ff-only origin main; change "$T/web/notes/$A" five NEWEST; web_push; sleep 1.1
  cp "$T/middle" "$T/mac/notes/$A"; run mac
  check "newest text kept" hub_has "notes/$A" NEWEST; check "middle text kept" hub_has "notes/$A" MIDDLE
  check "mac" all_places mac "$A"
}
t_edit_on_a_late_old_copy_keeps_the_newer_text() {
  both; cp -p "$T/mac/notes/$A" "$T/old"; change "$T/web/notes/$A" two NEW; web_push; both
  change "$T/old" six EDIT; cp "$T/old" "$T/mac/notes/$A"; pub mac "$T/mac/notes/$A"; run mac
  check "newer text kept" hub_has "notes/$A" NEW; check "edit kept" hub_has "notes/$A" EDIT
  check "mac" all_places mac "$A"
}
t_rewriting_the_newest_text_of_another_app_works() {
  both; change "$T/web/notes/$A" four "four\\nfrom the web"; web_push; both
  change "$T/mac/notes/$A" "from the web" "better words"; pub mac "$T/mac/notes/$A"; run mac
  check "new words" hub_has "notes/$A" "better words"
  check "old words gone" [ "$(hub_text "notes/$A" | grep -c "from the web")" -eq 0 ]
  check "no notice" [ "$(notices)" -eq 0 ]
}
t_taking_back_your_own_text_works() {
  both; printf 'mistake\n' >> "$T/mac/notes/$A"; run mac; check "there" hub_has "notes/$A" mistake
  grep -v mistake "$T/mac/notes/$A" | sed 's/^six$/SIX/' > "$T/tmp"; cat "$T/tmp" > "$T/mac/notes/$A"; run mac
  check "new edit" hub_has "notes/$A" SIX; check "gone" [ "$(hub_text "notes/$A" | grep -c mistake)" -eq 0 ]
}
t_restore_of_an_old_version() {
  both; cp "$T/mac/notes/$A" "$T/$A"; change "$T/web/notes/$A" two NEW; web_push; both; sleep 1.1
  pub mac --force "$T/$A"; run mac; run xps
  check "hub has the old text again" hub_has "notes/$A" two; check "xps too" has "$T/xps/notes/$A" two
}
t_missing_note_comes_back() {
  both; rm "$T/mac/notes/$B"; run mac
  check "back" all_places mac "$B"; check "still in the hub" hub_has "notes/$B" "beta text"
}
t_removed_from_hub_is_not_uploaded_again() {
  both; git -C "$T/web" rm -q "notes/$B"; web_push; both; run mac
  check "not in the hub" hub_lacks_file "notes/$B"; check "still here" [ -f "$T/mac/notes/$B" ]
  printf 'more\n' >> "$T/mac/notes/$B"; run mac
  check "a new edit brings it back" hub_has "notes/$B" more
}
t_secret_stays_here() {
  both; printf 'TOPSECRET\n' > "$T/mac/notes/secret note.md"; change "$T/mac/notes/$A" two OK; run mac
  check "secret not uploaded" hub_lacks_file "notes/secret note.md"
  check "the other note is" hub_has "notes/$A" OK
  check "one notice" [ "$(notices)" -eq 1 ]
  run mac; check "still one notice" [ "$(notices)" -eq 1 ]
  check "WARN in the log" grep -q " WARN " "$T/mac/sync.log"
  printf 'clean\n' > "$T/mac/notes/secret note.md"; run mac
  check "uploaded when clean" hub_has "notes/secret note.md" clean
  check "log is OK again" contains "$(tail -n 1 "$T/mac/sync.log")" " OK "
}
t_secret_in_a_conflict_stays_here() {
  both; change "$T/web/notes/$A" two WEB; web_push; change "$T/mac/notes/$A" two TOPSECRET; run mac
  check "no conflict file" [ -z "$(git --git-dir "$T/origin.git" ls-tree -r --name-only main conflicts/)" ]
  check "local text kept" has "$T/mac/notes/$A" TOPSECRET
}
t_no_scanner_no_upload() {
  both; change "$T/mac/notes/$A" two X; LEAKS=/nonexistent run mac
  check "FAIL" [ "$RC" -eq 1 ]; check "nothing uploaded" [ "$(hub_count)" -eq 1 ]
}
t_excluded_files_stay_here() {
  both; mkdir -p "$T/mac/notes/health"; echo x > "$T/mac/notes/health/a.md"; echo x > "$T/mac/notes/bank-2026.md"
  echo x > "$T/mac/notes/note (conflicted).md"; run mac
  check "nothing uploaded" [ "$(hub_count)" -eq 1 ]
}
t_empty_folder_stops() {
  both; rm "$T"/mac/notes/*.md; run mac
  check "FAIL" [ "$RC" -eq 1 ]; check "hub untouched" [ "$(hub_count)" -eq 1 ]
}
t_emptied_note_waits() {
  both; : > "$T/mac/notes/$A"; pub mac "$T/mac/notes/$A"; run mac
  check "hub keeps the text" hub_has "notes/$A" two; check "waits" contains "$OUT" "it is empty"
}
t_many_changes_stop() {
  both; local i; for i in $(seq 1 61); do echo "$i" > "$T/mac/notes/n$i.md"; done; run mac
  check "FAIL" [ "$RC" -eq 1 ]; check "nothing uploaded" [ "$(hub_count)" -eq 1 ]
  run mac --allow-many; check "permitted" hub_has notes/n61.md 61
}
t_offline_changes_nothing() {
  both; mv "$T/origin.git" "$T/away.git"; change "$T/mac/notes/$A" two OFF; run mac
  check "FAIL" [ "$RC" -eq 1 ]; check "no notice yet" [ "$(notices)" -eq 0 ]
  run mac; check "notice on the second" [ "$(notices)" -eq 1 ]
  run mac; run mac; check "one notice only" [ "$(notices)" -eq 1 ]
  mv "$T/away.git" "$T/origin.git"; run mac; check "catches up" hub_has "notes/$A" OFF
}
t_first_sync_with_a_different_copy_waits() {
  mkdir -p "$T/mac/notes"; printf '# alpha\n\nother\n' > "$T/mac/notes/$A"; run mac
  check "kept here" has "$T/mac/notes/$A" other; check "hub untouched" [ "$(hub_count)" -eq 1 ]
  check "says why" contains "$OUT" "first sync"
}
t_names_with_spaces_and_accents() {
  both; echo x > "$T/mac/notes/Café & plan's (v2).md"; both
  check "xps has it" all_places xps "Café & plan's (v2).md"
}
t_index_is_the_same_as_the_hub_tool() {
  [ -n "${HUB_INDEX_TOOL:-}" ] || { SKIP=1; return; }
  mkdir -p "$T/web/tools"; cp "$HUB_INDEX_TOOL" "$T/web/tools/make-index.py"; web_push
  both; printf '# T | x\n' > "$T/mac/notes/zed.md"; run mac; web_pull
  cp "$T/web/INDEX.md" "$T/was"; python3 "$T/web/tools/make-index.py" >/dev/null
  check "same text" cmp -s "$T/was" "$T/web/INDEX.md"
}
t_real_gitleaks() {
  command -v gitleaks >/dev/null || { SKIP=1; return; }
  both; printf 'key = "%s%s"\n' ghp_ "$(LC_ALL=C tr -dc A-Za-z0-9 < /dev/urandom | head -c 36)" > "$T/mac/notes/key.md"
  echo fine > "$T/mac/notes/fine.md"; LEAKS=$(command -v gitleaks) run mac
  check "key not uploaded" hub_lacks_file notes/key.md; check "fine uploaded" hub_has notes/fine.md fine
}

for t in $(declare -F | awk '{print $3}' | grep "^t_${1:-}"); do
  BAD=0; SKIP=0; setup; "$t"
  if [ "$SKIP" -eq 1 ]; then echo "SKIP ${t#t_}"
  elif [ "$BAD" -eq 0 ]; then echo "PASS ${t#t_}"
  else echo "FAIL ${t#t_}"; printf '%s\n' "$OUT" | sed 's/^/      /' | head -n 12; FAILED=1; fi
  rm -rf "$T"
done
exit "$FAILED"
