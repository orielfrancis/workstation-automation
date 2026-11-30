#!/bin/bash
# publish-notes.sh (Mac Mini version) - copy note files to every notes location.
#
# Usage:
#   publish-notes.sh FILE [FILE...]       copy files to every location (newer copies overwrite older ones)
#   publish-notes.sh --archive FILE...    same, then MOVE each original into a "published"
#                                         folder beside it (e.g. ~/Downloads/published/)
#   publish-notes.sh --downloads          publish every .md file in ~/Downloads, then move
#                                         them into ~/Downloads/published/  (what pubmdnotes runs)
#   publish-notes.sh --where              show the destinations and whether each one exists
#   publish-notes.sh --help               show this help
#
# Destinations on the Mac Mini:
#   1. ~/ai/notes/                     (pCloud)
#   2. ~/syncshared/ai-notes/          (Syncthing - the Mac's folder moved out of ~/Documents on 2026-11-20)
#   3. <AI-Vault>/AI Sessions/         (Obsidian - found automatically; skipped with a warning if not on this Mac)
# Craft is not handled here: Claude writes the Craft copy directly.
#
# Written for macOS: works with the built-in bash 3.2 and the built-in (BSD) cp/mv.

set -u

NOTES_DIR="$HOME/ai/notes"
SYNC_DIR="$HOME/syncshared/ai-notes"
# Leave empty to find the AI-Vault automatically, or set a full path to force one.
AI_VAULT_PATH=""
VAULT_SUBFOLDER="AI Sessions"

show_help() { sed -n '2,/^$/p' "$0" | sed 's/^# \{0,1\}//'; }

find_vault() {
  if [ -n "$AI_VAULT_PATH" ]; then
    [ -d "$AI_VAULT_PATH" ] && { printf '%s\n' "$AI_VAULT_PATH"; return 0; }
    return 1
  fi
  # 1) Obsidian's own list of vaults
  local cfg="$HOME/Library/Application Support/obsidian/obsidian.json"
  if [ -f "$cfg" ]; then
    local p
    p=$(grep -o '"path":"[^"]*/AI-Vault"' "$cfg" | head -n 1 | sed 's/^"path":"//; s/"$//; s#\\/#/#g')
    if [ -n "$p" ] && [ -d "$p" ]; then printf '%s\n' "$p"; return 0; fi
  fi
  # 2) Usual places
  local c
  for c in \
    "$HOME/Documents/AI-Vault" \
    "$HOME/AI-Vault" \
    "$HOME/syncshared/AI-Vault" \
    "$HOME/Library/Mobile Documents/iCloud~md~obsidian/Documents/AI-Vault"; do
    [ -d "$c" ] && { printf '%s\n' "$c"; return 0; }
  done
  return 1
}

# Build the destination list (bash 3.2: plain indexed arrays only)
DESTS=()
setup_dests() {
  DESTS=("$NOTES_DIR" "$SYNC_DIR")
  VAULT=""
  if VAULT=$(find_vault); then
    DESTS+=("$VAULT/$VAULT_SUBFOLDER")
  fi
}

# Move a file into a folder without overwriting: an existing same-named file
# is renamed name.~1~, name.~2~, ... (the Mac's mv has no --backup option)
safe_move() {
  local src="$1" dir="$2" name n
  name=$(basename "$src")
  mkdir -p "$dir" || return 1
  if [ -e "$dir/$name" ]; then
    n=1
    while [ -e "$dir/$name.~$n~" ]; do n=$((n + 1)); done
    mv "$dir/$name" "$dir/$name.~$n~" || return 1
  fi
  mv "$src" "$dir/$name"
}

ARCHIVE=0
case "${1:-}" in
  --help|-h|"")
    show_help; exit 0 ;;
  --where)
    setup_dests
    echo "Destinations:"
    for d in "${DESTS[@]}"; do
      if [ -d "$d" ]; then echo "  ok        $d"; else echo "  will make $d"; fi
    done
    [ -z "$VAULT" ] && echo "  skipped   Obsidian AI-Vault (not found on this Mac - set AI_VAULT_PATH in $0 to choose one)"
    exit 0 ;;
  --downloads)
    ARCHIVE=1; shift
    set -- "$HOME"/Downloads/*.md
    if [ "$#" -eq 1 ] && [ ! -e "$1" ]; then
      echo "Nothing to publish: no .md files in $HOME/Downloads"
      exit 0
    fi ;;
  --archive)
    ARCHIVE=1; shift ;;
esac

if [ "$#" -eq 0 ]; then echo "No files given. Run: $0 --help"; exit 1; fi
for f in "$@"; do
  [ -f "$f" ] || { echo "Not a file: $f"; exit 1; }
done

setup_dests
[ -z "$VAULT" ] && echo "Note: Obsidian AI-Vault not found on this Mac - skipping it (see --where)."

for d in "${DESTS[@]}"; do
  mkdir -p "$d" || { echo "Could not create $d"; exit 1; }
done

count=0
moved=0
for f in "$@"; do
  name=$(basename "$f")
  in_dest=0
  for d in "${DESTS[@]}"; do
    # -ef = "same file": the note already lives here, so copying it onto itself would fail.
    if [ "$f" -ef "$d/$name" ]; then
      echo "already in place  $name  in  $d/"
      in_dest=1
      continue
    fi
    cp -p "$f" "$d/$name" || { echo "Copy failed: $f -> $d (stopping; $name was left where it is)"; exit 1; }
  done
  echo "published $name  (${#DESTS[@]} places)"
  if [ "$ARCHIVE" -eq 1 ] && [ "$in_dest" -eq 1 ]; then
    # Never move a note out of a notes folder.
    echo "kept      $name  (it already lives in a notes folder, so it was not archived)"
  elif [ "$ARCHIVE" -eq 1 ]; then
    arch="$(cd "$(dirname "$f")" && pwd)/published"
    safe_move "$f" "$arch" || { echo "Move failed: $f -> $arch"; exit 1; }
    echo "moved     $name  ->  $arch/"
    moved=$((moved + 1))
  fi
  count=$((count + 1))
done

if [ "$ARCHIVE" -eq 1 ]; then
  echo "Done: $count file(s) published to ${#DESTS[@]} places; $moved moved to the published folder."
else
  echo "Done: $count file(s) published to ${#DESTS[@]} places."
fi
