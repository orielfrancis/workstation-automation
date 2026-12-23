# Rules for AI agents

This repo automates a Bluefin DX workstation. Read README.md first.
These rules are mandatory.

## The OS is immutable
- Never run `dnf install`, `rpm-ostree install`, or edit anything under `/usr`.
  Install software with Flatpak (GUI apps), Homebrew (CLI tools) or Distrobox.
- Never run `ujust update` or `rpm-ostree reset`. Layered packages make bootc
  refuse the update, and reset would remove them. For manual OS updates use
  `rpm-ostree upgrade`, `flatpak update`, `brew upgrade`.
- Never suggest these commands in code, docs or AI prompts either.

## The health check stays read-only
- `bluefin/scripts/health-check.sh` may only *observe* the system. No sudo, no
  installs, no service restarts, no config changes, no deleting.
- It may write only its own output: the raw file, the temp file and the report.
- New checks must be read-only commands wrapped in `run` (180-second timeout).
- The Claude call must keep write and network tools blocked (`--disallowedTools`).

## Scripts must pass ShellCheck
- Run `shellcheck -S warning bluefin/scripts/*.sh mac/scripts/*.sh shared/scripts/*.sh secureblue/scripts/*.sh bazzite/scripts/*.sh` before proposing a change.
  No warnings or errors; `info` notes are fine when the code is intentional.
- Bash scripts: `#!/usr/bin/env bash`; quote variables.
- Exception: `mac/scripts/*.sh` and `shared/scripts/*.sh` (run on both machines)
  use `#!/bin/bash`, the macOS system bash (3.2),
  so they behave the same whether or not Homebrew bash is installed. Keep them
  bash-3.2 compatible (no `mapfile`, no associative arrays).
- Exception: `shared/scripts/router-network-report.sh` runs on the home router, so it is
  BusyBox `sh` with `#!/bin/sh`. It must stay read-only: it changes no setting and writes
  no file. It is installed on the router by hand (README "Network Map"), never by auto-deploy.
- `secureblue/scripts/*.sh` run only on the secureblue laptop: `#!/usr/bin/env bash`, same lint.
- `bazzite/scripts/*.sh` run only on the Bazzite laptop: `#!/usr/bin/env bash`, same lint.
- Exception: `bluefin/scripts/lid-is-open.sh` is intentionally POSIX `sh`
  with `#!/bin/sh` and shell built-ins only, because PAM (`pam_exec`) runs it
  with a minimal environment. Don't convert it to bash.

## Authentication (PAM) changes
- Change PAM only through the custom authselect profile
  (`/etc/authselect/custom/lid-aware-fp/`), never by editing `/etc/pam.d`
  directly. See `bluefin/auth/README.md`.
- Every `authselect select` or `apply-changes` uses a named `--backup=...`.
- A root shell (`sudo -i`) must be open in a second terminal before any PAM
  change, and stay open until the tests pass.

## systemd units use full paths
- `ExecStart=` and every path in a unit must be absolute, or use a systemd
  specifier such as `%h` (home folder). No `~`, no `$HOME`, no relying on `PATH`.
- These are **user** units (`~/.config/systemd/user`, `systemctl --user`).
  Don't turn them into system units.
- Keep `Persistent=true` on timers.

## No secrets or personal data
- Never commit tokens, passwords, keys, `.env` files, raw health data (`raw/`),
  report contents, IP addresses or Tailscale names.
- Never commit `u2f_keys` or any other key material (YubiKey registrations,
  private keys, recovery codes).
- Check the diff for personal details before every commit.

## Deploys go through auto-deploy
- Merging to `main` deploys every `deploy` line of `bluefin/deploy/manifest.txt`,
  `secureblue/deploy/manifest.txt`
  and `mac/deploy/manifest.txt` within the hour. Treat a merge as a deploy.
- A new script that should run somewhere goes into the right manifest. Units,
  launchd plists and sudo-level files are `check` lines: never `deploy`.
- Keep README.md "Install" in step with the manifests.

## Never delete files
- Don't use `rm`. Move files to `~/ai/_to_delete/` instead; `clean-to-delete`
  removes them after 21 days, with a reminder at day 14.
- The deletions inside `bluefin/scripts/clean-to-delete.sh` (reminder day 14,
  delete day 21) and `mac/scripts/clean-to-delete.sh` (reminders day 5 and 6,
  delete from day 7, Oriel's choice on 2026-12-01) are the designed exceptions.
  Both delete only inside `~/ai/_to_delete` and only after a reminder went out.
  Don't widen what they delete, shorten their delays, or run them without
  `--dry-run` while testing.

## Don't touch the live system without asking
- Don't install, enable, disable or restart units, or copy files into place,
  unless the owner asks. Show the exact commands and how to undo them first.
- Don't change, duplicate or "fix" the existing automations (`uupd.timer`,
  `bluefin-health.timer`, `brew-upgrade.timer`, `clean-to-delete.timer`,
  `logrotate.timer`) without asking.

## Dev container
- `.devcontainer/` is for authoring and linting only. Never run the
  automation scripts, `systemctl`, `brew` or `flatpak` inside the container;
  they target the Bluefin host.
- Lint with `shellcheck -S warning bluefin/scripts/*.sh mac/scripts/*.sh shared/scripts/*.sh secureblue/scripts/*.sh bazzite/scripts/*.sh` before proposing a
  script change.
- Commit, sign and push only on the host. The GPG key is not in the container.
- Never add host mounts of `~/.ssh`, `~/.gnupg` or any credentials to
  `devcontainer.json`.
- Keep the base image tag pinned (`ubuntu-24.04`); never use a floating tag
  such as `ubuntu` or `latest`.
- Install Claude Code with Anthropic's native installer as the `vscode` user,
  not with the Dev Container Feature. The Feature installs as root, which
  blocks auto-update.

## Git workflow
- Never commit directly to `main`. Create a branch (`fix/...`, `feat/...`,
  `docs/...`) and propose changes through a pull request.
- In the PR description, say what changed, why, how it was tested
  (ShellCheck output, `--dry-run`, a manual service run), and how to undo it.
- Keep README.md in sync when behavior, schedules or paths change.
