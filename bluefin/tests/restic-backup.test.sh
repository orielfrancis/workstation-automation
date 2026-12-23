#!/usr/bin/env bash
# Tests for bluefin/scripts/restic-backup.sh.
#
# Each test makes a home folder with made-up files in a mktemp -d folder and a local restic
# repository beside it. A fake "docker" stands in for the Open WebUI container, and notices go
# to a file. Nothing leaves the machine, and the real home folder is not read.
# Needs restic, rclone, python3 and sqlite3 support in python3.
#
# Run: bash bluefin/tests/restic-backup.test.sh
# Prints PASS/FAIL per test; exits non-zero if any test failed.

# shellcheck disable=SC2088,SC2016  # list files hold a literal "~/", and file names a literal "$"
set -u
HERE=$(cd "$(dirname "$0")" && pwd)
SOURCE="$HERE/.."
FAILED=0
T=""

setup() {
  T=$(mktemp -d)
  export HOME="$T/home"
  mkdir -p "$HOME"/{.ssh,.hermes/tools,.t3/userdata,.local/state/rex,ai/notes,ai/_to_delete,.config/systemd/user,.config/App/Cache} "$T/app"
  echo "key" > "$HOME/.ssh/id_test"; echo "note" > "$HOME/ai/notes/a note.md"
  echo "unit" > "$HOME/.config/systemd/user/x.service"; echo "c" > "$HOME/.config/App/Cache/c"
  echo "t" > "$HOME/.hermes/tools/t"; echo "d" > "$HOME/ai/_to_delete/d"
  # A live WAL database whose newest row is only in the -wal file, held open like a running app.
  python3 -c '
import sqlite3, sys, time
c = sqlite3.connect(sys.argv[1]); c.execute("pragma journal_mode=wal"); c.execute("pragma wal_autocheckpoint=0")
c.execute("create table t(v)"); c.execute("insert into t values(42)"); c.commit()
open(sys.argv[2], "w").close(); time.sleep(120)' "$HOME/.hermes/state.db" "$T/ready" &
  HOLDER=$!
  while [ ! -e "$T/ready" ]; do sleep 0.1; done
  python3 -c 'import sqlite3,sys; c=sqlite3.connect(sys.argv[1]); c.execute("create table t(v)"); c.commit()' "$HOME/.t3/userdata/s [1] \$x.sqlite"
  cp "$SOURCE/scripts/restic-backup.sh" "$T/app/"
  printf '~/.ssh\n~/.hermes\n~/.t3\n~/.config\n~/ai\n' > "$T/app/include.txt"
  cp "$SOURCE/backup/exclude.txt" "$T/app/exclude.txt"
  printf '#!/bin/bash\nprintf "%%s|%%s\\n" "$1" "$2" >> "%s/notices"\n' "$T" > "$T/notify"
  # The fake container: runs the same Python code on a local folder.
  mkdir -p "$T/webui/cache" "$T/webui/uploads"; echo big > "$T/webui/cache/model"; echo up > "$T/webui/uploads/u"
  python3 -c 'import sqlite3,sys; c=sqlite3.connect(sys.argv[1]); c.execute("create table chat(v)"); c.commit()' "$T/webui/webui.db"
  cat > "$T/docker" <<DOCKER
#!/bin/bash
[ -e "$T/webui-down" ] && { echo "container is not running" >&2; exit 1; }
code="\${!#}"; exec python3 -c "\${code//\/app\/backend\/data/$T/webui}"
DOCKER
  chmod +x "$T/notify" "$T/docker"
  export RB_REPO="$T/repo" RB_NOTIFY="$T/notify" RB_DOCKER="$T/docker" RB_RETRY_WAIT=0
  unset RB_MAX_UPLOAD_MB
  LOGFILE="$HOME/ai/notes/health/restic-backup-$(hostname -s).log"
}
teardown() { kill "$HOLDER" 2>/dev/null; wait "$HOLDER" 2>/dev/null; }
rb() { bash "$T/app/restic-backup.sh" "$@" > "$T/out" 2>&1; }
rr() { restic -r "$T/repo" --password-file "$HOME/.config/restic/bluefin-password" "$@"; }
last() { tail -n 1 "$LOGFILE"; }
check() {  # check NAME COMMAND...
  local name=$1; shift
  if "$@" > /dev/null 2>&1; then echo "PASS $name"; else echo "FAIL $name"; FAILED=1; echo "     log: $(last 2>/dev/null)"; fi
}
has() { grep -qF -- "$1" <<< "$2"; }
hasnt() { ! has "$1" "$2"; }
lines() { [ "$(wc -l < "$LOGFILE")" -eq "$1" ]; }
age() { touch -d "$2 days ago" "$HOME/.local/state/restic-backup/$1"; }
row_in_backup() {  # the row that was only in the -wal file is in the restored copy
  rr dump latest "$HOME/.local/state/restic-backup/databases/.hermes/state.db" > "$T/r.db" \
    && [ "$(python3 -c 'import sqlite3,sys; print(sqlite3.connect(sys.argv[1]).execute("select v from t").fetchone()[0])' "$T/r.db")" = 42 ]
}

# --- init and first run ---
setup
rb run; check "run without a password file fails" has "FAIL no password file" "$(last)"
check "a failure shows a notice" has "Laptop backup failed" "$(cat "$T/notices")"
rb init; check "init creates the repository" rr cat config
check "the password file is private" [ "$(stat -c %a "$HOME/.config/restic/bluefin-password")" = 600 ]
check "init does not print the password" hasnt "$(cat "$HOME/.config/restic/bluefin-password")" "$(cat "$T/out")"
before=$(cat "$HOME/.config/restic/bluefin-password"); rb init
check "a second init changes nothing" [ "$before" = "$(cat "$HOME/.config/restic/bluefin-password")" ]
rb run; check "first run is OK" has " OK " "$(last)"
check "first run also prunes, checks and tests a restore" has "restore test: 4 folders" "$(last)"
check "one log line per run" lines 2
files=$(rr ls latest)
check "normal files are saved" has "$HOME/ai/notes/a note.md" "$files"
check "caches are left out" hasnt "App/Cache" "$files"
check "programs are left out" hasnt ".hermes/tools" "$files"
check "_to_delete is left out" hasnt "_to_delete" "$files"
check "the backup passwords are left out" hasnt "bluefin-password" "$files"
check "the live database is left out" hasnt "$HOME/.hermes/state.db" "$files"
check "the live -wal file is left out" hasnt "$HOME/.hermes/state.db-wal" "$files"
check "the safe copy holds the newest row" row_in_backup
check "a database with odd characters in its name is copied" has 'databases/.t3/userdata/s [1] $x.sqlite' "$files"
check "and its live file is left out" hasnt "$HOME/.t3/userdata/s [1]" "$files"
webui=$(rr dump latest "$HOME/.local/state/restic-backup/open-webui.tar" | tar -t)
check "Open WebUI's database and uploads are saved" has "uploads/u" "$webui"
check "Open WebUI's cache is left out" hasnt "cache" "$webui"

# --- later runs ---
rb run; check "second run skips the weekly and monthly work" hasnt "weekly" "$(last)"
age last-maintenance 7; rb run; check "the weekly work is due after 7 days" has "weekly: pruned" "$(last)"
echo '~/.kube' >> "$T/app/include.txt"; rb run
check "a missing path is a warning" has "WARN" "$(last)"
check "and the rest is still saved" has "backup:" "$(last)"
mkdir "$HOME/.kube"; echo k > "$HOME/.kube/config"; age last-maintenance 8; rb run
check "old copies are pruned also after the path list changed" [ "$(grep -c '^keep .* snapshots:' "$HOME/.local/state/restic-backup/forget.txt")" -eq 1 ]
touch "$T/webui-down"; rb run
check "a stopped Open WebUI is a warning" has "WARN" "$(last)"
check "and its last good archive stays in the backup" has "open-webui.tar" "$(rr ls latest)"
mv "$T/webui-down" "$T/webui-up"
chmod 000 "$HOME/ai/notes/a note.md"; rb run; chmod 600 "$HOME/ai/notes/a note.md"
check "an unreadable file is a warning" has "1 files could not be read" "$(last)"
head -c 3000000 /dev/urandom > "$HOME/ai/big"; RB_MAX_UPLOAD_MB=1 rb run
check "an unusually large upload is a warning" has "larger than 1 MB" "$(last)"
printf 'SQLite format 3\0broken' > "$HOME/.hermes/broken.db"; rb run
check "a damaged database is a warning" has "could not be copied safely, first: .hermes/broken.db" "$(last)"
check "and its file is still saved as it is" has "$HOME/.hermes/broken.db" "$(rr ls latest)"

# --- restore test ---
rb restore-test; check "the restore test passes" has "OK restore test" "$(last)"
echo "edited" > "$HOME/ai/notes/a note.md"; rb restore-test
check "a file edited after the backup is not an error" has "OK restore test" "$(last)"
touch -d "2020-01-01" "$HOME/ai/notes/a note.md"; rb restore-test
check "a difference in an unchanged file fails" has "FAIL restore test" "$(last)"

# --- failures ---
echo wrong > "$HOME/.config/restic/bluefin-password"; rb run
check "a wrong password fails with a clear reason" has "does not open the repository" "$(last)"
printf '%s\n' "$before" > "$HOME/.config/restic/bluefin-password"
mv "$T/repo" "$T/repo-away"; rb run
check "a missing repository fails" has "FAIL no backup repository" "$(last)"
RB_REPO="rest:http://127.0.0.1:9/" RB_TRY_TIMEOUT=2 rb run
check "an unreachable repository fails after 5 tries" has "cannot be reached after 5 tries" "$(last)"
n=$(wc -l < "$LOGFILE")
( flock 9; rb run ) 9> "$HOME/.local/state/restic-backup/lock"
check "a second run at the same time does nothing" lines "$n"
teardown

# --- the secureblue laptop's machine.conf: own password file, no databases, no Open WebUI ---
# RB_REPO from setup() still points at the local test repository; machine.conf keeps it.
setup
cp "$SOURCE/../secureblue/backup/machine.conf" "$T/app/machine.conf"
RB_PASSWORD_FILE="$HOME/.config/restic/oxps2-password"
rb init; check "secureblue: init uses its own password file" [ -s "$RB_PASSWORD_FILE" ]
check "secureblue: no Bluefin password file is made" [ ! -e "$HOME/.config/restic/bluefin-password" ]
rb run; check "secureblue: a run without databases or Open WebUI is OK" has " OK " "$(last)"
check "secureblue: it says there is nothing to copy" has "no databases to copy on this machine" "$(last)"
check "secureblue: no notice for a normal run" [ ! -e "$T/notices" ]
check "secureblue: files are saved" has "$HOME/ai/notes/a note.md" "$(restic -r "$T/repo" --password-file "$RB_PASSWORD_FILE" ls latest)"
check "secureblue: its password file is left out" hasnt "oxps2-password" "$(restic -r "$T/repo" --password-file "$RB_PASSWORD_FILE" ls latest)"
teardown
# --- the Bazzite laptop's machine.conf: own password file, Hermes databases, no Open WebUI ---
setup
cp "$SOURCE/../bazzite/backup/machine.conf" "$T/app/machine.conf"
RB_PASSWORD_FILE="$HOME/.config/restic/oxps3-bazz-password"
rb init; check "bazzite: init uses its own password file" [ -s "$RB_PASSWORD_FILE" ]
check "bazzite: no Bluefin password file is made" [ ! -e "$HOME/.config/restic/bluefin-password" ]
rb run; check "bazzite: a run without Open WebUI is OK" has " OK " "$(last)"
check "bazzite: the Hermes database is copied safely" has "databases/.hermes/state.db" "$(restic -r "$T/repo" --password-file "$RB_PASSWORD_FILE" ls latest)"
check "bazzite: no notice for a normal run" [ ! -e "$T/notices" ]
check "bazzite: files are saved" has "$HOME/ai/notes/a note.md" "$(restic -r "$T/repo" --password-file "$RB_PASSWORD_FILE" ls latest)"
check "bazzite: its password file is left out" hasnt "oxps3-bazz-password" "$(restic -r "$T/repo" --password-file "$RB_PASSWORD_FILE" ls latest)"
teardown
echo "Test folder: $T"
exit "$FAILED"
