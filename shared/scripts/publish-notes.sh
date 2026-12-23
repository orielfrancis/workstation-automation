#!/bin/bash
# publish-notes.sh - put a note in every notes location, from whichever machine you are on.
#
# Usage:
#   publish-notes.sh FILE [FILE...]       publish notes; the newest version goes to every place
#   publish-notes.sh --archive FILE...    same, then MOVE each original into a "published"
#                                         folder beside it (e.g. ~/Downloads/published/)
#   publish-notes.sh --downloads          publish every .md file in ~/Downloads, then archive them
#   publish-notes.sh --force FILE...      make exactly this FILE the current version everywhere
#   publish-notes.sh --check              read only: list notes whose copies differ
#   publish-notes.sh --history NAME       list the saved versions of one note
#   publish-notes.sh --where              show the places and whether each one exists
#   publish-notes.sh --versions NAME      for scripts: what the ledger knows about one note
#
# Places (the same three on every machine; Craft is written by Claude, not by this script):
#   1. ~/ai/notes                    pCloud
#   2. <syncshared>/ai-notes         Syncthing: ~/syncshared on the Mac, ~/Documents/syncshared on Linux
#   3. <AI-Vault>/AI Sessions        Obsidian, only the vault named AI-Vault
#
# Why it can run on any machine: pCloud and Syncthing deliver at different speeds, so a machine
# can hold an old copy for a while. This script never lets an old copy replace a newer one:
#   - Each publish adds a line to a ledger: which version of which note replaced which version.
#     Each machine writes only its own ledger file, so the ledgers cannot conflict.
#   - A copy that the ledger knows as replaced is OLD: it is brought up to date, never spread.
#     Exception: a copy in a notes folder that was written after the last publish. That can be an edit
#     that went back to an earlier text on purpose, so nothing is changed and --force FILE settles it.
#     The sync job (notes-sync.py) does not ask: it brings such a copy up to date.
#   - A copy that the ledger does not know is a new edit: it becomes the current version.
#   - Two edits that were made apart from each other are NOT decided here: nothing is changed,
#     both files are named, and --force FILE settles it.
#   - Every version that is replaced is saved first, so nothing is lost.
# Ledgers and saved versions: <syncshared>/.publish-history (Syncthing shares it).
#
# After a publish it starts notes-sync.py, which uploads the notes to the private GitHub repo (the
# notes hub). Without that job on this machine, or without a network, the three places still work.
#
# Exit codes: 0 all done, 1 error, 3 at least one note needs your decision or is still arriving.
# Undo a publish: --history NAME shows the saved versions; run --force on the one you want back.
# Tests: bash shared/tests/publish-notes.test.sh
#
# Runs on both machines, also with the macOS system bash 3.2: no mapfile, no associative arrays.

set -u
export LC_ALL=C

case "$(uname -s)" in
  Darwin) DEFAULT_SYNC="$HOME/syncshared" ;;
  *)      DEFAULT_SYNC="$HOME/Documents/syncshared" ;;
esac
# The PN_ variables are for the tests.
NOTES_DIR="${PN_NOTES:-$HOME/ai/notes}"
SYNC_BASE="${PN_SYNC:-$DEFAULT_SYNC}"
SYNC_DIR="$SYNC_BASE/ai-notes"
HISTORY="$SYNC_BASE/.publish-history"
DOWNLOADS="${PN_DOWNLOADS:-$HOME/Downloads}"
HOST=$(printf '%s' "${PN_HOST:-$(hostname -s)}" | tr -c 'A-Za-z0-9._-' '_')
# Leave empty to find the AI-Vault automatically, or set a full path to force one.
AI_VAULT_PATH="${PN_VAULT:-}"
VAULT_SUBFOLDER="${OBSIDIAN_SUBFOLDER:-AI Sessions}"
TAB=$(printf '\t')

show_help() { sed -n '2,/^$/p' "$0" | sed 's/^# \{0,1\}//'; }

find_vault() {
  local cfg p c
  if [ -n "$AI_VAULT_PATH" ]; then
    [ -d "$AI_VAULT_PATH" ] && { printf '%s\n' "$AI_VAULT_PATH"; return 0; }
    return 1
  fi
  # 1) Obsidian's own list of vaults (macOS, Linux, Linux Flatpak)
  for cfg in "$HOME/Library/Application Support/obsidian/obsidian.json" \
             "$HOME/.config/obsidian/obsidian.json" \
             "$HOME/.var/app/md.obsidian.Obsidian/config/obsidian/obsidian.json"; do
    [ -f "$cfg" ] || continue
    p=$(grep -oE '"path" *: *"[^"]*/AI-Vault/?"' "$cfg" | head -n 1 | sed 's/^"path" *: *"//; s#/*"$##; s#\\/#/#g')
    if [ -n "$p" ] && [ -d "$p" ]; then printf '%s\n' "$p"; return 0; fi
  done
  # 2) Usual places
  for c in "$SYNC_BASE/AI-Vault" "$HOME/Documents/AI-Vault" "$HOME/AI-Vault"; do
    [ -d "$c" ] && { printf '%s\n' "$c"; return 0; }
  done
  return 1
}

DESTS=("$NOTES_DIR" "$SYNC_DIR")
VAULT=""
if VAULT=$(find_vault); then DESTS+=("$VAULT/$VAULT_SUBFOLDER"); fi

hash_files() {  # sha256 lines "HASH  PATH" for many files at once
  if command -v sha256sum >/dev/null 2>&1; then sha256sum -- "$@"; else shasum -a 256 -- "$@"; fi
}
sha() {
  if command -v sha256sum >/dev/null 2>&1; then sha256sum < "$1"; else shasum -a 256 < "$1"; fi | cut -c1-64
}
mtime() { stat -c %Y "$1" 2>/dev/null || stat -f %m "$1"; }
in_list() { case " $2 " in *" $1 "*) return 0 ;; esac; return 1; }   # in_list WORD "LIST"

# ---------- The ledger: EPOCH TIME HOST NAME HASH REPLACED(comma list or -) ----------
ledger_rows() {  # every machine's lines for one note name
  local l
  for l in "$HISTORY"/ledger/*.tsv; do
    [ -f "$l" ] || continue
    PN_NAME="$1" awk -F'\t' 'NF == 6 && $4 == ENVIRON["PN_NAME"]' "$l"
  done
}

# Sets KNOWN (every version the ledger has seen) and TIPS (versions that nothing has replaced).
# One tip is normal: the current version. Two tips mean two edits made apart from each other.
read_ledger() {
  local out
  out=$(ledger_rows "$1" | awk -F'\t' '
    { known[$5] = 1
      if ($1 + 0 >= last[$5] + 0) { last[$5] = $1 + 0; info[$5] = $3 "\t" $2 "\t" $6 }
      n = split($6, p, ",")
      for (i = 1; i <= n; i++) if (p[i] != "-" && p[i] != "") {
        known[p[i]] = 1                                  # $5 replaced p[i]
        if ($1 + 0 > when[p[i], $5] + 0) when[p[i], $5] = $1 + 0
      } }
    END { for (h in known) print "K\t" h
          for (h in last) {                              # replaced, and not brought back later?
            tip = 1
            for (c in last) if (when[h, c] + 0 > when[c, h] + 0) tip = 0
            if (tip) print "T\t" h "\t" last[h] "\t" info[h]
          } }')
  KNOWN=$(printf '%s\n' "$out" | awk -F'\t' '$1 == "K" { printf "%s ", $2 }')
  TIPS=$(printf '%s\n' "$out" | awk -F'\t' '$1 == "T" { printf "%s ", $2 }')
  TIP_COUNT=$(printf '%s\n' "$out" | grep -c "^T")
  HEAD_SHA=""; HEAD_EPOCH=0; HEAD_HOST=""; HEAD_TIME=""; HEAD_FROM=""
  # shellcheck disable=SC2034  # "kind" is only a placeholder for the first column
  IFS="$TAB" read -r kind HEAD_SHA HEAD_EPOCH HEAD_HOST HEAD_TIME HEAD_FROM <<EOT
$(printf '%s\n' "$out" | grep '^T' | sort -t "$TAB" -k3,3n | tail -n 1)
EOT
  HEAD_EPOCH=${HEAD_EPOCH:-0}
}

record() {  # record NAME HASH EPOCH "REPLACED HASHES"
  local from="" h
  for h in $4; do
    [ "$h" = "$2" ] && continue
    in_list "$h" "$(printf '%s' "$from" | tr ',' ' ')" || from="$from${from:+,}$h"
  done
  mkdir -p "$HISTORY/ledger" || return 1
  printf '%s\t%s\t%s\t%s\t%s\t%s\n' "$3" "$(date +%Y-%m-%dT%H:%M:%S%z)" "$HOST" "$1" "$2" "${from:--}" \
    >> "$HISTORY/ledger/$HOST.tsv"
}

find_version() {  # find_version NAME HASH: path of a saved version that arrived completely
  local v
  [ -n "$2" ] || return 1
  for v in "$HISTORY/versions/$1"/*-"$(printf '%s' "$2" | cut -c1-12)"/"$1"; do
    if [ -f "$v" ] && [ "$(sha "$v")" = "$2" ]; then printf '%s\n' "$v"; return 0; fi
  done
  return 1
}

save_version() {  # save_version NAME FILE HASH
  local dir
  find_version "$1" "$3" >/dev/null && return 0
  dir="$HISTORY/versions/$1/$(date +%Y%m%d-%H%M%S)-$(printf '%s' "$3" | cut -c1-12)"
  mkdir -p "$dir" && cp -p "$2" "$dir/$1" && cmp -s "$2" "$dir/$1"
}

# First run only: note which version every existing note has, so later edits can be compared.
seed_ledger() {
  local d f o name same list=() n=0
  for f in "$HISTORY"/ledger/*.tsv; do [ -f "$f" ] && return 0; done
  mkdir -p "$HISTORY/ledger" || return 1
  for d in "${DESTS[@]}"; do
    for f in "$d"/*; do
      [ -f "$f" ] || continue
      name=$(basename "$f"); same=1
      for o in "${DESTS[@]}"; do
        [ "$o" = "$d" ] && continue
        [ -f "$o/$name" ] || continue
        cmp -s "$f" "$o/$name" || same=0
      done
      [ "$same" -eq 1 ] && { list+=("$f"); n=$((n + 1)); }
    done
  done
  [ "$n" -eq 0 ] && return 0
  hash_files "${list[@]}" | PN_HOST="$HOST" PN_TIME="$(date +%Y-%m-%dT%H:%M:%S%z)" awk '
    { h = substr($0, 1, 64); name = substr($0, 67); sub(/^.*\//, "", name)
      if (length(h) == 64 && !(name in seen)) {
        seen[name] = 1; printf "1\t%s\t%s\t%s\t%s\t-\n", ENVIRON["PN_TIME"], ENVIRON["PN_HOST"], name, h } }' \
    >> "$HISTORY/ledger/$HOST.tsv"
  echo "First run: recorded the current version of $(wc -l < "$HISTORY/ledger/$HOST.tsv" | tr -d ' ') notes."
}

# Was FILE written without the changes that the other machine published last?
# Yes when FILE has none of the lines that the current version added, and still has a line
# that it removed (or it removed none).
written_apart() {  # written_apart CURRENT_FILE BEFORE_FILE(may be empty) FILE
  local added removed
  grep -qI . "$1" 2>/dev/null || return 1
  if [ -n "$2" ] && [ -s "$2" ]; then added=$(grep -vxFf "$2" -- "$1" | grep '[^[:space:]]')
  else added=$(grep '[^[:space:]]' "$1"); fi
  [ -n "$added" ] || return 1
  printf '%s\n' "$added" | grep -qxFf - -- "$3" && return 1
  [ -n "$2" ] || return 0
  removed=$(grep -vxFf "$1" -- "$2" | grep '[^[:space:]]')
  [ -n "$removed" ] || return 0
  printf '%s\n' "$removed" | grep -qxFf - -- "$3"
}

# Was FILE written in one of the places after the last publish? Then an earlier text in it can be an
# edit on purpose. A copy that a sync tool brought late normally keeps its old file time.
written_after_publish() {  # written_after_publish FILE NAME
  local d
  [ "$(mtime "$1")" -gt "$HEAD_EPOCH" ] || return 1
  for d in "${DESTS[@]}"; do [ "$1" -ef "$d/$2" ] && return 0; done
  return 1
}

decide() {  # decide NAME REASON FILE...: explain, change nothing
  local name=$1 reason=$2 f; shift 2
  echo "DECISION NEEDED  $name"
  echo "  $reason Nothing was changed. The versions are:"
  for f in "$@"; do echo "    $f"; done
  echo "  Combine them into one file if both have something you need, then run:"
  echo "    $0 --force FILE"
}

conflict_copies() {  # conflict_copies NAME: copies made by Syncthing or pCloud
  local d f stem=${1%.*}
  for d in "${DESTS[@]}"; do
    for f in "$d/$stem".sync-conflict-* "$d/$stem ("conflicted* "$d/$stem ["conflicted*; do
      [ -f "$f" ] && printf '%s\n' "$f"
    done
  done
}

publish_one() {  # 0 done, 1 error, 3 decision needed or still arriving
  local f=$1 name src_sha d h i n=0 unknown="" unknown_n=0 head_file="" before="" v t
  local win="" win_sha="" new_version=0 replaced="" changed=0 epoch now c
  local files=() hashes=() places=() found=()
  name=$(basename "$f")
  case "$name" in *"$TAB"*) echo "Error: the name has a tab in it: $name"; return 1 ;; esac
  src_sha=$(sha "$f") || { echo "Error: cannot read $f"; return 1; }
  read_ledger "$name"

  # Every different version that is on this machine now: the given file first, then the copies.
  places=("$f")
  for d in "${DESTS[@]}"; do places+=("$d/$name"); done
  for c in "${places[@]}"; do
    [ -f "$c" ] || continue
    h=$(sha "$c")
    in_list "$h" "${hashes[*]:-}" && continue
    files[n]=$c; hashes[n]=$h; n=$((n + 1))
    if [ "$h" = "$HEAD_SHA" ]; then head_file=$c
    elif ! in_list "$h" "$KNOWN"; then unknown="$unknown $((n - 1))"; unknown_n=$((unknown_n + 1)); fi
  done
  [ -n "$head_file" ] || head_file=$(find_version "$name" "$HEAD_SHA") || head_file=""

  if [ "$FORCE" -eq 1 ]; then
    win=$f; win_sha=$src_sha; new_version=1
    [ "$src_sha" = "$HEAD_SHA" ] && [ "$TIP_COUNT" -le 1 ] && new_version=0
  elif [ "$TIP_COUNT" -gt 1 ]; then
    # Two machines published different edits. Name every version that can be found.
    for t in $TIPS; do
      v=""
      for i in "${!hashes[@]}"; do
        [ "${hashes[$i]}" = "$t" ] && { v=${files[$i]}; break; }
      done
      [ -n "$v" ] || v=$(find_version "$name" "$t") || v="(version $(printf '%s' "$t" | cut -c1-12) is still arriving)"
      found+=("$v")
    done
    [ "$unknown_n" -gt 0 ] && found+=("$f  (the file you gave)")
    decide "$name" "Two edits were published apart from each other." "${found[@]}"
    return 3
  elif [ "$unknown_n" -eq 0 ]; then
    # Nothing new here: bring every place to the current version.
    if [ -z "$head_file" ]; then
      echo "STILL ARRIVING  $name"
      echo "  A newer version was published on $HEAD_HOST ($HEAD_TIME) and is not on this machine yet."
      echo "  Nothing was changed. Run the same command again in a few minutes."
      return 3
    fi
    if [ "$src_sha" != "$HEAD_SHA" ] && [ -z "${NOTES_SYNC_RUNNING:-}" ] && written_after_publish "$f" "$name"; then
      decide "$name" "The first file has the text of an earlier version, but it was written after the last publish. If you went back to that text on purpose, use --force on it." "$f" "$head_file"
      return 3
    fi
    win=$head_file; win_sha=$HEAD_SHA
  elif [ "$unknown_n" -eq 1 ]; then
    i=${unknown# }; win=${files[$i]}; win_sha=${hashes[$i]}; new_version=1
    if [ "$HEAD_EPOCH" -gt 1 ] && [ "$HEAD_HOST" != "$HOST" ]; then
      if [ -z "$head_file" ]; then
        echo "STILL ARRIVING  $name"
        echo "  This is a new edit, but a version from $HEAD_HOST ($HEAD_TIME) is not on this machine yet."
        echo "  Nothing was changed. Run the same command again in a few minutes."
        return 3
      fi
      before=$(find_version "$name" "${HEAD_FROM%%,*}") || before=""
      if written_apart "$head_file" "$before" "$win"; then
        decide "$name" "The new edit does not have the last changes from $HEAD_HOST ($HEAD_TIME)." "$win" "$head_file"
        return 3
      fi
    fi
  elif [ "$unknown_n" -eq 2 ] && [ -z "$HEAD_SHA" ] && [ "${hashes[0]}" = "$src_sha" ] && [ "${files[0]}" -nt "${files[1]}" ]; then
    # A note from before the ledger: the given file is the later one.
    win=$f; win_sha=$src_sha; new_version=1
  else
    decide "$name" "The copies on this machine have different edits." "${files[@]}"
    return 3
  fi

  # Save what is about to be replaced, then copy and verify. cp -p keeps the note's own time,
  # so a sync tool never sees an old note as a new one.
  if [ "$new_version" -eq 1 ]; then
    save_version "$name" "$win" "$win_sha" || { echo "Error: could not save $name in $HISTORY; nothing was changed"; return 1; }
    v=$(find_version "$name" "$win_sha") && win=$v
  fi
  for d in "${DESTS[@]}"; do
    [ -f "$d/$name" ] || continue
    h=$(sha "$d/$name"); [ "$h" = "$win_sha" ] && continue
    save_version "$name" "$d/$name" "$h" || { echo "Error: could not save the old $name; nothing was changed"; return 1; }
    replaced="$replaced $h"
  done
  if [ "$new_version" -eq 1 ]; then
    # The line goes in before the copies, so the other machine cannot see a copy without its line for long.
    now=${PN_NOW:-$(date +%s)}
    epoch=$now
    if [ "$win_sha" != "$src_sha" ]; then epoch=$(mtime "$win"); fi   # an edit found in another place: use its own time
    [ "$epoch" -gt "$HEAD_EPOCH" ] || epoch=$((HEAD_EPOCH + 1))
    [ "$FORCE" -eq 1 ] && replaced="$replaced $KNOWN"                # your choice replaces every other version
    record "$name" "$win_sha" "$epoch" "$HEAD_SHA $replaced" || { echo "Error: could not write the ledger; nothing was changed"; return 1; }
  fi
  for d in "${DESTS[@]}"; do
    if [ -f "$d/$name" ] && cmp -s "$win" "$d/$name"; then continue; fi
    if ! cp -p "$win" "$d/$name" || ! cmp -s "$win" "$d/$name"; then
      echo "Error: copy or check failed: $d/$name"; return 1
    fi
    echo "  updated  $d/"
    changed=$((changed + 1))
  done

  if [ "$win_sha" = "$src_sha" ]; then
    if [ "$changed" -eq 0 ]; then echo "published $name  (all ${#DESTS[@]} places already had it)"
    else echo "published $name  (${#DESTS[@]} places)"; fi
  else
    echo "published $name  (${#DESTS[@]} places), with a NEWER version than the file you gave"
    echo "  $f was an older copy${HEAD_HOST:+; the last publish was on $HEAD_HOST, $HEAD_TIME}."
  fi
  conflict_copies "$name" | sed 's/^/  note: a sync tool left a second copy: /'
  return 0
}

# Move a file into a folder without overwriting: an existing same-named file
# is renamed name.~1~, name.~2~, ...
safe_move() {
  local src="$1" dir="$2" name n=1
  name=$(basename "$src")
  mkdir -p "$dir" || return 1
  if [ -e "$dir/$name" ]; then
    while [ -e "$dir/$name.~$n~" ]; do n=$((n + 1)); done
    mv "$dir/$name" "$dir/$name.~$n~" || return 1
  fi
  mv "$src" "$dir/$name"
}

check_all() {  # read only
  local d f o name bad=0
  for d in "${DESTS[@]}"; do
    for f in "$d"/*; do
      [ -f "$f" ] || continue
      name=$(basename "$f")
      case "$name" in
        *.sync-conflict-*|*"(conflicted"*|*"[conflicted"*)
          echo "SECOND COPY  $f"; bad=$((bad + 1)); continue ;;
      esac
      for o in "${DESTS[@]}"; do
        [ "$o" = "$d" ] && break     # each pair once
        [ -f "$o/$name" ] || continue
        cmp -s "$f" "$o/$name" || { echo "DIFFERENT    $name"; echo "               $o/"; echo "               $d/"; bad=$((bad + 1)); break; }
      done
    done
  done
  if [ "$bad" -eq 0 ]; then echo "OK: every note has the same content in every place."; return 0; fi
  echo "$bad to look at. For a DIFFERENT note, run: $0 FILE"
  return 3
}

show_history() {
  local name v any=0
  name=$(basename "$1")
  read_ledger "$name"
  echo "Current version: ${HEAD_SHA:+$(printf '%s' "$HEAD_SHA" | cut -c1-12), published on $HEAD_HOST, $HEAD_TIME}"
  for v in "$HISTORY/versions/$name"/*/"$name"; do
    [ -f "$v" ] && { any=1; echo "  $v"; }
  done
  [ "$any" -eq 1 ] || echo "  No saved versions of $name."
  echo "To bring one back: $0 --force FILE"
}

ARCHIVE=0
FORCE=0
case "${1:-}" in
  --help|-h|"") show_help; exit 0 ;;
  --where)
    echo "Places on $HOST:"
    for d in "${DESTS[@]}"; do
      if [ -d "$d" ]; then echo "  ok        $d"; else echo "  will make $d"; fi
    done
    [ -z "$VAULT" ] && echo "  MISSING   the Obsidian AI-Vault (set AI_VAULT_PATH in $0)"
    echo "  history   $HISTORY"
    exit 0 ;;
  --check) check_all; exit $? ;;
  --history)
    [ -n "${2:-}" ] || { echo "Give a note name. Run: $0 --help"; exit 1; }
    show_history "$2"; exit 0 ;;
  --versions)
    [ -n "${2:-}" ] || { echo "Give a note name. Run: $0 --help"; exit 1; }
    read_ledger "$(basename "$2")"
    [ "$TIP_COUNT" -eq 1 ] && echo "current $HEAD_SHA $HEAD_EPOCH $HEAD_HOST"
    for f in $TIPS; do echo "tip $f"; done
    for f in $KNOWN; do echo "known $f"; done
    exit 0 ;;
  --downloads)
    ARCHIVE=1; shift
    set -- "$DOWNLOADS"/*.md ;;
  --archive) ARCHIVE=1; shift ;;
  --force) FORCE=1; shift ;;
  -*) echo "Unknown option: $1. Run: $0 --help"; exit 1 ;;
esac

if [ "$#" -eq 0 ]; then echo "No files given. Run: $0 --help"; exit 1; fi
# A pattern like ~/Downloads/*.md that matched nothing arrives as the literal text.
if [ "$#" -eq 1 ] && [ ! -e "$1" ]; then
  case "$1" in *'*'*) echo "Nothing to publish: no files match $1"; exit 0 ;; esac
fi
for f in "$@"; do
  [ -f "$f" ] || { echo "Not a file: $f"; exit 1; }
done
for d in "${DESTS[@]}"; do
  mkdir -p "$d" || { echo "Could not create $d"; exit 1; }
done
seed_ledger || { echo "Could not write $HISTORY"; exit 1; }

done_n=0; wait_n=0; err_n=0; moved=0
for f in "$@"; do
  publish_one "$f"
  case $? in
    0) done_n=$((done_n + 1)) ;;
    3) wait_n=$((wait_n + 1)); continue ;;
    *) err_n=$((err_n + 1)); continue ;;
  esac
  [ "$ARCHIVE" -eq 1 ] || continue
  in_place=0
  for d in "${DESTS[@]}"; do [ "$f" -ef "$d/$(basename "$f")" ] && in_place=1; done
  if [ "$in_place" -eq 1 ]; then
    echo "  kept     $f (it lives in a notes folder, so it was not archived)"
  else
    arch="$(cd "$(dirname "$f")" && pwd)/published"
    safe_move "$f" "$arch" || { echo "Move failed: $f -> $arch"; exit 1; }
    moved=$((moved + 1))
  fi
done

msg="Done: $done_n published to ${#DESTS[@]} places"
[ "$ARCHIVE" -eq 1 ] && msg="$msg; $moved moved to the published folder"
[ "$wait_n" -gt 0 ] && msg="$msg; $wait_n NOT published, see above"
[ "$err_n" -gt 0 ] && msg="$msg; $err_n FAILED, see above"
echo "$msg."

# Upload to the notes hub now, not at the next 5-minute run. The job starts this script too, and sets
# NOTES_SYNC_RUNNING, so the two never call each other in a circle. Not in the tests (PN_NOTES).
HUB_SYNC="$HOME/ai/sysadmin/notes-sync/notes-sync.py"
if [ -z "${NOTES_SYNC_RUNNING:-}${PN_NOTES:-}" ] && [ "$done_n" -gt 0 ] &&
   [ -f "$HUB_SYNC" ] && [ -f "$HOME/.local/state/notes-sync/last-ok" ]; then
  python3 "$HUB_SYNC" || echo "The notes are in all local places. The sync job tries the upload again within 5 minutes."
fi

if [ -z "$VAULT" ]; then
  echo "WARNING: the Obsidian AI-Vault was not found, so it has no copy. Set AI_VAULT_PATH in $0."
  exit 1
fi
[ "$err_n" -gt 0 ] && exit 1
[ "$wait_n" -gt 0 ] && exit 3
exit 0
