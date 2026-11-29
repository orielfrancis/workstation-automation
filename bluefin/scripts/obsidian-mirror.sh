#!/usr/bin/env bash
# obsidian-mirror.sh
# One-way copy of ~/ai/notes into the AI-Vault, at 95-Mirror/ai-notes.
#
# - ~/ai/notes stays the master copy. Nothing in ~/ai/notes is ever changed.
# - Mirrored files are made read-only, so an edit in Obsidian can't be silently
#   overwritten by the next run. Edit the original in ~/ai/notes instead.
# - If a file disappears from ~/ai/notes, its mirror copy is MOVED to
#   95-Mirror/_removed/YYYY-MM-DD/, never deleted.
# - Safety stop: if ~/ai/notes looks empty or missing (for example, pCloud isn't
#   running), the script stops without touching the mirror.
#
# Usage:  obsidian-mirror.sh            # mirror now
#         obsidian-mirror.sh --dry-run  # show what would change, change nothing
#
# Runs every 30 minutes from the systemd user timer obsidian-mirror.timer.

set -euo pipefail

SRC="${OBSIDIAN_MIRROR_SRC:-$HOME/ai/notes}"
VAULT="${OBSIDIAN_VAULT:-$HOME/Documents/syncshared/AI-Vault}"
EXCLUDES="${OBSIDIAN_MIRROR_EXCLUDES:-$HOME/ai/sysadmin/obsidian/mirror-excludes.txt}"
MIN_FILES=5

DEST="$VAULT/95-Mirror/ai-notes"
REMOVED="$VAULT/95-Mirror/_removed/$(date +%F)"
DRY=0
[ "${1:-}" = "--dry-run" ] && DRY=1

say() { printf '%s  %s\n' "$(date '+%F %T')" "$*"; }

# --- Safety checks -----------------------------------------------------------
if [ ! -d "$VAULT" ]; then
  say "STOP: vault not found at $VAULT. Nothing changed."; exit 1
fi
if [ ! -d "$SRC" ]; then
  say "STOP: source not found at $SRC. Nothing changed."; exit 1
fi
count="$(find "$SRC" -type f | wc -l)"
if [ "$count" -lt "$MIN_FILES" ]; then
  say "STOP: $SRC has only $count files (expected at least $MIN_FILES). Is pCloud running? Nothing changed."
  exit 1
fi

# --- Build the rsync options --------------------------------------------------
# rsync's --chmod takes a comma-separated list; these commas are not array separators.
# shellcheck disable=SC2054
opts=(-a --chmod=D755,F444 --exclude='*.sync-conflict-*' --exclude='.~lock.*')
if [ -f "$EXCLUDES" ]; then
  opts+=(--exclude-from="$EXCLUDES")
fi

mkdir -p "$DEST"

# --- Step 1: find files that were removed from the source ---------------------
# rsync lists what --delete WOULD remove, without removing anything.
mapfile -t gone < <(rsync "${opts[@]}" --delete --dry-run --out-format='%i|%n' "$SRC/" "$DEST/" \
                    | awk -F'|' '$1 ~ /^\*deleting/ {print $2}')

# --- Step 2: move each removed file into the dated _removed folder ------------
moved=0
for rel in "${gone[@]}"; do
  rel="${rel%/}"
  [ -e "$DEST/$rel" ] || continue          # already moved along with its folder
  if [ "$DRY" -eq 1 ]; then
    say "would move to _removed: $rel"
  else
    mkdir -p "$REMOVED/$(dirname "$rel")"
    mv "$DEST/$rel" "$REMOVED/$rel"
  fi
  moved=$((moved + 1))
done

# --- Step 3: copy new and changed files ---------------------------------------
if [ "$DRY" -eq 1 ]; then
  changed="$(rsync "${opts[@]}" --dry-run --out-format='%i|%n' "$SRC/" "$DEST/" | command grep -c '^>f' || true)"
  say "DRY RUN: $changed files would be copied or updated, $moved removed items would move to _removed. Nothing changed."
  exit 0
fi
changed="$(rsync "${opts[@]}" --out-format='%i|%n' "$SRC/" "$DEST/" | command grep -c '^>f' || true)"

say "Mirror done: $changed copied or updated, $moved removed items (files or folders) moved to _removed. Source has $count files."
