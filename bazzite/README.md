# Bazzite laptop (oxps3-bazz)

Dell XPS 13 9315 with Bazzite DX (GNOME). A spare laptop, set up like `secureblue/` (oxps2).
Bazzite's own `uupd.timer` updates the OS, Flatpak and Homebrew each day; that is not duplicated.
There is no Syncthing here: the notes travel through the notes hub.

| File | What it is |
| --- | --- |
| `deploy/manifest.txt` | What auto-deploy installs (deploy) or only compares (check) on this laptop |
| `scripts/oxps3-check.sh` | Read-only status. `--report` writes `~/ai/notes/health/oxps3-bazz-<date>.md` and notifies on CHECK |
| `systemd/oxps3-health.*` | Its user timer: 20 minutes after boot, then daily |
| `backup/` | The restic backup to pCloud `Backups/restic-oxps3-bazz`. The script is `bluefin/scripts/restic-backup.sh`; `machine.conf` holds this laptop's settings |
| `systemd/restic-backup.timer` | 15 minutes after boot, then daily. The service is `bluefin/systemd/restic-backup.service` |
| `systemd/auto-deploy.service` | The Bluefin unit with this laptop's manifest |

## Install (once, after the merge)

```
D=~/.local/share/auto-deploy
mkdir -p $D
git clone https://github.com/orielfrancis/workstation-automation.git $D/workstation-automation
R=$D/workstation-automation
U=~/.config/systemd/user
install -Dm755 $R/shared/scripts/auto-deploy.sh ~/ai/sysadmin/auto-deploy/auto-deploy.sh
install -m644 $R/bazzite/systemd/* $U/
install -m644 $R/bluefin/systemd/auto-deploy.timer $U/
install -m644 $R/bluefin/systemd/clean-to-delete.* $U/
install -m644 $R/bluefin/systemd/restic-backup.service $U/
systemctl --user daemon-reload
systemctl --user enable --now auto-deploy.timer
systemctl --user start auto-deploy.service
systemctl --user enable --now clean-to-delete.timer
systemctl --user enable --now oxps3-health.timer
```

Expected result: `~/ai/notes/health/auto-deploy-oxps3-bazz.log` has a new line with `OK`.

## Set up the backup (once)

restic and rclone are part of Bazzite DX.

1. Connect rclone to pCloud. The sign-in opens in the browser: `rclone config create pcloud pcloud`
2. Create the password file and the repository: `~/ai/sysadmin/backup/restic-backup.sh init`
3. Save the password in 1Password as `restic-oxps3-bazz`. Without it, the backup cannot be restored.
4. Start the schedule and the first backup:

```
systemctl --user enable --now restic-backup.timer
systemctl --user start restic-backup.service
```

## Undo

```
systemctl --user disable --now auto-deploy.timer oxps3-health.timer
systemctl --user disable --now clean-to-delete.timer restic-backup.timer
```

The scripts and the pCloud repository stay where they are.
