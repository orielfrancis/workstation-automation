# secureblue laptop (oxps2)

Dell XPS 13 with secureblue (hardened Fedora Atomic). A spare laptop, used rarely.
It gets the notes-hub scripts, Flatpak updates, a daily health report and the `_to_delete`
cleanup, kept current by auto-deploy. secureblue itself stages OS updates
(`rpm-ostreed-automatic.timer`) and upgrades Homebrew (`brew-upgrade.timer`); these are not duplicated.

| File | What it is |
| --- | --- |
| `deploy/manifest.txt` | What auto-deploy installs (deploy) or only compares (check) on this laptop |
| `scripts/flatpak-update.sh` | Daily Flatpak app update: 10 minutes after boot, only on the charger, only with 5 GB free. Never restarts anything |
| `scripts/oxps2-check.sh` | Read-only status. `--report` writes `~/ai/notes/health/oxps2-<date>.md` and notifies on CHECK |
| `systemd/flatpak-update.*`, `systemd/oxps2-health.*` | Their user timers. The cleanup uses `bluefin/scripts/clean-to-delete.sh` and its Bluefin units |
| `backup/include.txt`, `backup/exclude.txt`, `backup/machine.conf` | The restic backup to pCloud `Backups/restic-oxps2`. The script is `bluefin/scripts/restic-backup.sh`; `machine.conf` gives it this laptop's repository and password file, and turns off the Hermes, T3 Code, Rex and Open WebUI copies |
| `systemd/restic-backup.timer` | 15 minutes after boot, then daily. The service is `bluefin/systemd/restic-backup.service` |
| `systemd/auto-deploy.service` | The Bluefin unit with this laptop's manifest. The timer is `bluefin/systemd/auto-deploy.timer` |

## Install (once, after the merge)

Make the pull-only clone that auto-deploy uses:

```
D=~/.local/share/auto-deploy
mkdir -p $D
git clone https://github.com/orielfrancis/workstation-automation.git $D/workstation-automation
```

Install the script and the units, then start the timer:

```
R=$D/workstation-automation
install -Dm755 $R/shared/scripts/auto-deploy.sh ~/ai/sysadmin/auto-deploy/auto-deploy.sh
U=~/.config/systemd/user
install -m644 $R/secureblue/systemd/auto-deploy.service $U/
install -m644 $R/bluefin/systemd/auto-deploy.timer $U/
systemctl --user daemon-reload
systemctl --user enable --now auto-deploy.timer
systemctl --user start auto-deploy.service
```

Expected result: `~/ai/notes/health/auto-deploy-oxps2.log` has a new line with `OK`.

## Install the timers (once, after the merge that adds them)

Auto-deploy installs the scripts within the hour. Then install and start the units:

```
R=~/.local/share/auto-deploy/workstation-automation
U=~/.config/systemd/user
install -m644 $R/secureblue/systemd/flatpak-update.* $U/
install -m644 $R/secureblue/systemd/oxps2-health.* $U/
install -m644 $R/bluefin/systemd/clean-to-delete.* $U/
systemctl --user daemon-reload
systemctl --user enable --now flatpak-update.timer
systemctl --user enable --now oxps2-health.timer
systemctl --user enable --now clean-to-delete.timer
```

Logs: `~/ai/notes/health/flatpak-update-oxps2.log`, `oxps2-health-oxps2.log`,
`clean-to-delete-oxps2.log`. Report: `~/ai/notes/health/oxps2-<date>.md`.

Undo the timers:

```
systemctl --user disable --now flatpak-update.timer
systemctl --user disable --now oxps2-health.timer
systemctl --user disable --now clean-to-delete.timer
```

## Set up the backup (once)

restic and rclone come from Homebrew: `brew install restic rclone`.

1. Connect rclone to pCloud. This opens the pCloud sign-in in the browser. Answer the questions as
   in the runbook: name `pcloud`, storage `pcloud`, the rest default.

```
rclone config
```

2. Create the password file and the repository. The script prints no password.

```
~/ai/sysadmin/backup/restic-backup.sh init
```

3. Save the password in 1Password as `restic-oxps2`. Without it, the backup cannot be restored.
4. Install the units and run the first backup:

```
R=~/.local/share/auto-deploy/workstation-automation
U=~/.config/systemd/user
install -m644 $R/bluefin/systemd/restic-backup.service $U/
install -m644 $R/secureblue/systemd/restic-backup.timer $U/
systemctl --user daemon-reload
systemctl --user enable --now restic-backup.timer
systemctl --user start restic-backup.service
```

Log: `~/ai/notes/health/restic-backup-oxps2.log`. Undo: `systemctl --user disable --now restic-backup.timer`.
The repository in pCloud stays; move it aside in pCloud only after you decide.

## Undo

```
systemctl --user disable --now auto-deploy.timer
mv ~/.config/systemd/user/auto-deploy.* ~/ai/_to_delete/
systemctl --user daemon-reload
```

The notes-hub scripts stay where they are and keep working.
