#!/bin/bash
# notes-setup.sh - connect this computer to the private notes hub on GitHub, or disconnect it.
#
# Usage, in this order:
#   notes-setup.sh             show what is ready and what is missing; changes nothing
#   notes-setup.sh --prepare   make the key, the job's copy of the hub, and a trial run.
#                              No note is changed, nothing is uploaded, no job is started.
#   notes-setup.sh --start     do the first real sync and start the job (every 5 minutes)
#   notes-setup.sh --undo      stop the job. All notes stay where they are. The unit files go to
#                              ~/ai/_to_delete/. Then it prints how to remove the key from GitHub.
# It is safe to run each step again: what is ready already is left alone.
#
# On a new computer: sign in with "gh auth login", clone this repo, and run
#   bash shared/scripts/notes-setup.sh --prepare
# The new computer gets every note from the hub. It needs no pCloud, Syncthing or Obsidian for this.
#
# The key: each computer has its own deploy key. It opens only the notes repo, and no other repo.
# Removing the key on GitHub (repo, Settings, Deploy keys) shuts out that computer.
# Needs: git, gh (signed in), python3 3.9 or later, gitleaks (Homebrew)
# Test overrides: NS_REPO (OWNER/NAME)
# macOS system bash 3.2: no mapfile, no associative arrays.

set -u
export PATH="/opt/homebrew/bin:/home/linuxbrew/.linuxbrew/bin:/usr/local/bin:/usr/bin:/bin:/usr/sbin:/sbin"

HOST=$(hostname -s)
KEY="$HOME/.ssh/id_ed25519_notes_hub"
HUB_DIR="$HOME/.local/share/notes-hub"
HUB="$HUB_DIR/sync.git"
KNOWN="$HUB_DIR/known_hosts"
BIN="$HOME/ai/sysadmin/notes-sync"
SYNC="$BIN/notes-sync.py"
STATE="$HOME/.local/state/notes-sync"
LABEL="com.oriel.notes-sync"
PLIST="$HOME/Library/LaunchAgents/$LABEL.plist"
UNITS="$HOME/.config/systemd/user"

HERE=$(cd "$(dirname "$0")" && pwd)
SRC=$(cd "$HERE/../.." 2>/dev/null && pwd)
# The deployed copy is not inside a clone of this repo: use the clone that auto-deploy keeps.
for c in "$HOME/.local/share/auto-deploy/workstation-automation" "$HOME/dev/workstation-automation"; do
  [ -f "$SRC/shared/scripts/notes-sync.py" ] && break
  SRC=$c
done

say()  { printf '%s\n' "$*"; }
die()  { printf 'STOPPED: %s\n' "$*" >&2; exit 1; }
mac()  { [ "$(uname -s)" = "Darwin" ]; }
have() { command -v "$1" >/dev/null 2>&1; }
line() {  # line TEXT COMMAND...: the command says whether it is ready
  local text=$1; shift
  if "$@" >/dev/null 2>&1; then say "  ready    $text"; else say "  missing  $text"; MISSING=$((MISSING + 1)); fi
}
job_on() {
  if mac; then launchctl print "gui/$(id -u)/$LABEL" >/dev/null 2>&1
  else systemctl --user is-active --quiet notes-sync.timer; fi
}
repo_name() {
  if [ -n "${NS_REPO:-}" ]; then say "$NS_REPO"; else say "$(gh api user --jq .login)/ai-notes"; fi
}
tools() {
  local t
  for t in git gh python3 gitleaks; do have "$t" || { say "$t"; return 1; }; done
  python3 -c 'import sys; sys.exit(sys.version_info < (3, 9))' || { say "python3 3.9 or later"; return 1; }
}

show() {
  MISSING=0
  say "Notes hub on $HOST:"
  line "tools: git, gh, python3, gitleaks (Homebrew)" tools
  line "GitHub sign-in (gh auth login)" gh auth status
  line "the sync script  $SYNC" test -f "$SYNC"
  line "publish-notes.sh" test -f "$HOME/ai/sysadmin/publish-notes.sh"
  line "the key  $KEY" test -f "$KEY"
  line "the job's copy of the hub  $HUB" test -f "$HUB/HEAD"
  line "the first sync  $(cat "$STATE/last-ok" 2>/dev/null)" test -f "$STATE/last-ok"
  line "the job, every 5 minutes" job_on
  [ "$MISSING" -eq 0 ] && say "All ready." || say "Next: --prepare, look at the trial run, then --start."
  return 0
}

prepare() {
  local t repo
  t=$(tools) || die "$t is missing. Install it (Homebrew: brew install gitleaks gh), then run this again."
  gh auth status >/dev/null 2>&1 || die "not signed in to GitHub. Run: gh auth login"
  repo=$(repo_name)
  [ "$(gh repo view "$repo" --json visibility --jq .visibility 2>/dev/null)" = "PRIVATE" ] ||
    die "$repo is not there, or it is not private"

  # 1. Scripts (auto-deploy keeps them current later)
  install -d "$BIN"
  [ -f "$SYNC" ] || install -m755 "$SRC/shared/scripts/notes-sync.py" "$SYNC" || die "could not install notes-sync.py"
  [ -f "$HOME/ai/sysadmin/publish-notes.sh" ] ||
    install -m755 "$SRC/shared/scripts/publish-notes.sh" "$HOME/ai/sysadmin/publish-notes.sh" || die "could not install publish-notes.sh"
  grep -q -- '--versions)' "$HOME/ai/sysadmin/publish-notes.sh" ||
    die "publish-notes.sh is an old version. Wait for auto-deploy, or copy it from $SRC/shared/scripts/"

  # 2. The key, for this one repo only
  if [ ! -f "$KEY" ]; then
    install -d -m700 "$HOME/.ssh"
    ssh-keygen -q -t ed25519 -N '' -f "$KEY" -C "notes-sync-$HOST" || die "ssh-keygen failed"
    say "made the key $KEY"
  fi
  if ! gh repo deploy-key list -R "$repo" --json key --jq '.[].key' | grep -qF "$(awk '{print $2}' "$KEY.pub")"; then
    gh repo deploy-key add "$KEY.pub" -w -R "$repo" -t "notes-sync-$HOST" || die "GitHub did not accept the key"
  fi

  # 3. The job's own copy of the hub. GitHub's host keys come from GitHub's API, not from a guess.
  install -d "$HUB_DIR"
  gh api meta --jq '.ssh_keys[]' | sed 's/^/github.com /' > "$KNOWN.new" && [ -s "$KNOWN.new" ] ||
    die "could not get GitHub's host keys"
  mv "$KNOWN.new" "$KNOWN"
  [ -f "$HUB/HEAD" ] || git init -q --bare "$HUB" || die "git init failed"
  git --git-dir "$HUB" config remote.origin.url "git@github.com:$repo.git"
  git --git-dir "$HUB" config core.sshCommand "ssh -i '$KEY' -o IdentitiesOnly=yes -o IdentityAgent=none -o BatchMode=yes -o ConnectTimeout=20 -o UserKnownHostsFile='$KNOWN' -o StrictHostKeyChecking=yes"
  git --git-dir "$HUB" config user.name "notes-sync $HOST"
  git --git-dir "$HUB" config user.email "notes-sync@localhost"

  # 4. The trial run
  install -d "$HOME/ai/notes"
  say ""
  python3 "$SYNC" --dry-run || die "the trial run failed; nothing was changed"
  say ""
  say "If this is right, run:  bash $0 --start"
}

start() {
  [ -f "$HUB/HEAD" ] && [ -f "$SYNC" ] || die "run --prepare first"
  python3 "$SYNC" || die "the first sync did not finish; the job was not started"
  if mac; then
    install -m644 "$SRC/mac/launchd/$LABEL.plist" "$PLIST" || die "could not install $PLIST"
    job_on || launchctl bootstrap "gui/$(id -u)" "$PLIST" || die "launchctl could not start the job"
  else
    install -d "$UNITS"
    install -m644 "$SRC/bluefin/systemd/notes-sync.service" "$SRC/bluefin/systemd/notes-sync.timer" "$UNITS/" ||
      die "could not install the units"
    systemctl --user daemon-reload && systemctl --user enable --now notes-sync.timer || die "systemctl could not start the timer"
  fi
  job_on || die "the job does not run"
  say "The job runs every 5 minutes. Log: ~/ai/notes/health/notes-sync-$HOST.log"
}

undo() {
  local keep f
  keep="$HOME/ai/_to_delete/notes-sync-$(date +%Y%m%d-%H%M%S)"
  if mac; then
    job_on && launchctl bootout "gui/$(id -u)/$LABEL"
    set -- "$PLIST"
  else
    systemctl --user disable --now notes-sync.timer 2>/dev/null
    set -- "$UNITS/notes-sync.service" "$UNITS/notes-sync.timer"
  fi
  # Without this file, publish-notes.sh does not start the sync.
  set -- "$@" "$STATE/last-ok"
  for f in "$@"; do
    [ -f "$f" ] && { mkdir -p "$keep" && mv "$f" "$keep/"; }
  done
  mac || systemctl --user daemon-reload
  say "The job is stopped. Every note is still in all local places, and publish-notes.sh works as before."
  say "To start it again:  bash $0 --start"
  say "To shut this computer out of the hub, remove its key \"notes-sync-$HOST\" on GitHub:"
  say "  repo ai-notes, Settings, Deploy keys"
}

case "${1:-}" in
  "") show ;;
  --prepare) prepare ;;
  --start) start ;;
  --undo) undo ;;
  *) sed -n '2,/^$/p' "$0" | sed 's/^# \{0,1\}//' ;;
esac
