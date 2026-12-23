#!/usr/bin/env bash
# Tests for bluefin/scripts/clean-to-delete.sh. A ctime cannot be set, so a fake "find" in a copy of
# the script reads the age in days from the mtime instead. The real home folder is not touched.
# Run: bash bluefin/tests/clean-to-delete.test.sh     Prints PASS/FAIL; exits non-zero on a failure.
set -u
HERE=$(cd "$(dirname "$0")" && pwd); FAILED=0
T=$(mktemp -d); export HOME="$T/home"; D="$HOME/ai/_to_delete"; S="$HOME/.local/state/clean-to-delete"
mkdir -p "$D" "$S" "$T/bin"
printf '#!/bin/bash\nexec /usr/bin/find "${@/#-ctime/-mtime}"\n' > "$T/bin/find"
printf '#!/bin/bash\nexit 0\n' > "$T/bin/notify-send"
chmod +x "$T/bin/"*; export PATH="$T/bin:$PATH"
run() { bash "$HERE/../scripts/clean-to-delete.sh" > "$T/out" 2>&1; }
last() { tail -n1 "$HOME"/ai/notes/health/clean-to-delete-*.log 2>/dev/null; }
check() { local n=$1; shift; if "$@" >/dev/null 2>&1; then echo "PASS $n"; else echo "FAIL $n ($(last))"; FAILED=1; fi; }
has() { grep -qF -- "$1" <<< "$(last)"; }
old() { touch -d "$1 days ago" "${@:2}"; }
reminded() { printf '%s\t%s\n' "$(( $(date +%s) - 8*86400 ))" "$1" >> "$S/notified"; }

mkdir "$D/moved"; echo x > "$D/moved/f"; old 90 "$D/moved/f"; reminded "$D/moved/f"
run; check "a folder moved today: no old file in it is deleted" test -e "$D/moved/f"
mkdir "$D/moved2"; echo x > "$D/moved2/f"; old 90 "$D/moved2/f"
run; check "and no reminder is shown for it" has "reminders shown 0"
old 30 "$D/moved"; run
check "a folder that arrived 30 days ago, reminded 8 days ago: deleted" test ! -e "$D/moved/f"
echo x > "$D/single"; old 15 "$D/single"; run
check "a single file is reminded after 14 days" has "reminders shown 1"
check "and is not deleted yet" test -e "$D/single"
mkdir "$D/many"; (cd "$D/many" && for i in $(seq 1 4000); do : > "a-rather-long-file-name-to-fill-the-pipe-$i"; done)
find "$D/many" -type f -print0 | xargs -0 touch -d '15 days ago'; old 15 "$D/many"
run; check "4000 files at once do not stop the script" has "reminders shown 4000"
echo "Test folder: $T"; exit "$FAILED"
