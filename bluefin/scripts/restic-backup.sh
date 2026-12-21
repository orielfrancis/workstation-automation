#!/usr/bin/env bash
# restic-backup.sh - encrypted, versioned, off-site backup of the laptop's AI work to pCloud.
#
# restic encrypts on the laptop before anything is uploaded; pCloud only ever sees encrypted
# chunks. rclone is restic's transport to pCloud. Copies kept: 7 daily, 5 weekly, 12 monthly.
# Based on mac/scripts/restic-backup.sh.
#
# Usage:
#   restic-backup.sh run          daily (restic-backup.timer, 03:00): copy the live databases
#                                 safely, then back up. Every 7 days also prune + integrity
#                                 check. Once a month also a restore test.
#   restic-backup.sh init         one-time: create the password file (if missing) and the
#                                 restic repository in pCloud
#   restic-backup.sh copies       only make the safe database copies (no upload)
#   restic-backup.sh restore-test run the restore test now
#   restic-backup.sh snapshots    list the backups
#
# Install: ~/ai/sysadmin/backup/restic-backup.sh, with include.txt and exclude.txt beside it
#          (all deployed by auto-deploy from workstation-automation bluefin/).
# Needs:   restic, rclone and python3 (part of Bluefin); an rclone remote named "pcloud".
# Password: ~/.config/restic/bluefin-password, mode 600. It is a file and not a keyring entry,
#          because the job also runs when nobody is logged in, and the keyring is locked then.
#          KEEP A COPY OF THAT PASSWORD IN 1PASSWORD: without it the backup cannot be restored.
# Log:     ~/ai/notes/health/restic-backup-<host>.log, one line per run (synced; the health
#          report lists FAIL/WARN and a backup older than 26 hours under "Needs you").
# Alerts:  a desktop notice on every FAIL or WARN.
#
# Databases: a plain copy of a database that is in use can be damaged. So every SQLite database
# of Hermes, T3 Code and Rex is first copied with SQLite's own backup function and checked. The
# backup holds that copy and leaves the live file out. To restore one, copy
# ~/.local/state/restic-backup/databases/<path> to ~/<path> while the app is stopped.
# Open WebUI's data comes out of its container the same way, as open-webui.tar.

set -u
umask 077
export PATH="/usr/bin:/usr/local/bin:/home/linuxbrew/.linuxbrew/bin"

HERE="$(cd "$(dirname "$0")" && pwd)"
# Another machine puts its own settings in machine.conf beside the script (the secureblue laptop:
# secureblue/backup/machine.conf). Bluefin has no such file and uses the defaults below.
if [ -f "$HERE/machine.conf" ]; then
  # shellcheck source=/dev/null
  . "$HERE/machine.conf"
fi
HOST=$(hostname -s)
LOG="$HOME/ai/notes/health/restic-backup-$HOST.log"
STATE="$HOME/.local/state/restic-backup"       # work files and database copies, overwritten each run
PASSWORD_FILE="${RB_PASSWORD_FILE:-$HOME/.config/restic/bluefin-password}"
# The RB_* settings exist for bluefin/tests/restic-backup.test.sh and for machine.conf.
# On Bluefin, normal use never sets them.
export RESTIC_REPOSITORY="${RB_REPO:-rclone:pcloud:Backups/restic-bluefin}"
export RESTIC_PASSWORD_FILE="$PASSWORD_FILE"
NOTIFY="${RB_NOTIFY:-notify-send}"
DOCKER="${RB_DOCKER:-docker}"
RETRY_WAIT="${RB_RETRY_WAIT:-60}"              # seconds between tries while the network comes up
TRY_TIMEOUT="${RB_TRY_TIMEOUT:-120}"            # seconds for one try; restic alone can retry for 15 minutes
MAX_UPLOAD_MB="${RB_MAX_UPLOAD_MB:-2000}"      # a larger daily upload is a warning
WEBUI_CONTAINER="open-webui"
WEBUI="${RB_WEBUI:-1}"                         # 0: this machine has no Open WebUI container
# Folders whose SQLite databases are copied safely. RB_DB_ROOTS="" means none on this machine.
read -r -a DB_ROOTS <<< "${RB_DB_ROOTS-.hermes .t3 .local/state/rex}"
# Every snapshot belongs to one group, also after include.txt changes. restic's default groups
# by path, and then old snapshots of a changed list would never be pruned.
GROUP="host,tags"
mkdir -p "$(dirname "$LOG")" "$STATE"

# Exactly ONE log line per run, labelled with the worst result of the run (OK < WARN < FAIL),
# so the health report, which reads the last line, never misses a warning.
LEVEL="OK"; PARTS=""
part() {  # part LEVEL TEXT
  PARTS="${PARTS:+$PARTS; }$2"
  case "$1" in FAIL) LEVEL="FAIL" ;; WARN) [ "$LEVEL" = "OK" ] && LEVEL="WARN" ;; esac
  return 0
}
notify() { "$NOTIFY" "$1" "$2" >/dev/null 2>&1 || true; }  # nobody logged in: the log still tells
finish() {  # write the run's single line; notify on WARN or FAIL
  printf '%s %s %s\n' "$(date +%Y-%m-%dT%H:%M:%S%z)" "$LEVEL" "$PARTS" | tee -a "$LOG"
  case "$LEVEL" in
    FAIL) notify "Laptop backup failed" "$PARTS. See $LOG" ;;
    WARN) notify "Laptop backup warning" "$PARTS. See $LOG" ;;
  esac
}
fail() { part FAIL "$1"; finish; exit 1; }
trap 'fail "stopped before it finished"' TERM INT HUP

first_error() {  # first_error FILE: the first error restic wrote, as plain text
  local msg
  msg=$(sed -n 's/.*"message":"\([^"]*\)".*/\1/p' "$1" | head -n 1 | sed 's/\\n/ /g')
  [ -n "$msg" ] || msg=$(grep -m 1 -iE 'fatal|error' "$1")
  printf '%s' "${msg:-no message}" | cut -c1-160
}

expand_list() {  # expand_list FILE: drop comments and blanks, turn a leading ~/ into $HOME/
  # shellcheck disable=SC2088  # a literal "~/" from the list file is meant here
  local line tilde_slash='~/'
  while IFS= read -r line || [ -n "$line" ]; do
    case "$line" in ""|\#*) continue ;; esac
    if [ "${line:0:2}" = "$tilde_slash" ]; then printf '%s/%s\n' "$HOME" "${line:2}"; else printf '%s\n' "$line"; fi
  done < "$1"
}

one_at_a_time() {
  exec 9> "$STATE/lock"
  flock -n 9 || { echo "Another backup run is active. Nothing was done."; exit 0; }
}

preflight() {
  local rc=0 try
  for tool in restic rclone python3; do
    command -v "$tool" >/dev/null || fail "$tool is not installed"
  done
  [ -s "$PASSWORD_FILE" ] || fail "no password file $PASSWORD_FILE (run: restic-backup.sh init)"
  [ -f "$HERE/include.txt" ] && [ -f "$HERE/exclude.txt" ] || fail "include.txt or exclude.txt missing beside the script"
  # After a boot or a resume the network can need a few minutes. Codes 10 (no repository) and
  # 12 (wrong password) do not go away by waiting.
  for try in 1 2 3 4 5; do
    rc=0; timeout "$TRY_TIMEOUT" restic cat config > /dev/null 2> "$STATE/preflight.err" || rc=$?
    case "$rc" in
      0)  return 0 ;;
      10) fail "no backup repository at $RESTIC_REPOSITORY (run: restic-backup.sh init)" ;;
      12) fail "the password in $PASSWORD_FILE does not open the repository" ;;
    esac
    [ "$try" -lt 5 ] && sleep "$RETRY_WAIT"
  done
  fail "the repository cannot be reached after 5 tries (last code $rc): $(first_error "$STATE/preflight.err")"
}

# Copies every SQLite database below the given folders. Arguments: home, target, include list,
# exclude list, folders. Prints "ok PATH" or "bad PATH: reason" for each database.
# shellcheck disable=SC2016  # Python code, not shell
PY_COPY='
import os, re, sqlite3, sys
home, target, inc, exc, *roots = sys.argv[1:]
PRUNE = {"hermes-agent", "installs", "tools", "cache", "logs", "backup-state", "node_modules"}
PRUNE_PATHS = {os.path.join(home, ".t3/runtime"), os.path.join(home, ".hermes/bin")}
def is_sqlite(path):
    try:
        with open(path, "rb") as f:
            return f.read(16) == b"SQLite format 3\0"
    except OSError:
        return False
def escape(path):  # restic exclude files know wildcards and $VARIABLES
    return re.sub(r"([\\*?\[])", r"\\\1", path).replace("$", "$$")
def open_ro(path):
    uri = "file:" + path.replace("%", "%25").replace("?", "%3f").replace("#", "%23") + "?mode=ro"
    con = sqlite3.connect(uri, uri=True, timeout=30)
    try:
        con.execute("select count(*) from sqlite_master").fetchone()
        return con
    except sqlite3.OperationalError:
        con.close()
        if os.path.exists(path + "-wal"):
            raise
        # A closed WAL database without its side files cannot open read-only the normal way.
        return sqlite3.connect(uri + "&immutable=1", uri=True, timeout=30)
def copy(src, dst):
    os.makedirs(os.path.dirname(dst), mode=0o700, exist_ok=True)
    tmp = dst + ".new"
    open(tmp, "wb").close()
    a = open_ro(src)
    b = sqlite3.connect(tmp)
    try:
        a.backup(b)
        b.execute("pragma journal_mode=delete")
        result = b.execute("pragma integrity_check").fetchone()[0]
    finally:
        b.close(); a.close()
    if result != "ok":
        raise sqlite3.DatabaseError("integrity check: " + str(result)[:80])
    os.replace(tmp, dst)
with open(inc, "w") as fi, open(exc, "w") as fe:
    for root in roots:
        for folder, dirs, files in os.walk(os.path.join(home, root)):
            dirs[:] = [d for d in dirs if d not in PRUNE and os.path.join(folder, d) not in PRUNE_PATHS]
            for name in sorted(files):
                src = os.path.join(folder, name)
                if os.path.islink(src) or not os.path.isfile(src) or not is_sqlite(src):
                    continue
                rel = os.path.relpath(src, home)
                dst = os.path.join(target, rel)
                try:
                    copy(src, dst)
                except (OSError, sqlite3.Error) as e:
                    print("bad " + rel + ": " + str(e)[:100])  # the live file stays in the backup
                    continue
                fi.write(dst + "\n")
                for suffix in ("", "-wal", "-shm", "-journal"):
                    fe.write(escape(src + suffix) + "\n")
                print("ok " + rel)
'

# Runs inside the Open WebUI container and writes one tar archive to standard output. The
# cache folder (models it can download again) is left out. Nothing in the volume changes.
PY_WEBUI='
import os, sqlite3, sys, tarfile, tempfile
data = "/app/backend/data"
with tempfile.TemporaryDirectory() as tmp, tarfile.open(fileobj=sys.stdout.buffer, mode="w|") as tar:
    n = 0
    for folder, dirs, files in os.walk(data):
        if folder == data:
            dirs[:] = [d for d in dirs if d != "cache"]
        for name in sorted(files):
            path = os.path.join(folder, name)
            if name.endswith(("-wal", "-shm", "-journal")):
                continue
            with open(path, "rb") as f:
                db = f.read(16) == b"SQLite format 3\0"
            source = path
            if db:
                n += 1
                source = os.path.join(tmp, str(n))
                a = sqlite3.connect("file:" + path + "?mode=ro", uri=True, timeout=30)
                b = sqlite3.connect(source)
                a.backup(b)
                b.execute("pragma journal_mode=delete")
                if b.execute("pragma integrity_check").fetchone()[0] != "ok":
                    sys.exit("integrity check failed: " + path)
                b.close(); a.close()
            tar.add(source, arcname=os.path.relpath(path, data))
'

make_copies() {  # safe copies of the live databases, in $STATE
  local n_ok n_bad
  : > "$STATE/db-include.list"; : > "$STATE/db-exclude.list"
  if [ "${#DB_ROOTS[@]}" -eq 0 ] && [ "$WEBUI" = 0 ]; then
    part OK "no databases to copy on this machine"
    return 0
  fi
  python3 -I -c "$PY_COPY" "$HOME" "$STATE/databases" "$STATE/db-include.list" \
    "$STATE/db-exclude.list" "${DB_ROOTS[@]}" > "$STATE/copies.txt" 2> "$STATE/copies.err" \
    || part WARN "the database copy stopped early (details: $STATE/copies.err)"
  n_ok=$(grep -c '^ok ' "$STATE/copies.txt"); n_bad=$(grep -c '^bad ' "$STATE/copies.txt")
  [ "$n_bad" -gt 0 ] && part WARN "$n_bad databases could not be copied safely, first: $(grep -m 1 '^bad ' "$STATE/copies.txt" | cut -c5-164)"
  [ "$n_ok" -eq 0 ] && part WARN "no database was found to copy"

  # Open WebUI. If this fails, the last good archive stays in the backup, and the run warns.
  if [ "$WEBUI" = 0 ]; then
    part OK "$n_ok databases copied"
  elif timeout 600 "$DOCKER" exec -i "$WEBUI_CONTAINER" python3 -c "$PY_WEBUI" \
       > "$STATE/open-webui.tar.new" 2> "$STATE/open-webui.err" \
     && tar -tf "$STATE/open-webui.tar.new" 2>/dev/null | grep -cx 'webui.db' > /dev/null; then
    mv -f "$STATE/open-webui.tar.new" "$STATE/open-webui.tar"
    part OK "$n_ok databases and Open WebUI copied"
  else
    part OK "$n_ok databases copied"
    part WARN "Open WebUI was not copied: $(tail -n 1 "$STATE/open-webui.err" | cut -c1-120)"
  fi
  [ -f "$STATE/open-webui.tar" ] && printf '%s\n' "$STATE/open-webui.tar" >> "$STATE/db-include.list"
  return 0
}

summary_field() {  # summary_field NAME: read a number from restic's JSON summary line
  grep '"message_type":"summary"' "$STATE/backup.json" | tail -n 1 | sed -n "s/.*\"$1\":\([0-9.]*\).*/\1/p"
}

do_backup() {
  local rc=0 path missing=0 first_missing="" had_parent=0 added mb text errors vanished
  : > "$STATE/include.list"
  while IFS= read -r path; do
    if [ -e "$path" ]; then printf '%s\n' "$path" >> "$STATE/include.list"
    else missing=$((missing + 1)); first_missing="${first_missing:-$path}"; fi
  done < <(expand_list "$HERE/include.txt")
  [ "$missing" -gt 0 ] && part WARN "$missing paths in include.txt do not exist, first: $first_missing"
  cat "$STATE/db-include.list" >> "$STATE/include.list"
  { expand_list "$HERE/exclude.txt"; cat "$STATE/db-exclude.list"; } > "$STATE/exclude.list"

  restic snapshots --tag daily --json 2>/dev/null | grep -c '"time"' > /dev/null && had_parent=1
  restic backup --json --retry-lock 10m --files-from-verbatim "$STATE/include.list" \
    --exclude-file "$STATE/exclude.list" --group-by "$GROUP" --tag daily \
    > "$STATE/backup.json" 2> "$STATE/backup.err" || rc=$?
  [ "$rc" -eq 0 ] || [ "$rc" -eq 3 ] || fail "restic backup exit $rc: $(first_error "$STATE/backup.err")"

  added=$(summary_field data_added_packed); added=${added:-0}; mb=$(( ${added%%.*} / 1048576 ))
  text="backup: $(summary_field files_new) new, $(summary_field files_changed) changed files, $mb MB uploaded, $(summary_field total_duration | cut -d. -f1)s"
  part OK "$text"
  if [ "$rc" -eq 3 ]; then
    # A temporary file that disappears during the run is normal on a laptop in use.
    errors=$(grep -c '"message_type":"error"' "$STATE/backup.err")
    vanished=$(grep '"message_type":"error"' "$STATE/backup.err" | grep -c 'no such file or directory')
    if [ "$errors" -gt 0 ] && [ "$errors" -eq "$vanished" ]; then
      part OK "$vanished temporary files disappeared during the run"
    else
      part WARN "$((errors - vanished)) files could not be read (details: $STATE/backup.err)"
    fi
  fi
  if [ "$had_parent" -eq 1 ] && [ "$mb" -gt "$MAX_UPLOAD_MB" ]; then
    part WARN "that upload is larger than $MAX_UPLOAD_MB MB: look for a new large folder to add to exclude.txt"
  fi
}

# The laptop can be off on any given day. So the weekly and monthly work is due by the date of
# its last success, not by the day of the week.
days_since() {  # days_since FILE: whole days since FILE was written, rounded; 9999 if it does not exist
  [ -f "$1" ] || { echo 9999; return; }
  echo $(( ($(date +%s) - $(stat -c %Y "$1") + 43200) / 86400 ))
}

do_maintenance() {  # drop old copies, then verify the repository
  restic unlock > /dev/null 2>&1   # removes only stale locks, for example after a power loss
  restic forget --retry-lock 10m --tag daily --group-by "$GROUP" \
    --keep-daily 7 --keep-weekly 5 --keep-monthly 12 --prune > "$STATE/forget.txt" 2>&1 \
    || fail "restic forget/prune failed: $(first_error "$STATE/forget.txt")"
  restic check --retry-lock 10m --read-data-subset=5% > "$STATE/check.txt" 2>&1 \
    || fail "restic integrity check failed: see $STATE/check.txt"
  touch "$STATE/last-maintenance"
  part OK "weekly: pruned, integrity check passed (5% read back)"
}

# Reads a tar stream and compares each file with the one on disk. Arguments: snapshot time.
# Nothing is written to disk, so the test leaves no copies of keys behind.
PY_COMPARE='
import os, sys, tarfile
taken = float(sys.argv[1])
same = changed = 0
bad = []
with tarfile.open(fileobj=sys.stdin.buffer, mode="r|") as tar:
    for m in tar:
        if not m.isfile():
            continue
        path = "/" + m.name.lstrip("/")
        restored = tar.extractfile(m).read()
        try:
            current = open(path, "rb").read()
            newer = os.stat(path).st_mtime > taken
        except OSError:
            changed += 1
            continue
        if current == restored:
            same += 1
        elif newer:
            changed += 1
        else:
            bad.append(path)
print(same, changed, len(bad))
for p in bad[:20]:
    print(p)
'

do_restore_test() {  # read sample folders back from pCloud and compare them with the originals
  local samples=(.ssh .config/systemd/user ai/notes .local/state/restic-backup/databases)
  local rel taken same changed bad n_same=0 n_changed=0 n_bad=0 n_tested=0
  taken=$(restic snapshots --tag daily --latest 1 --json 2>/dev/null | python3 -I -c '
import datetime, json, re, sys
t = max(s["time"] for s in json.load(sys.stdin))
t = re.sub(r"\.\d+", "", t).replace("Z", "+00:00")
print(int(datetime.datetime.fromisoformat(t).timestamp()))' 2>/dev/null)
  [ -n "$taken" ] || fail "restore test: no snapshot found"
  : > "$STATE/restore-test.txt"
  for rel in "${samples[@]}"; do
    [ -e "$HOME/$rel" ] || continue
    # pipefail in the subshell: a failed download must never look like an empty folder
    (set -o pipefail
     restic dump --tag daily --archive tar latest "$HOME/$rel" 2> "$STATE/dump.err" \
       | python3 -I -c "$PY_COMPARE" "$taken" > "$STATE/compare.txt" 2>> "$STATE/dump.err") \
      || fail "restore test: $rel could not be read back: $(first_error "$STATE/dump.err")"
    read -r same changed bad < "$STATE/compare.txt"
    { echo "== $rel"; cat "$STATE/compare.txt"; } >> "$STATE/restore-test.txt"
    n_same=$((n_same + same)); n_changed=$((n_changed + changed)); n_bad=$((n_bad + bad))
    n_tested=$((n_tested + 1))
  done
  if [ "$n_bad" -gt 0 ] || [ "$n_same" -eq 0 ]; then
    fail "restore test: $n_same files identical, $n_bad differ although unchanged since the backup (see $STATE/restore-test.txt)"
  fi
  touch "$STATE/last-restore-test"
  part OK "restore test: $n_tested folders, $n_same files identical, $n_changed changed since the backup (skipped)"
}

case "${1:-}" in
  run)
    one_at_a_time
    preflight
    make_copies
    do_backup
    [ "$(days_since "$STATE/last-maintenance")" -ge 7 ] && do_maintenance
    [ "$(days_since "$STATE/last-restore-test")" -ge 30 ] && do_restore_test
    finish ;;
  init)
    if [ ! -s "$PASSWORD_FILE" ]; then
      mkdir -p "$(dirname "$PASSWORD_FILE")"
      openssl rand -base64 33 > "$PASSWORD_FILE" || { echo "Could not write $PASSWORD_FILE"; exit 1; }
      echo "Created a backup password in $PASSWORD_FILE"
    fi
    echo "Keep a copy of the password in 1Password. Show it with:"
    echo "  cat $PASSWORD_FILE"
    rc=0; restic cat config > /dev/null 2> "$STATE/init.txt" || rc=$?
    case "$rc" in
      0)  echo "The repository already exists at $RESTIC_REPOSITORY. Nothing was changed."; exit 0 ;;
      10) ;;
      *)  echo "Cannot check the repository: $(first_error "$STATE/init.txt")"; exit 1 ;;
    esac
    restic init > "$STATE/init.txt" 2>&1 || { echo "restic init failed: $(first_error "$STATE/init.txt")"; exit 1; }
    echo "Created the repository at $RESTIC_REPOSITORY" ;;
  copies)       one_at_a_time; make_copies; cat "$STATE/copies.txt"; echo "$LEVEL $PARTS" ;;
  restore-test) one_at_a_time; preflight; do_restore_test; finish ;;
  snapshots)    preflight; restic snapshots ;;
  *) echo "usage: $0 run|init|copies|restore-test|snapshots"; exit 2 ;;
esac
