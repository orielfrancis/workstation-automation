#!/usr/bin/env bash
#
# claude-desktop-appimage.sh
# Installs, updates, and removes the unofficial Claude Desktop AppImage
# (aaddrick/claude-desktop-debian) on Bluefin, using only your home folder.
#
# It never uses sudo or rpm-ostree, and never joins the kvm group.
#
#   bash claude-desktop-appimage.sh check
#   bash claude-desktop-appimage.sh install
#   bash claude-desktop-appimage.sh hotkey-on | hotkey-off
#   bash claude-desktop-appimage.sh check-update
#   bash claude-desktop-appimage.sh update [<release-tag> <sha256>]
#   bash claude-desktop-appimage.sh auto-update     (run daily by claude-desktop-autoupdate.timer)
#   bash claude-desktop-appimage.sh notify-on | notify-test | notify-status | notify-off
#   bash claude-desktop-appimage.sh uninstall [--purge]
#
# Source of truth: workstation-automation bluefin/scripts/claude-desktop-appimage.sh
# Installed by auto-deploy to ~/ai/sysadmin/claude-desktop/claude-desktop-appimage.sh
# Runbook: ~/ai/notes/claude-desktop-bluefin-runbook.md
# Nothing is ever deleted: files that would be removed go to ~/ai/_to_delete/.

set -euo pipefail

# Release pinned and checksum-verified on 2026-11-02.
DEFAULT_TAG='v3.3.14+claude4.4212.0'
DEFAULT_SHA256='03eb6ad759c88ab764a1a79e61460a1e74fc28f083fa5a67283687e822400f59'
REPO='aaddrick/claude-desktop-debian'

APP_DIR="$HOME/Applications"
APP="$APP_DIR/claude-desktop-unofficial.AppImage"
DATA_HOME="${XDG_DATA_HOME:-$HOME/.local/share}"
CONFIG_HOME="${XDG_CONFIG_HOME:-$HOME/.config}"
CACHE_HOME="${XDG_CACHE_HOME:-$HOME/.cache}"
# The file name the app, the GNOME dock, the sign-in link, and the hotkey
# portal all expect.
DESKTOP_FILE="$DATA_HOME/applications/com.anthropic.Claude.desktop"
ICON_FILE="$DATA_HOME/icons/hicolor/256x256/apps/claude-desktop-unofficial.png"
MARKER='X-Installed-By=claude-desktop-appimage.sh'
STATE_DIR="$DATA_HOME/claude-desktop-install"
BACKUP_DIR="$STATE_DIR/backups"
ENV_FILE="$CONFIG_HOME/claude-desktop-debian/environment"
API_URL="https://api.github.com/repos/$REPO/releases/latest"
STATUS_FILE="$STATE_DIR/update-status.txt"
RUNNER="$STATE_DIR/claude-desktop-appimage.sh"
UNIT_DIR="$CONFIG_HOME/systemd/user"
UNIT_NAME='claude-desktop-update-check'

say()  { printf '%s\n' "$*"; }
ok()   { printf '  [ OK ]  %s\n' "$*"; }
info() { printf '  [INFO]  %s\n' "$*"; }
warn() { printf '  [WARN]  %s\n' "$*"; }
die()  { printf '\n  [STOP]  %s\n\nNothing further was changed.\n' "$*" >&2; exit 1; }

# Never delete: move files and folders to ~/ai/_to_delete/ (cleaned after 21 days).
discard() {
	local p
	mkdir -p "$HOME/ai/_to_delete"
	for p in "$@"; do
		[[ -e $p || -L $p ]] || continue
		mv -f "$p" "$HOME/ai/_to_delete/${p##*/}.$(date +%Y%m%d-%H%M%S)" || true
	done
}

app_is_running() { pgrep -u "$(id -u)" -f -- '--class=com.anthropic.Claude' >/dev/null 2>&1; }

file_name_for_tag() {
	# v3.3.14+claude4.4212.0 -> claude-desktop-unofficial-4.4212.0-3.3.14-amd64.AppImage
	local tag="$1" wrapper upstream
	[[ $tag =~ ^v([0-9.]+)\+claude([0-9.]+)$ ]] || die "Unexpected release tag: $tag"
	wrapper="${BASH_REMATCH[1]}"; upstream="${BASH_REMATCH[2]}"
	printf 'claude-desktop-unofficial-%s-%s-amd64.AppImage' "$upstream" "$wrapper"
}

url_for_tag() {
	local tag="$1"
	printf 'https://github.com/%s/releases/download/%s/%s' \
		"$REPO" "${tag//+/%2B}" "$(file_name_for_tag "$tag")"
}

# Read-only checks. Any failure stops the install before it changes anything.
preflight() {
	say 'Checking this computer (read-only):'
	[[ $(id -u) -ne 0 ]] || die 'Run this as your normal user, not with sudo.'
	ok 'Running as your normal user'

	[[ $(uname -m) == x86_64 ]] || die "This script is for x86_64, but this is $(uname -m)."
	ok 'Processor type is x86_64'

	if [[ -e /run/.containerenv || -e /.dockerenv ]]; then
		die 'This terminal is inside a container (toolbox or distrobox). Open a normal host terminal.'
	fi
	ok 'Running on the host, not inside a container'

	command -v curl >/dev/null || die 'curl was not found.'
	command -v sha256sum >/dev/null || die 'sha256sum was not found.'
	ok 'Download and checksum tools are present'

	if command -v fusermount3 >/dev/null || command -v fusermount >/dev/null; then
		ok 'FUSE mount helper is present'
	else
		die 'No fusermount helper was found. Fixing that would need a system change, so this script stops here.'
	fi
	[[ -e /dev/fuse ]] || die '/dev/fuse is missing. Fixing that would need a system change, so this script stops here.'
	ok '/dev/fuse is present'

	if unshare --user --map-root-user --pid --net --fork true >/dev/null 2>&1; then
		ok 'User namespaces work, so the app can keep its security sandbox on'
	else
		die 'User namespaces are unavailable, so the app would run without its sandbox.'
	fi

	local free_gb
	free_gb=$(( $(df --output=avail -k "$HOME" | tail -1) / 1024 / 1024 ))
	(( free_gb >= 2 )) || die "Only ${free_gb} GB is free in your home folder. At least 2 GB is needed."
	ok "${free_gb} GB free in your home folder"

	if [[ -f $DESKTOP_FILE ]] && ! grep -qxF "$MARKER" "$DESKTOP_FILE"; then
		die "$DESKTOP_FILE already exists and this script did not create it. Inspect it before continuing."
	fi
	ok 'No conflicting launcher entry'

	[[ -d $CONFIG_HOME/Claude ]] && info "$CONFIG_HOME/Claude already exists and will be reused"

	say ''
	say 'For information (affects the optional hotkey step):'
	info "Session type: ${XDG_SESSION_TYPE:-unknown}"
	info "GNOME: $(gnome-shell --version 2>/dev/null || echo 'not detected')"
	info "Portal: $(rpm -q xdg-desktop-portal 2>/dev/null || echo 'not detected')"
	info "Portal backend: $(rpm -q xdg-desktop-portal-gnome 2>/dev/null || echo 'not detected')"
	say ''
}

backup_config() {
	local stamp archive
	stamp=$(date +%Y%m%d-%H%M%S)
	archive="$BACKUP_DIR/claude-config-$stamp.tar.gz"
	say 'Backing up your Claude Code settings:'
	mkdir -p "$BACKUP_DIR"
	chmod 700 "$STATE_DIR" "$BACKUP_DIR"

	local -a items=()
	[[ -e $HOME/.claude ]] && items+=('.claude')
	[[ -e $HOME/.claude.json ]] && items+=('.claude.json')
	if (( ${#items[@]} )); then
		local rc=0
		( umask 077; tar -C "$HOME" -czf "$archive" "${items[@]}" ) || rc=$?
		# tar exit 1 means a file changed while being read, which is expected
		# if Claude Code is open. Anything higher is a real failure.
		(( rc <= 1 )) || die 'The backup failed.'
		tar -tzf "$archive" >/dev/null || die 'The backup could not be read back.'
		ok "Saved $(du -h "$archive" | cut -f1) to $archive"
	else
		info 'No ~/.claude or ~/.claude.json found, so there is nothing to back up'
	fi

	# A record of the desktop files the app can add to, for comparison later.
	if [[ -f $CONFIG_HOME/mimeapps.list ]]; then
		cp -p "$CONFIG_HOME/mimeapps.list" "$BACKUP_DIR/mimeapps.list.$stamp"
		ok 'Saved a copy of your default-apps list'
	fi
	{
		ls -la "$DATA_HOME/nautilus/scripts" 2>/dev/null || true
		ls -la "$CONFIG_HOME/autostart" 2>/dev/null || true
	} > "$BACKUP_DIR/desktop-listing-$stamp.txt"
	say ''
}

download_and_place() {
	local tag="$1" sha="$2" url part got
	url=$(url_for_tag "$tag")
	say "Downloading $(file_name_for_tag "$tag") (about 220 MB):"
	mkdir -p "$APP_DIR"
	part="$APP.part"
	discard "$part"
	curl -fL --progress-bar -o "$part" "$url" || { discard "$part"; die 'The download failed.'; }
	got=$(sha256sum "$part" | cut -d' ' -f1)
	if [[ $got != "$sha" ]]; then
		discard "$part"
		die "Checksum mismatch. Expected $sha but got $got. The download was moved to ~/ai/_to_delete/."
	fi
	ok 'Checksum matches the published value'
	chmod 755 "$part"
	if [[ -f $APP ]]; then
		mv -f "$APP" "$APP.previous"
		info 'Kept the prior version for rollback'
	fi
	mv -f "$part" "$APP"
	ok "Installed to $APP"
	say ''
}

install_launcher() {
	local tmp
	say 'Adding the menu entry:'
	tmp=$(mktemp -d)
	( cd "$tmp" && "$APP" --appimage-extract \
		'usr/share/icons/hicolor/256x256/apps/*' >/dev/null 2>&1 ) || true
	if [[ -f $tmp/squashfs-root/usr/share/icons/hicolor/256x256/apps/io.github.aaddrick.claude-desktop-debian.png ]]; then
		mkdir -p "${ICON_FILE%/*}"
		cp -f "$tmp/squashfs-root/usr/share/icons/hicolor/256x256/apps/io.github.aaddrick.claude-desktop-debian.png" "$ICON_FILE"
		ok 'Installed the icon'
	else
		warn 'Could not extract the icon. The app will still work.'
	fi
	discard "$tmp"

	mkdir -p "${DESKTOP_FILE%/*}"
	cat > "$DESKTOP_FILE" <<ENTRY
[Desktop Entry]
Type=Application
Name=Claude Desktop
Comment=Claude Desktop for Linux (unofficial AppImage)
Exec="$APP" %u
Icon=claude-desktop-unofficial
Terminal=false
Categories=Network;Utility;
MimeType=x-scheme-handler/claude;
StartupWMClass=com.anthropic.Claude
$MARKER
ENTRY
	chmod 644 "$DESKTOP_FILE"
	command -v update-desktop-database >/dev/null \
		&& update-desktop-database "${DESKTOP_FILE%/*}" >/dev/null 2>&1 || true
	ok "Created $DESKTOP_FILE"
	say ''
}

verify_install() {
	say 'Verifying:'
	local version
	version=$("$APP" --version 2>/dev/null) || die 'The AppImage would not run. See the runbook troubleshooting section.'
	ok "Runs: $version"
	mkdir -p "$STATE_DIR"
	# The doctor reports missing Cowork packages. That is expected here.
	timeout 120 "$APP" --doctor > "$STATE_DIR/doctor-last.txt" 2>&1 || true
	ok "Diagnostics saved to $STATE_DIR/doctor-last.txt"
	say ''
}

# Prints the installed version, such as 4.4212.0-3.3.14. Prints nothing if unknown.
installed_version() {
	[[ -x $APP ]] || return 0
	"$APP" --version 2>/dev/null | awk '{print $2}' || true
}

# v3.3.14+claude4.4212.0 -> 4.4212.0-3.3.14
version_for_tag() {
	local tag="$1"
	[[ $tag =~ ^v([0-9.]+)\+claude([0-9.]+)$ ]] || return 1
	printf '%s-%s' "${BASH_REMATCH[2]}" "${BASH_REMATCH[1]}"
}

# Sets LATEST_TAG and LATEST_SHA from GitHub. Returns 1 on any failure.
# LATEST_SHA is empty if GitHub has not published a checksum for the file.
fetch_latest() {
	local json parsed
	LATEST_TAG=''
	LATEST_SHA=''
	LATEST_PUBLISHED=''
	json=$(curl -fsSL --max-time 30 -H 'Accept: application/vnd.github+json' "$API_URL" 2>/dev/null) || return 1
	command -v python3 >/dev/null || return 1
	parsed=$(printf '%s' "$json" | python3 -I -c '
import json, sys
d = json.load(sys.stdin)
sha = ""
for a in d.get("assets", []):
    if a.get("name", "").endswith("-amd64.AppImage"):
        digest = a.get("digest") or ""
        if digest.startswith("sha256:"):
            sha = digest[7:]
print(d["tag_name"])
print(sha)
print(d.get("published_at") or "")
' 2>/dev/null) || return 1
	LATEST_TAG=$(sed -n 1p <<<"$parsed")
	LATEST_SHA=$(sed -n 2p <<<"$parsed")
	LATEST_PUBLISHED=$(sed -n 3p <<<"$parsed")
	version_for_tag "$LATEST_TAG" >/dev/null || return 1
	[[ -z $LATEST_SHA || $LATEST_SHA =~ ^[0-9a-f]{64}$ ]] || return 1
}

# True if version $1 is newer than version $2.
is_newer() {
	[[ $1 != "$2" ]] && [[ $(printf '%s\n%s\n' "$1" "$2" | sort -V | tail -1) == "$1" ]]
}

send_notification() {
	local title="$1" body="$2"
	if command -v notify-send >/dev/null; then
		notify-send --app-name='Claude Desktop' --icon=claude-desktop-unofficial "$title" "$body" && return 0
	fi
	if command -v gdbus >/dev/null; then
		gdbus call --session --dest org.freedesktop.Notifications \
			--object-path /org/freedesktop/Notifications \
			--method org.freedesktop.Notifications.Notify \
			'Claude Desktop' 0 claude-desktop-unofficial "$title" "$body" '[]' '{}' 0 >/dev/null && return 0
	fi
	say "Could not send the notification: $title"
	return 1
}

write_status() {
	mkdir -p "$STATE_DIR"
	{
		printf 'Last checked: %s\n' "$(date '+%Y-%m-%d %H:%M %Z')"
		printf 'Installed:    %s\n' "${1:-unknown}"
		printf 'Latest:       %s\n' "${2:-unknown}"
		printf 'Result:       %s\n' "$3"
	} > "$STATUS_FILE"
}

# Read-only apart from its status file. It never installs anything.
cmd_check_update() {
	local notify=false attempts=1 wait_seconds="${CHECK_WAIT:-60}" i installed latest result
	if [[ ${1:-} == '--notify' ]]; then
		notify=true
		attempts="${CHECK_ATTEMPTS:-5}"
	fi

	installed=$(installed_version)
	if [[ -z $installed ]]; then
		result='Could not read the installed version'
		write_status '' '' "$result"
		say "$result."
		[[ $notify == true ]] && send_notification 'Claude Desktop update check failed' "$result. See section 5 of the runbook." || true
		return 1
	fi

	for (( i = 1; i <= attempts; i++ )); do
		fetch_latest && break
		LATEST_TAG=''
		(( i < attempts )) && sleep "$wait_seconds"
	done

	if [[ -z ${LATEST_TAG:-} ]]; then
		result='Could not read the latest release from GitHub'
		write_status "$installed" '' "$result"
		say "$result. Installed: $installed."
		[[ $notify == true ]] && send_notification 'Claude Desktop update check failed' "$result. It will try again next week. See section 5 of the runbook." || true
		return 1
	fi

	latest=$(version_for_tag "$LATEST_TAG")
	if is_newer "$latest" "$installed"; then
		result='Update available'
		write_status "$installed" "$latest" "$result"
		say "Update available: $installed -> $latest"
		say 'It installs itself within a day (claude-desktop-autoupdate.timer), or run: bash ~/ai/sysadmin/claude-desktop/claude-desktop-appimage.sh update'
		[[ $notify == true ]] && send_notification 'Claude Desktop update available' "$installed -> $latest. See section 5 of the runbook." || true
	else
		result='Up to date'
		write_status "$installed" "$latest" "$result"
		say "Up to date: $installed"
	fi
}

cmd_notify_on() {
	command -v systemctl >/dev/null || die 'systemctl was not found.'
	mkdir -p "$STATE_DIR" "$UNIT_DIR"
	# The timer runs this private copy, so a change in a synced folder cannot alter it.
	cp -f "$(readlink -f "$0")" "$RUNNER"
	chmod 700 "$RUNNER"

	cat > "$UNIT_DIR/$UNIT_NAME.service" <<UNIT
[Unit]
Description=Check for a new Claude Desktop AppImage (check only, never installs)

[Service]
Type=oneshot
TimeoutStartSec=15min
ExecStart=/bin/bash "$RUNNER" check-update --notify
UNIT

	cat > "$UNIT_DIR/$UNIT_NAME.timer" <<UNIT
[Unit]
Description=Weekly check for a new Claude Desktop AppImage

[Timer]
OnCalendar=Mon 10:00
Persistent=true
RandomizedDelaySec=30min

[Install]
WantedBy=timers.target
UNIT

	systemctl --user daemon-reload
	systemctl --user enable --now "$UNIT_NAME.timer"
	ok 'The weekly check is on. It only notifies you and never installs anything.'
	systemctl --user list-timers "$UNIT_NAME.timer" --no-pager || true
}

cmd_notify_test() {
	# Sent through your user service manager, the same way the timer runs.
	if systemd-run --user --quiet --wait --collect /bin/bash "$(readlink -f "$0")" notify-send-test; then
		ok 'Test notification sent. You should see it now.'
	else
		die 'The test notification could not be sent.'
	fi
}

cmd_notify_send_test() {
	send_notification 'Claude Desktop update check' 'This is a test. Update notifications will look like this.'
}

cmd_notify_status() {
	say 'Timer:'
	systemctl --user list-timers "$UNIT_NAME.timer" --no-pager 2>/dev/null || true
	say ''
	say 'Last check:'
	if [[ -f $STATUS_FILE ]]; then cat "$STATUS_FILE"; else say '  No check has been recorded yet.'; fi
}

cmd_notify_off() {
	if command -v systemctl >/dev/null; then
		systemctl --user disable --now "$UNIT_NAME.timer" >/dev/null 2>&1 || true
	fi
	discard "$UNIT_DIR/$UNIT_NAME.timer" "$UNIT_DIR/$UNIT_NAME.service" "$RUNNER" "$STATUS_FILE"
	if command -v systemctl >/dev/null; then
		systemctl --user daemon-reload >/dev/null 2>&1 || true
	fi
	ok 'The weekly check is off and its files are removed.'
}

cmd_check() { preflight; say 'All required checks passed. Nothing was changed.'; }

cmd_install() {
	preflight
	app_is_running && die 'Claude Desktop is running. Quit it first.'
	backup_config
	download_and_place "$DEFAULT_TAG" "$DEFAULT_SHA256"
	install_launcher
	verify_install
	say 'Done. Open "Claude Desktop" from the app grid and sign in.'
}

cmd_update() {
	local tag="${1:-}" sha="${2:-}"
	if [[ -z $tag && -z $sha ]]; then
		fetch_latest || die 'Could not read the latest release from GitHub. Follow the manual steps in section 5 of the runbook.'
		tag="$LATEST_TAG"
		sha="$LATEST_SHA"
		if ! is_newer "$(version_for_tag "$tag")" "$(installed_version)"; then
			say "Already up to date: $(installed_version)"
			return 0
		fi
		[[ -n $sha ]] || die "GitHub has no checksum for $tag yet. Follow the manual steps in section 5 of the runbook."
	fi
	[[ -n $tag && -n $sha ]] || die 'Usage: update, or update <release-tag> <sha256>.'
	[[ $sha =~ ^[0-9a-f]{64}$ ]] || die 'That is not a valid SHA-256 value.'
	preflight
	app_is_running && die 'Claude Desktop is running. Quit it first.'
	backup_config
	download_and_place "$tag" "$sha"
	install_launcher
	verify_install
	say "Updated to $tag."
}

set_wayland() {
	local value="$1"
	mkdir -p "${ENV_FILE%/*}"
	touch "$ENV_FILE"
	sed -i '/^CLAUDE_USE_WAYLAND=/d' "$ENV_FILE"
	[[ -n $value ]] && printf 'CLAUDE_USE_WAYLAND=%s\n' "$value" >> "$ENV_FILE"
	[[ -s $ENV_FILE ]] || discard "$ENV_FILE"
}

cmd_hotkey_on() {
	app_is_running && die 'Claude Desktop is running. Quit it first.'
	set_wayland 1
	say 'Native Wayland mode is on. Start Claude Desktop and accept the shortcut prompt if one appears.'
}

cmd_hotkey_off() {
	app_is_running && die 'Claude Desktop is running. Quit it first.'
	set_wayland ''
	say 'Native Wayland mode is off. The app is back to its default display mode.'
}

cmd_uninstall() {
	local purge=false f
	[[ ${1:-} == '--purge' ]] && purge=true
	app_is_running && die 'Claude Desktop is running. Quit it first.'
	say 'Removing Claude Desktop:'

	cmd_notify_off
	discard "$APP" "$APP.previous" "$APP.part"
	if [[ -f $DESKTOP_FILE ]] && grep -qxF "$MARKER" "$DESKTOP_FILE"; then
		discard "$DESKTOP_FILE"
	fi
	discard "$ICON_FILE" "$DATA_HOME/icons/hicolor/256x256/apps/claude-desktop.png"
	ok 'Removed the app, menu entry, and icons'

	# Items the app generated for itself, identified by its own marker or path.
	for f in "$DATA_HOME"/nautilus/scripts/*; do
		[[ -f $f ]] && grep -qsF 'X-Claude-Generated=true' "$f" && discard "$f"
	done
	discard "$DATA_HOME"/kio/servicemenus/com.anthropic.Claude.*.desktop \
		"$DATA_HOME"/kservices5/ServiceMenus/com.anthropic.Claude.*.desktop
	ok 'Removed the file-manager items the app added'

	for f in "$CONFIG_HOME"/autostart/*.desktop; do
		[[ -f $f ]] || continue
		if grep -qsE "^Exec=.*(claude-desktop-unofficial\.AppImage|\.mount_claude)" "$f"; then
			discard "$f"
			ok "Removed the startup entry ${f##*/}"
		fi
	done

	if [[ -f $CONFIG_HOME/mimeapps.list ]]; then
		sed -i '/^x-scheme-handler\/claude=/d' "$CONFIG_HOME/mimeapps.list"
		ok 'Removed the claude:// link handler'
	fi
	command -v update-desktop-database >/dev/null \
		&& update-desktop-database "$DATA_HOME/applications" >/dev/null 2>&1 || true

	if [[ $purge == true ]]; then
		discard "$CONFIG_HOME/Claude" "$CONFIG_HOME/claude-desktop-debian" "$CACHE_HOME/claude-desktop-debian"
		ok 'Removed the app data, including its sign-in'
	else
		info "Kept app data in $CONFIG_HOME/Claude. Add --purge to remove it."
	fi

	info "$HOME/.claude and $HOME/.claude.json were not touched"
	info "Your backups are still in $BACKUP_DIR"
	say ''
	say 'Done.'
}

# ---------- Automatic update (claude-desktop-autoupdate.timer, daily) ----------
# Installs a new release only when all of these hold:
#   - the release is at least MIN_AGE_DAYS old (a bad release is usually pulled or fixed by then)
#   - GitHub publishes its SHA-256, and the download matches it (checked by download_and_place)
#   - the app is not running, or you are away: screen locked or no input for 15 minutes
# Then it checks the new version and rolls back on its own if anything looks wrong.
# Every run adds one line to the log below; every real change sends a desktop notice.
MIN_AGE_DAYS="${MIN_AGE_DAYS:-3}"
IDLE_MIN_MS=$(( 15 * 60 * 1000 ))
AUTO_LOG="$HOME/ai/notes/health/claude-desktop-autoupdate-$(hostname -s).log"

auto_log() {
	mkdir -p "${AUTO_LOG%/*}"
	printf '%s %s\n' "$(date +%Y-%m-%dT%H:%M:%S%z)" "$*" >> "$AUTO_LOG"
}

user_is_away() {  # screen locked, or no keyboard/mouse input for 15 minutes
	local locked idle
	locked=$(gdbus call --session --dest org.gnome.ScreenSaver --object-path /org/gnome/ScreenSaver \
		--method org.gnome.ScreenSaver.GetActive 2>/dev/null) || locked=''
	if [[ $locked == '(true,)' ]]; then return 0; fi
	idle=$(gdbus call --session --dest org.gnome.Mutter.IdleMonitor --object-path /org/gnome/Mutter/IdleMonitor/Core \
		--method org.gnome.Mutter.IdleMonitor.GetIdletime 2>/dev/null | grep -oE '[0-9]+' | tail -n 1) || idle=''
	[[ -n $idle ]] && (( idle >= IDLE_MIN_MS ))
}

quit_app() {  # ask the app to quit (SIGTERM), wait up to 30 seconds
	local i
	app_is_running || return 0
	pkill -TERM -u "$(id -u)" -f -- '--class=com.anthropic.Claude' >/dev/null 2>&1 || true
	for i in $(seq 1 30); do
		app_is_running || return 0
		sleep 1
	done
	return 1
}

start_app() {  # start hidden, as at login, in its own unit so it outlives this job
	systemd-run --user --collect --quiet --unit="claude-desktop-relaunch-$(date +%s)" -- "$APP" --startup >/dev/null 2>&1 || return 1
	sleep 30
	app_is_running
}

doctor_fails() {  # print the [FAIL] lines of a doctor report, sorted
	grep -F '[FAIL]' "$1" 2>/dev/null | sed -E 's/\(.*\)//; s/[0-9.]+-[0-9.]+//g' | sort -u || true
}

cmd_auto_update() {
	local installed latest published_epoch eligible was_running=false rc=0 new reason='' new_fails
	local run_log="$STATE_DIR/autoupdate-last-run.txt"
	mkdir -p "$STATE_DIR"

	installed=$(installed_version)
	if [[ -z $installed ]]; then
		auto_log "FAIL could not read the installed version"
		send_notification 'Claude Desktop auto-update failed' "Could not read the installed version. See $AUTO_LOG" || true
		return 1
	fi
	if ! fetch_latest; then
		auto_log "SKIP could not read the latest release from GitHub (installed $installed); retry tomorrow"
		write_status "$installed" '' 'Could not read GitHub; retry tomorrow'
		return 0
	fi
	latest=$(version_for_tag "$LATEST_TAG")
	if ! is_newer "$latest" "$installed"; then
		auto_log "OK up to date $installed"
		write_status "$installed" "$latest" 'Up to date'
		return 0
	fi
	if [[ -z $LATEST_SHA ]]; then
		auto_log "WAIT $installed -> $latest: GitHub has no checksum for it yet"
		write_status "$installed" "$latest" 'Update available, waiting for a published checksum'
		return 0
	fi
	published_epoch=$(date -d "$LATEST_PUBLISHED" +%s 2>/dev/null) || published_epoch=$(date +%s)
	if (( $(date +%s) - published_epoch < MIN_AGE_DAYS * 86400 )); then
		eligible=$(date -d "@$(( published_epoch + MIN_AGE_DAYS * 86400 ))" +%F)
		auto_log "WAIT $installed -> $latest released $(date -d "@$published_epoch" +%F); installs from $eligible (${MIN_AGE_DAYS}-day safety delay)"
		write_status "$installed" "$latest" "Update available, installs from $eligible (${MIN_AGE_DAYS}-day safety delay)"
		return 0
	fi
	if app_is_running; then
		if ! user_is_away; then
			auto_log "DEFER $installed -> $latest: the computer is in use; retry tomorrow"
			write_status "$installed" "$latest" 'Update ready, deferred because the computer was in use'
			return 0
		fi
		was_running=true
	fi

	# Baseline doctor report of the current version, to compare against after the update.
	timeout 120 "$APP" --doctor > "$STATE_DIR/doctor-before.txt" 2>&1 || true

	if [[ $was_running == true ]] && ! quit_app; then
		auto_log "DEFER $installed -> $latest: Claude Desktop did not quit within 30 seconds; retry tomorrow"
		write_status "$installed" "$latest" 'Update ready, deferred because the app did not quit'
		return 0
	fi

	( cmd_update "$LATEST_TAG" "$LATEST_SHA" ) > "$run_log" 2>&1 || rc=$?

	new=$(installed_version)
	if (( rc != 0 )) && [[ $new == "$installed" ]]; then
		# Stopped before the app was replaced: nothing to roll back.
		if [[ $was_running == true ]]; then start_app || true; fi
		auto_log "FAIL update to $latest stopped (exit $rc); still on $installed. Details: $run_log"
		write_status "$installed" "$latest" "Update failed; still on $installed"
		send_notification 'Claude Desktop auto-update failed' "Still on $installed (nothing changed). Details: $run_log" || true
		return 1
	fi

	# Verify: right version, no new doctor failures, and (if it was open) it starts and keeps running.
	if (( rc != 0 )); then
		reason="the update stopped after replacing the app (exit $rc)"
	elif [[ $new != "$latest" ]]; then
		reason="version reads '$new', expected $latest"
	else
		new_fails=$(comm -13 <(doctor_fails "$STATE_DIR/doctor-before.txt") <(doctor_fails "$STATE_DIR/doctor-last.txt"))
		if [[ -n $new_fails ]]; then reason="new doctor failures: $(tr '\n' ' ' <<<"$new_fails")"; fi
	fi
	if [[ -z $reason && $was_running == true ]] && ! start_app; then
		reason='the app did not stay running after the restart'
	fi

	if [[ -z $reason ]]; then
		local restarted=''
		if [[ $was_running == true ]]; then restarted=', restarted'; fi
		auto_log "OK updated $installed -> $latest (checksum verified, doctor clean$restarted)"
		write_status "$latest" "$latest" "Updated automatically from $installed"
		send_notification 'Claude Desktop updated' "$installed -> $latest. Checksum verified, health check clean. Old version kept for rollback." || true
		return 0
	fi

	# Roll back to the previous version.
	quit_app || true
	if [[ -f $APP.previous ]]; then
		discard "$APP"
		mv -f "$APP.previous" "$APP"
	fi
	new=$(installed_version)
	if [[ $was_running == true ]]; then start_app || true; fi
	if [[ $new == "$installed" ]]; then
		auto_log "ROLLBACK $latest failed its check ($reason); back on $installed. Details: $run_log"
		write_status "$installed" "$latest" "Update to $latest rolled back: $reason"
		send_notification 'Claude Desktop update rolled back' "$latest failed its check ($reason). Back on $installed. Details: $AUTO_LOG" || true
	else
		auto_log "FAIL rollback after a failed update ($reason): version now reads '$new'. Manual check needed; runbook section 5"
		write_status "$new" "$latest" 'ROLLBACK FAILED: manual check needed'
		send_notification 'Claude Desktop needs attention' "Update to $latest failed and the rollback did not complete. See $AUTO_LOG and runbook section 5." || true
	fi
	return 1
}

case "${1:-}" in
	check)      cmd_check ;;
	install)    cmd_install ;;
	check-update) shift; cmd_check_update "$@" ;;
	update)     shift; cmd_update "$@" ;;
	auto-update) cmd_auto_update ;;
	notify-on)  cmd_notify_on ;;
	notify-test) cmd_notify_test ;;
	notify-send-test) cmd_notify_send_test ;;
	notify-status) cmd_notify_status ;;
	notify-off) cmd_notify_off ;;
	hotkey-on)  cmd_hotkey_on ;;
	hotkey-off) cmd_hotkey_off ;;
	uninstall)  shift; cmd_uninstall "$@" ;;
	*) say 'Usage: bash claude-desktop-appimage.sh {check|install|hotkey-on|hotkey-off|check-update|update [<tag> <sha256>]|auto-update|notify-on|notify-test|notify-status|notify-off|uninstall [--purge]}'; exit 2 ;;
esac
