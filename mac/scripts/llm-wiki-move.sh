#!/bin/bash
# llm-wiki-move.sh - move the LLM Wiki out of ~/Documents so automations can reach it.
#
# Why: macOS privacy protection (TCC) blocks ~/Documents for SSH sessions and background
# jobs, so the XPS could not add session summaries to the wiki (decided 2026-11-29: no Full
# Disk Access for sshd). ~/obsidian is not protected, so after the move the XPS can copy
# summaries into raw/ and draft pages, which still wait for the owner's OK (wiki rules).
#
# Run it ON THE MAC in Terminal (not over SSH: SSH cannot read ~/Documents):
#   bash ~/dev/workstation-automation/mac/scripts/llm-wiki-move.sh check   read-only report
#   bash ~/dev/workstation-automation/mac/scripts/llm-wiki-move.sh move    quit Obsidian first
#   ... move --leave-icloud   required when iCloud "Desktop & Documents Folders" is on: the
#                             wiki is in iCloud today and will not be after the move
#   bash ~/dev/workstation-automation/mac/scripts/llm-wiki-move.sh undo    put it back
#
# move: backs up Obsidian's vault list, moves the folder (a rename on the same disk, so
# nothing is copied), leaves a link at the old path so anything that still uses it keeps
# working, points Obsidian at the new path, and verifies the file count.
# Nothing is deleted: undo moves the link to ~/ai/_to_delete/.
# macOS system bash 3.2: no mapfile, no associative arrays.

set -u
OLD="$HOME/Documents/obsidian/llm-wiki"
NEW="$HOME/obsidian/llm-wiki"
OBS_JSON="$HOME/Library/Application Support/obsidian/obsidian.json"
LOG="$HOME/ai/notes/health/llm-wiki-move-$(hostname -s).log"
STAMP=$(date +%Y%m%d-%H%M%S)

say()  { printf '%s\n' "$*"; }
ok()   { printf '  [ OK ]  %s\n' "$*"; }
info() { printf '  [INFO]  %s\n' "$*"; }
warn() { printf '  [WARN]  %s\n' "$*"; }
die()  { printf '\n  [STOP]  %s\n\nNothing was changed.\n' "$*" >&2; exit 1; }
log()  { mkdir -p "$(dirname "$LOG")"; printf '%s %s\n' "$(date +%Y-%m-%dT%H:%M:%S%z)" "$*" >> "$LOG"; }

obsidian_running() { pgrep -x Obsidian >/dev/null 2>&1; }
icloud_documents_on() { [ "$(defaults read com.apple.finder FXICloudDriveDocuments 2>/dev/null)" = "1" ]; }
count_files() { find "$1" -type f 2>/dev/null | wc -l | tr -d ' '; }
# iCloud can "optimize storage": a file then exists only in iCloud and the Mac keeps a
# placeholder (flag "dataless"). Moving a placeholder out of iCloud could lose the file.
count_dataless() { find "$1" -flags +dataless 2>/dev/null | wc -l | tr -d ' '; }

report() {
  say "LLM Wiki move: read-only check"
  say ""
  if [ -L "$OLD" ]; then
    info "Already moved: $OLD is a link to $(readlink "$OLD")"
  elif [ -d "$OLD" ]; then
    ok "Wiki found at $OLD ($(du -sh "$OLD" 2>/dev/null | cut -f1), $(count_files "$OLD") files)"
  else
    warn "No wiki at $OLD (if Terminal asked for access to Documents, allow it and run check again)"
  fi
  if [ -e "$NEW" ]; then info "$NEW exists"; else ok "$NEW is free"; fi
  if obsidian_running; then warn "Obsidian is running: quit it (Cmd+Q) before move or undo"; else ok "Obsidian is not running"; fi

  if [ -d "$OLD" ] && [ ! -L "$OLD" ]; then
    # ~/obsidian would be created in the home folder, so compare with that (check changes nothing).
    if [ "$(stat -f %d "$OLD")" = "$(stat -f %d "$HOME")" ]; then
      ok "Same disk: the move is an instant rename, nothing is copied"
    else
      warn "Different disks: move would copy; the script refuses this case"
    fi
    dl=$(count_dataless "$OLD")
    if [ "$dl" = "0" ]; then
      ok "All files are on this Mac (no iCloud-only placeholders)"
    else
      warn "$dl files exist only in iCloud. Download them first: brctl download \"$OLD\""
      warn "(or right-click the folder in Finder > Download Now), then run check again."
    fi
    if [ -d "$OLD/.git" ]; then
      info "The wiki is a git repo: $(git -C "$OLD" remote -v 2>/dev/null | head -n 1 || echo 'no remote')"
    else
      info "The wiki is not a git repo"
    fi
  fi

  say ""
  say "Backup and sync (moving out of ~/Documents can change these):"
  for key in FXICloudDriveDesktop FXICloudDriveDocuments FXICloudDriveEnabled; do
    info "Finder iCloud setting $key = $(defaults read com.apple.finder "$key" 2>/dev/null || echo 'not set')"
  done
  if icloud_documents_on; then
    warn "iCloud 'Desktop & Documents Folders' is ON: the wiki is in iCloud today and will NOT be after the move."
    warn "Decide its backup first (Time Machine, Syncthing or git). move needs --leave-icloud to go ahead."
  else
    ok "iCloud does not sync ~/Documents"
  fi
  info "Time Machine: $(tmutil destinationinfo 2>/dev/null | grep -m1 -E '^Name' || echo 'no destination found (or no permission to read it)')"

  say ""
  say "Obsidian vault list:"
  if [ -f "$OBS_JSON" ]; then
    if grep -qF "\"$OLD\"" "$OBS_JSON"; then ok "Lists the wiki at the old path; move will update it"
    elif grep -qF "\"$NEW\"" "$OBS_JSON"; then info "Already lists the new path"
    else info "Does not list the wiki at either path"; fi
  else
    info "Not found at $OBS_JSON"
  fi

  say ""
  say "Files that mention the old path (the link keeps them working; update them later):"
  {
    grep -rlIF "Documents/obsidian/llm-wiki" \
      "$HOME/.claude/CLAUDE.md" "$HOME/.claude/settings.json" "$HOME/Library/LaunchAgents" \
      "$HOME/.zshrc" "$HOME/.zprofile" "$HOME/.bashrc" "$HOME/ai/sysadmin" \
      "$HOME/Library/Application Support/Claude/claude_desktop_config.json" 2>/dev/null
    grep -rlIF --exclude-dir=.git --exclude-dir=node_modules "Documents/obsidian/llm-wiki" "$HOME/dev" 2>/dev/null
    [ -d "$OLD" ] && grep -rlIF --exclude-dir=.git --exclude-dir=.obsidian "Documents/obsidian/llm-wiki" "$OLD" 2>/dev/null
  } | sort -u | sed 's/^/  - /'
  say "  (end of list)"
}

cmd_move() {
  [ -L "$OLD" ] && die "Already moved: $OLD is a link to $(readlink "$OLD")."
  [ -d "$OLD" ] || die "No wiki at $OLD. If Terminal asked for access to Documents, allow it and try again."
  [ -e "$NEW" ] && die "$NEW already exists. Inspect it first."
  obsidian_running && die "Obsidian is running. Quit it (Cmd+Q), then run move again."
  if icloud_documents_on && [ "${1:-}" != "--leave-icloud" ]; then
    die "iCloud syncs ~/Documents, so the wiki would leave iCloud. If that is OK, run: move --leave-icloud"
  fi
  dl=$(count_dataless "$OLD")
  [ "$dl" = "0" ] || die "$dl files exist only in iCloud. Run: brctl download \"$OLD\" and wait, then try again."
  mkdir -p "$HOME/obsidian"
  [ "$(stat -f %d "$OLD")" = "$(stat -f %d "$HOME/obsidian")" ] || die "The new folder is on a different disk; this script only renames."

  before=$(count_files "$OLD")
  say "Moving the LLM Wiki ($before files):"
  if [ -f "$OBS_JSON" ]; then
    cp -p "$OBS_JSON" "$OBS_JSON.bak-$STAMP" || die "Could not back up $OBS_JSON."
    ok "Backed up Obsidian's vault list to obsidian.json.bak-$STAMP"
  fi
  mv "$OLD" "$NEW" || die "The move failed."
  ok "Moved to $NEW"
  if ln -s "$NEW" "$OLD"; then ok "Left a link at $OLD, so old references keep working"
  else warn "Could not create the link at $OLD; references to the old path will break"; fi
  if [ -f "$OBS_JSON" ] && grep -qF "\"$OLD\"" "$OBS_JSON"; then
    sed -i '' "s|\"$OLD\"|\"$NEW\"|g" "$OBS_JSON" && ok "Obsidian now opens the wiki from $NEW"
  fi

  after=$(count_files "$NEW")
  if [ "$after" = "$before" ] && [ -d "$NEW" ] && [ -L "$OLD" ]; then
    ok "Verified: $after files at the new path, link in place"
    log "OK moved $OLD -> $NEW ($after files); link left at old path; obsidian.json backup .bak-$STAMP"
    say ""
    say "Done. Open Obsidian: the wiki should open as before. If it asks, choose"
    say "'Open folder as vault' and pick $NEW."
    say "Undo: bash ~/dev/workstation-automation/mac/scripts/llm-wiki-move.sh undo"
    say "Next: the wiki's hourly git backup (llm-wiki-backup.sh --init) is set up by Claude over SSH."
  else
    log "WARN moved but verification differs: before $before files, after $after"
    die "Moved, but verification differs (before $before files, after $after). Run undo, then send me the output."
  fi
}

cmd_undo() {
  [ -L "$OLD" ] || die "$OLD is not a link, so there is nothing to undo."
  [ -d "$NEW" ] || die "$NEW is missing."
  obsidian_running && die "Obsidian is running. Quit it (Cmd+Q), then run undo again."
  mkdir -p "$HOME/ai/_to_delete"
  mv "$OLD" "$HOME/ai/_to_delete/llm-wiki-link.$STAMP" || die "Could not move the link aside."
  mv "$NEW" "$OLD" || die "Could not move the wiki back."
  ok "Moved the wiki back to $OLD"
  last_bak=$(ls -1t "$OBS_JSON".bak-* 2>/dev/null | head -n 1)
  if [ -n "$last_bak" ]; then
    cp -p "$OBS_JSON" "$OBS_JSON.before-undo-$STAMP"
    cp -p "$last_bak" "$OBS_JSON" && ok "Restored Obsidian's vault list from $(basename "$last_bak")"
  fi
  log "OK undo: wiki back at $OLD"
  say "Done. Open Obsidian to check."
}

case "${1:-}" in
  check) report ;;
  move)  report; say ""; cmd_move "${2:-}" ;;
  undo)  cmd_undo ;;
  *) say "usage: $0 check|move|undo"; exit 2 ;;
esac
