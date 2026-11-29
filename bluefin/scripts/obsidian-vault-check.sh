#!/usr/bin/env bash
# obsidian-vault-check.sh
# Read-only health check for the AI-Vault Obsidian vault on Bluefin.
# It never changes, moves or deletes anything. It only looks and reports.
#
# Usage:
#   ~/ai/sysadmin/obsidian/obsidian-vault-check.sh            # checks ~/Documents/syncshared/AI-Vault
#   ~/ai/sysadmin/obsidian/obsidian-vault-check.sh /some/path  # checks another vault
#
# Result lines start with PASS, WARN, FAIL or INFO (a reminder, not a problem). The last line is the summary.

set -u

VAULT="${1:-$HOME/Documents/syncshared/AI-Vault}"
APP_ID="md.obsidian.Obsidian"
PASS=0; WARN=0; FAIL=0

pass() { printf 'PASS  %s\n' "$1"; PASS=$((PASS + 1)); }
warn() { printf 'WARN  %s\n' "$1"; WARN=$((WARN + 1)); }
fail() { printf 'FAIL  %s\n' "$1"; FAIL=$((FAIL + 1)); }
info() { printf 'INFO  %s\n' "$1"; }

echo "Checking vault: $VAULT"
echo

# 1. The vault folder exists.
if [ -d "$VAULT" ]; then
  pass "Vault folder exists"
else
  fail "Vault folder is missing: $VAULT"
  echo; echo "RESULT: $PASS passed, $WARN warnings, $FAIL failed."
  exit 1
fi

# 2. The vault is inside the Syncthing folder "osync" (since 2026-11-29), with the Obsidian ignore rules.
STIGNORE="$HOME/Documents/syncshared/.stignore"
case "$(realpath "$VAULT")" in
  "$HOME"/Documents/syncshared/*)
    pass "Vault is inside ~/Documents/syncshared (synced to the Mac by Syncthing)"
    if grep -qF 'AI-Vault/.obsidian/workspace*.json' "$STIGNORE" 2>/dev/null; then
      pass ".stignore keeps Obsidian's per-device workspace files out of sync"
    else
      warn "$STIGNORE is missing the AI-Vault rules. See the AI-Vault Syncthing runbook."
    fi ;;
  *)
    warn "Vault is not inside ~/Documents/syncshared, so the Mac does not get it" ;;
esac

# 3. The expected section folders exist.
missing=()
for d in 00-Inbox 10-AI-Stack 10-AI-Stack/Machines 10-AI-Stack/Components 10-AI-Stack/Decisions \
         20-Runbooks 30-Scripts 40-Sessions 50-Reference 60-Configs 90-Archive 95-Mirror _templates _attachments; do
  [ -d "$VAULT/$d" ] || missing+=("$d")
done
if [ ${#missing[@]} -eq 0 ]; then
  pass "All section folders are present"
else
  fail "Missing folders: ${missing[*]}"
fi

# 4. The key notes and templates exist.
missing=()
for f in "00-Home.md" "Vault Guide.md" "10-AI-Stack/AI Stack Overview.md" "10-AI-Stack/Decisions/Decision Log.md" \
         "_templates/Session.md" "_templates/Runbook.md" "_templates/Component.md"; do
  [ -f "$VAULT/$f" ] || missing+=("$f")
done
if [ ${#missing[@]} -eq 0 ]; then
  pass "Home note, guide, overview and templates are present"
else
  fail "Missing notes: ${missing[*]}"
fi

# 5. Obsidian's settings, saved in the vault's .obsidian folder.
OBS="$VAULT/.obsidian"
if [ ! -d "$OBS" ]; then
  warn "No .obsidian folder yet. The vault hasn't been opened in Obsidian."
else
  setting() {  # setting <file> <json key> <expected value> <description>
    if command grep -Eq "\"$2\"[[:space:]]*:[[:space:]]*$3" "$OBS/$1" 2>/dev/null; then
      pass "$4"
    else
      fail "$4 (expected $2 = $3 in .obsidian/$1)"
    fi
  }
  setting app.json          newFileFolderPath     '"00-Inbox"'      "New notes go to 00-Inbox"
  setting app.json          attachmentFolderPath  '"_attachments"'  "Attachments go to _attachments"
  setting app.json          showUnsupportedFiles  'true'            "Show all file types is on"
  setting app.json          alwaysUpdateLinks     'true'            "Automatically update internal links is on"
  setting templates.json    folder                '"_templates"'    "Templates folder is _templates"
  setting core-plugins.json templates             'true'            "Templates core plugin is on"
  setting core-plugins.json sync                  'false'           "Obsidian Sync core plugin is off"
fi

# 6. The Obsidian Flatpak is installed and can see the home folder.
if ! command -v flatpak >/dev/null 2>&1; then
  warn "flatpak command not found, so the Obsidian install wasn't checked"
elif ! flatpak info "$APP_ID" >/dev/null 2>&1; then
  fail "Obsidian Flatpak ($APP_ID) is not installed"
else
  pass "Obsidian Flatpak is installed ($(flatpak info "$APP_ID" | awk -F': *' '/Version/{print $2; exit}'))"
  if flatpak info --show-permissions "$APP_ID" | command grep -Eq '^filesystems=(.*;)?home(;|$)'; then
    pass "Obsidian can access the home folder"
  else
    fail "Obsidian's Flatpak permissions don't include the home folder"
  fi
  if [ -z "$(flatpak override --user --show "$APP_ID" 2>/dev/null)" ]; then
    pass "No custom Flatpak permission changes for Obsidian"
  else
    warn "Custom Flatpak permission changes exist. Review: flatpak override --user --show $APP_ID"
  fi
fi

# 7. pCloud does NOT sync the vault (one sync tool per folder; Syncthing owns it since 2026-11-29).
# pCloud locks its database while running, so read a temporary copy.
PCDB="$HOME/.pcloud/data.db"
if [ -f "$PCDB" ] && command -v sqlite3 >/dev/null 2>&1; then
  TMPD="$(mktemp -d)"
  cp "$PCDB"* "$TMPD"/ 2>/dev/null
  if sqlite3 "$TMPD/data.db" "select localpath from syncfolder;" 2>/dev/null | grep -q 'AI-Vault'; then
    fail "pCloud also has a sync pair for an AI-Vault folder. Remove it in the pCloud app (Sync tab)."
  else
    pass "pCloud has no sync pair for the vault"
  fi
  # The copy is left in /tmp, which is cleared at reboot (nothing is deleted here).
else
  info "Can't read the pCloud sync list; check the pCloud app's Sync tab has no AI-Vault pair"
fi

# 8. The one-way mirror of ~/ai/notes (95-Mirror/ai-notes).
MIRROR_SH="$HOME/ai/sysadmin/obsidian/obsidian-mirror.sh"
if [ ! -d "$VAULT/95-Mirror/ai-notes" ]; then
  warn "The mirror hasn't run yet (no 95-Mirror/ai-notes). See obsidian-mirror-runbook.md."
else
  pass "Mirror folder exists ($(find "$VAULT/95-Mirror/ai-notes" -type f | wc -l) files)"
  if command -v systemctl >/dev/null 2>&1; then
    if systemctl --user is-active --quiet obsidian-mirror.timer 2>/dev/null; then
      pass "Mirror timer is active (every 30 minutes)"
    else
      fail "Mirror timer is not active. Run: systemctl --user enable --now obsidian-mirror.timer"
    fi
    result="$(systemctl --user show obsidian-mirror.service -p Result --value 2>/dev/null || true)"
    if [ "$result" = "success" ]; then
      pass "Last mirror run succeeded"
    else
      fail "Last mirror run result: ${result:-unknown}. See: journalctl --user -u obsidian-mirror.service -n 20"
    fi
  fi
  if [ -x "$MIRROR_SH" ]; then
    pending="$("$MIRROR_SH" --dry-run 2>&1 | tail -1)"
    case "$pending" in
      *"DRY RUN: 0 files would be copied or updated, 0 removed items"*) pass "Mirror is up to date with ~/ai/notes" ;;
      *"DRY RUN:"*) warn "Mirror has changes waiting for the next run: ${pending#*DRY RUN: }" ;;
      *) warn "Mirror dry run reported: $pending" ;;
    esac
  fi
fi

# 9. Sync conflict copies (created when the same file changes in two places at once).
conflicts="$(find "$VAULT" -iname '*conflict*' -not -path '*/.obsidian/*' 2>/dev/null)"
if [ -z "$conflicts" ]; then
  pass "No sync conflict copies"
else
  warn "Sync conflict copies found. Compare each with its original, keep the right one, move the other to 90-Archive:"
  printf '        %s\n' "$conflicts"
fi

# 10. No secrets in the vault. Prints file names only, never their contents.
secret_re='(sk-or-v1-[A-Za-z0-9]{20,}|sk-ant-[A-Za-z0-9_-]{20,}|ghp_[A-Za-z0-9]{30,}|github_pat_[A-Za-z0-9_]{30,}|BEGIN [A-Z ]*PRIVATE KEY|(API_KEY|TOKEN|PASSWORD)=[^[:space:]$]{8,})'
hits="$(command grep -rIlE "$secret_re" "$VAULT" --exclude-dir=.obsidian 2>/dev/null)"
if [ -z "$hits" ]; then
  pass "No API keys, tokens or private keys found"
else
  fail "Possible secrets found. Remove them, and keep them in 1Password instead:"
  printf '        %s\n' "$hits"
fi

# Summary
echo
echo "Notes in vault: $(find "$VAULT" -name '*.md' -not -path '*/.obsidian/*' | wc -l)"
echo "RESULT: $PASS passed, $WARN warnings, $FAIL failed."
[ "$FAIL" -eq 0 ]
