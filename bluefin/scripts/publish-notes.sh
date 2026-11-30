#!/usr/bin/env bash
# publish-notes.sh — copy note/runbook files to every place Oriel keeps them:
#   1. ~/ai/notes/                         (pCloud-synced)
#   2. ~/Documents/syncshared/ai-notes/    (Syncthing: Bluefin <-> Mac Mini)
#   3. AI-Vault/AI Sessions/               (Obsidian — ONLY the AI-Vault, never any other vault)
#
# Usage:
#   publish-notes.sh FILE [FILE...]   copy files to all three places (overwrites older copies)
#   publish-notes.sh --archive FILE...  same, then MOVE each original into a "published"
#                                       folder beside it (e.g. ~/Downloads/published/)
#   publish-notes.sh --where          show the three destinations
#
# How the AI-Vault is found (no questions asked):
#   It reads Obsidian's own vault list and picks the vault whose folder is named "AI-Vault".
#   If that ever fails, set the path once in AI_VAULT_PATH below.
#
# Optional: OBSIDIAN_SUBFOLDER="Some Folder" publish-notes.sh FILE...   (default: "AI Sessions")

set -euo pipefail

VAULT_NAME="AI-Vault"
AI_VAULT_PATH=""          # optional fixed path, e.g. "$HOME/Documents/AI-Vault"; leave empty to auto-find
SUBFOLDER="${OBSIDIAN_SUBFOLDER:-AI Sessions}"
DEST1="$HOME/ai/notes"
DEST2="$HOME/Documents/syncshared/ai-notes"

find_ai_vault() {
  if [ -n "$AI_VAULT_PATH" ]; then
    printf '%s\n' "$AI_VAULT_PATH"
    return
  fi
  local f
  for f in "$HOME/.config/obsidian/obsidian.json" \
           "$HOME/.var/app/md.obsidian.Obsidian/config/obsidian/obsidian.json"; do
    [ -f "$f" ] || continue
    python3 - "$f" "$VAULT_NAME" <<'PY'
import json, os, sys
try:
    data = json.load(open(sys.argv[1], encoding="utf-8"))
    for v in data.get("vaults", {}).values():
        p = v.get("path", "")
        if p and os.path.basename(os.path.normpath(p)) == sys.argv[2]:
            print(p)
except Exception:
    pass
PY
  done | head -n 1
}

VAULT="$(find_ai_vault)"
if [ -z "$VAULT" ] || [ ! -d "$VAULT" ]; then
  echo "Could not find the Obsidian vault named '$VAULT_NAME'."
  echo "Open the script with Vim and put its full path in AI_VAULT_PATH, e.g.:"
  echo "  AI_VAULT_PATH=\"\$HOME/Documents/AI-Vault\""
  exit 1
fi
DEST3="$VAULT/$SUBFOLDER"

ARCHIVE=0
moved=0
if [ "${1:-}" = "--archive" ]; then ARCHIVE=1; shift; fi

case "${1:-}" in
  --where) printf '1) %s\n2) %s\n3) %s\n' "$DEST1" "$DEST2" "$DEST3"; exit 0 ;;
  ""|-h|--help) sed -n '2,/^$/p' "$0"; exit 0 ;;
esac

# A pattern like ~/Downloads/*.md that matched nothing arrives as the literal text.
if [ "$#" -eq 1 ] && [ ! -e "$1" ] && [[ "$1" == *'*'* ]]; then
  echo "Nothing to publish: no files match $1"
  exit 0
fi

for f in "$@"; do
  [ -f "$f" ] || { echo "Not a file: $f"; exit 1; }
done

mkdir -p "$DEST1" "$DEST2" "$DEST3"
for f in "$@"; do
  name="$(basename "$f")"
  in_dest=0
  for d in "$DEST1" "$DEST2" "$DEST3"; do
    # -ef = "same file": the note already lives here, so copying it onto itself would fail.
    if [ "$f" -ef "$d/$name" ]; then
      echo "already in place  $name  in  $d/"
      in_dest=1
      continue
    fi
    cp -f "$f" "$d/$name"
    echo "copied  $name  ->  $d/"
  done
  if [ "$ARCHIVE" -eq 1 ] && [ "$in_dest" -eq 1 ]; then
    # Never move a note out of a notes folder.
    echo "kept    $name  (it already lives in a notes folder, so it was not archived)"
  elif [ "$ARCHIVE" -eq 1 ]; then
    arch="$(dirname "$f")/published"
    mkdir -p "$arch"
    # --backup=numbered: if an older file with the same name is already there,
    # keep it as name.md.~1~ instead of overwriting it.
    mv --backup=numbered -f "$f" "$arch/$name"
    echo "moved   $name  ->  $arch/"
    moved=$((moved + 1))
  fi
done
if [ "$ARCHIVE" -eq 1 ]; then
  echo "Done: ${#} file(s) published to 3 places; $moved moved to the published folder."
else
  echo "Done: ${#} file(s) published to 3 places."
fi
