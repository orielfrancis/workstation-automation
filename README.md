# Workstation automation (Bluefin DX)

[![ShellCheck](https://github.com/orielfrancis/workstation-automation/actions/workflows/shellcheck.yml/badge.svg)](https://github.com/orielfrancis/workstation-automation/actions/workflows/shellcheck.yml)

Scripts and systemd user units that keep my Bluefin DX workstation
(Fedora Atomic / Universal Blue) healthy. Everything runs as my user: no root,
nothing installed into the immutable OS image. The two exceptions are
applied by hand with sudo: `bluefin/auth/` (PAM) and `bluefin/uupd/config.json`.

```
.devcontainer/
├── Dockerfile                dev container image (authoring and linting only)
└── devcontainer.json         VS Code Dev Containers settings
bluefin/
├── backup/
│   ├── include.txt           what the laptop's restic backup saves
│   └── exclude.txt           what it leaves out (programs, caches, models, browser profiles, trash)
├── deploy/
│   └── manifest.txt          what auto-deploy installs (deploy) or only compares (check) on Bluefin
├── auth/
│   └── README.md             lid-aware fingerprint + YubiKey sudo (manual, system-level)
├── scripts/
│   ├── health-check.sh       nightly read-only health report
│   ├── hermes-phone-check.sh  read-only: can the phones reach Hermes, and only with a sign-in?
│   ├── brief.sh              weekly / monthly short briefs (health, fixes, changes)
│   ├── claude-desktop-appimage.sh  install, update and auto-update the Claude Desktop AppImage
│   ├── clean-to-delete.sh    reminder + cleanup for ~/ai/_to_delete
│   ├── lid-is-open.sh        PAM lid check (installed to /usr/local/bin/lid-is-open)
│   ├── obsidian-mirror.sh    one-way copy of ~/ai/notes into the AI-Vault (95-Mirror)
│   ├── obsidian-vault-check.sh  read-only AI-Vault health check
│   └── restic-backup.sh      daily encrypted, versioned backup of the AI work to pCloud
├── systemd/
│   ├── auto-deploy.service    / .timer
│   ├── bluefin-health.service / .timer
│   ├── brew-update.service    / .timer
│   ├── brew-upgrade.service   / .timer
│   ├── brief@.service + brief-weekly.timer / brief-monthly.timer
│   ├── claude-desktop-autoupdate.service / .timer
│   ├── clean-to-delete.service / .timer
│   ├── obsidian-mirror.service / .timer
│   ├── restic-backup.service  / .timer
│   ├── hermes-gateway.service.d/container-network.conf   drop-in: keep Hermes's container online after a restart
│   └── uresourced.service.d/restart.conf   drop-in: restart Fedora's uresourced user service after a crash
├── tests/
│   ├── hermes-phone-check.test.sh  tests for the Hermes phone check
│   ├── l4d2-watch.test.sh   tests for the l4d2-watch lines of the health check
│   └── restic-backup.test.sh  tests for the restic backup (bash bluefin/tests/...)
└── uupd/
    └── config.json           turns off uupd's brew module (installed to /etc/uupd/config.json; system-level, needs sudo)
mac/
├── backup/
│   ├── include.txt           what the Mac's restic backup saves
│   └── exclude.txt           what it leaves out (programs, caches, models, trash)
├── deploy/
│   └── manifest.txt          what auto-deploy installs or compares on the Mac Mini
├── setup-map/
│   ├── template.html         Setup Map page (generic renderer; the data comes from stack-map)
│   ├── system-template.html  System Map page (the Nov 7 layout, data-driven; IBM Plex embedded)
│   ├── network-template.html Network Map page (takes its fonts from system-template.html)
│   ├── firewall-template.html Firewall Map page (takes its fonts from system-template.html)
│   └── notes-template.html   Notes Map page (takes its fonts from system-template.html)
├── tests/
│   ├── fixtures/setup-map.sample.yaml  made-up inventory for the Setup Map tests and previews
│   ├── setup-map-build.test.sh         tests for the Setup Map build (bash mac/tests/...)
│   ├── setup-map-serve.test.sh         tests for the Setup Map page server
│   ├── system-map-build.test.sh        tests for the System Map build
│   ├── network-map-build.test.sh       tests for the Network Map build (Mac and Linux)
│   ├── firewall-map-build.test.sh      tests for the Firewall Map build (Mac and Linux)
│   ├── notes-map-build.test.sh         tests for the Notes Map build (Mac and Linux)
│   ├── fixtures/network-map.sample.yaml made-up plan for the Network Map tests
│   ├── fixtures/system-map.sample.yaml made-up inventory for the System Map tests
│   ├── rex-health.test.sh              tests for the Rex health check (bash mac/tests/...)
│   └── wintermute-vault-pull.test.sh   tests for the vault pull (bash mac/tests/...)
├── launchd/
│   ├── com.oriel.clean-to-delete.plist                 daily 10:00 cleanup of ~/ai/_to_delete
│   ├── com.oriel.mac-health.plist                      daily 02:50 health report of the Mac
│   ├── com.oriel.llm-wiki-backup.plist                 hourly LLM Wiki git backup on the Mac
│   ├── com.oriel.restic-backup.plist                   daily 02:30 restic backup to pCloud
│   ├── com.oriel.rex-health.plist                      hourly read-only check of the Rex terminal servers
│   ├── com.oriel.setup-map-build.plist                 hourly Setup Map page build
│   ├── com.oriel.setup-map-serve.plist                 serves the Setup Map on 127.0.0.1:8787 (Mac only)
│   ├── com.oriel.wintermute-vault-pull.plist           hourly read-only pull of wintermute-lab's vault
│   └── com.oriel.workstation-automation-deploy.plist   hourly auto-deploy on the Mac
└── scripts/
    ├── clean-to-delete.sh    Mac cleanup of ~/ai/_to_delete: reminders day 5 and 6, delete from day 7
    ├── llm-wiki-backup.sh    hourly: commit the LLM Wiki and push it to its private GitHub repo
    ├── llm-wiki-move.sh      one-time: move the LLM Wiki out of ~/Documents (run on the Mac)
    ├── restic-backup.sh      daily encrypted, versioned backup of the AI work to pCloud
    ├── rex-health.sh         hourly: read-only check of the Rex terminal servers (Mac and laptop)
    ├── setup-map-build.sh    hourly: pull stack-map, build the Setup Map page from it; flag unmapped things
    ├── setup-map-serve.py    always on: the Setup Map page server (http.server with relative folder redirects)
    ├── system-map-build.sh   called by setup-map-build.sh: build the System Map page
    ├── network-map-build.py  called by setup-map-build.sh: build the Network Map page
    ├── firewall-map-build.py called by setup-map-build.sh: build the Firewall Map page
    ├── notes-map-build.py    called by setup-map-build.sh: build the Notes Map page
    ├── to-markdown.sh        by hand: convert study PDFs and documents to Markdown (MarkItDown)
    └── wintermute-vault-pull.sh  hourly: pull wintermute-lab's vault read-only; alert on rewrite, secret, silence
shared/
├── tests/
│   ├── notes-sync.test.sh     a pretend GitHub, web session and two machines (Mac and Linux)
│   ├── publish-notes.test.sh  two pretend machines: stale copies, edits on both, undo (Mac and Linux)
│   └── pull-ai-config.test.sh a pretend GitHub: updates, merged and open branches, failures (Mac and Linux)
└── scripts/
    ├── auto-deploy.sh        pull main, deploy merged scripts, verify, report drift (both machines)
    ├── notes-setup.sh        connect a computer to the notes hub, or disconnect it
    ├── notes-sync.py         keep the notes and the private notes hub on GitHub equal
    ├── publish-notes.sh      put a note in every notes location, from either machine (pubmdnotes)
    ├── pull-ai-config.sh     hourly: keep the agent rules (ai-config, stack-map) up to date
    └── router-network-report.sh  read-only report, installed by hand on the home router
```

## Automations

| Timer | Schedule | What it does |
|---|---|---|
| `brew-update.timer` | Daily 04:30 | `brew update`: refreshes package lists, installs nothing |
| `bluefin-health.timer` | Daily 04:45 | Read-only health report |
| `brew-upgrade.timer` | Sundays 05:15 | `brew upgrade --formula` |
| `restic-backup.timer` | Daily 03:00 | Encrypted, versioned backup of the AI work to pCloud |
| `stack-facts.timer` | Daily 04:35 | Reports what is installed and running to the private stack-map repo |
| `clean-to-delete.timer` | Daily 10:00 | Reminds about, then deletes, old files in `~/ai/_to_delete` |
| `brief-weekly.timer` | Sundays 18:00 | Short brief of the previous Sunday–Saturday |
| `brief-monthly.timer` | 1st of month 09:00 | Short brief of the previous month |
| `obsidian-mirror.timer` | Every 30 minutes | One-way copy of `~/ai/notes` into the AI-Vault's `95-Mirror` |
| `auto-deploy.timer` | Hourly | Pull `main`, install merged scripts, verify them, report drift |
| `claude-desktop-autoupdate.timer` | Daily 04:20 | Install a new Claude Desktop release when it is safe, with auto-rollback |
| `model-watch.timer` | Mondays 12:00 | Look for better versions of the AI models in use and try them. Report only |

On the Mac Mini, launchd agents run auto-deploy (`com.oriel.workstation-automation-deploy`) and
the LLM Wiki git backup (`com.oriel.llm-wiki-backup`) and the wintermute-lab vault pull
(`com.oriel.wintermute-vault-pull`) and the Setup Map build (`com.oriel.setup-map-build`)
and the Rex health check (`com.oriel.rex-health`)
hourly, and the restic backup
(`com.oriel.restic-backup`) daily at 02:30, and the `_to_delete` cleanup
(`com.oriel.clean-to-delete`) daily at 10:00, and the health report
(`com.oriel.mac-health`) daily at 02:50. The Setup Map page server
(`com.oriel.setup-map-serve`) runs all the time.

All twelve timers use `Persistent=true`: a run missed because the machine was
off or asleep runs at the next boot or login.

### bluefin-health: nightly health report

Runs after Bluefin's own updater (`uupd.timer`, about 04:00–04:15), so the
report shows the result of that night's update.

1. **Collect.** Runs read-only commands, with no sudo and a 180-second limit
   each: `hostnamectl`, `rpm-ostree status`, disk, memory, failed system and
   user units, journal errors for the last 24 hours (grouped and counted),
   recent boots and shutdowns, power profile (`tuned-adm`), temperatures,
   battery, pending Flatpak / Homebrew / firmware updates, Tailscale status,
   the pCloud client, top memory users, and the Claude Code version.
   Homebrew's package lists are fresh because `brew-update.timer` runs at
   04:30. The health check itself never runs `brew update`, so it stays
   read-only. It also checks the 1Password cask: the installed version, whether the
   program file exists, and whether an update is waiting.
   `hermes-phone-check.sh` checks the address that the phones use for Hermes: it must
   answer, refuse a visitor without a sign-in, and not be open to the internet. A
   problem appears under "Needs you". Run it by hand at any time:
   `~/ai/sysadmin/health/hermes-phone-check.sh`
   Saved to `~/ai/sysadmin/health/raw/bluefin-YYYY-MM-DD.txt` (local only).
2. **Summarize.** Sends the raw data, plus the previous report for comparison,
   to Claude Code in headless mode (`claude -p`) with no write tools (Bash,
   Edit, Write, NotebookEdit, WebFetch and WebSearch are blocked). The prompt
   lists the known harmless noise and sets the "Attention" thresholds.
3. **Write.** Saves the report to `~/ai/notes/health/bluefin-YYYY-MM-DD.md`.
   If the AI step fails, it writes a fallback report that holds the raw data
   and is marked `Status: Attention`.
4. **1Password alert.** If 1Password is missing, or an update is waiting, the
   script itself adds a `## 1Password` section to the report. The section
   holds the exact command (`brew upgrade --cask 1password-gui-linux`). The
   script also sends a separate "1Password needs attention" notification.
   This step doesn't depend on the AI summary.
5. **Notify.** Sends a desktop notification with the status line.

Service limits: `Nice=10`, 20-minute timeout.
Run it now: `systemctl --user start bluefin-health.service`

### mac-health: nightly health report of the Mac Mini

`mac/scripts/mac-health-check.sh` runs on the Mac at 02:50 and writes
`~/ai/notes/health/mac-<date>.md`: a table, what changed since the last report, and "Needs you".
It is read-only, and it uses no AI model and no app. It replaced a claude.ai task in December 2026:
that task needed the Claude app on the Mac, stopped when the app was closed, and nobody was told.

- **Two exceptions to read-only:** `brew update` refreshes the package list, and on Sundays the
  rebuild kit in `~/ai/notes/mac-config` is refreshed. A settings file that seems to hold a password
  is not copied.
- **Log:** `mac-health-<host>.log`, one line per run. The laptop's report reads it, repeats what needs
  you, and says so when last night's run is missing.
- **GitHub checks:** one read-only question to GitHub, with the `gh` sign-in of the Mac. A repo whose
  automatic checks failed on the newest commit of its main branch goes to "Needs you", with a link. If
  GitHub gives no answer, the report says that too.
- **Try it:** `~/ai/sysadmin/health/mac-health-check.sh --dry-run` prints the report and saves nothing.
- **Tests** (run on the Mac): `bash mac/tests/mac-health-check.test.sh`

### brew-update: daily Homebrew metadata refresh

Runs `brew update --quiet` at 04:30. It refreshes the package lists and taps,
and installs nothing. uupd used to do this nightly, until its brew module was
turned off (see below). Without this refresh, the 04:45 health check would see
a new 1Password version only after Sunday's `brew-upgrade` run.
Service limits: `Nice=10`, 15-minute timeout.
Log: `journalctl --user -u brew-update`

### brew-upgrade: weekly Homebrew upgrade

This timer runs `brew upgrade --formula` to install new versions of formulae.
Casks are skipped: the 1Password cask (`ublue-os/tap/1password-gui-linux`)
needs sudo to upgrade, so an unattended run fails. Upgrade casks
manually with `brew upgrade --cask <name>`.

**uupd's brew module is turned off** with `bluefin/uupd/config.json`, which
is installed to `/etc/uupd/config.json`. uupd 1.5.2 runs `brew upgrade -y`,
which includes casks, not only `brew update`. On 2026-11-08 that unattended
run waited about 38 hours for a sudo prompt on the 1Password cask. It then
failed partway, and Homebrew's rollback removed 1Password completely. Check
the setting with `uupd config-dump | grep -A2 '"brew"'`.
Service limits: `Nice=10`, 45-minute timeout.
Log: `journalctl --user -u brew-upgrade`

### briefs: weekly and monthly summaries

The briefs are short reminders of what happened, not reports. Each one has a
one-sentence health line, then a `### heading` and one or two sentences for
each fix, change, or open item.

- **Weekly:** Sundays at 18:00. It covers the last full Sunday–Saturday week
  and is saved as `~/ai/notes/briefs/weekly-<start date>.md`.
- **Monthly:** the 1st at 09:00. It covers the previous month, mostly using
  that month's weekly briefs, and is saved as
  `~/ai/notes/briefs/monthly-YYYY-MM.md`.

The script reads three sources: health-report status lines and their changes
sections (Bluefin and Mac), the titles and headings of session notes and
runbooks changed in the period (`~/ai/notes`, the vault's `40-Sessions`),
and git commit subjects from the repos in `~/dev`. It then calls `claude -p`
with all tools blocked.

The output is copied to `~/Documents/syncshared/ai-notes/briefs/`.
`~/ai/notes` itself syncs through pCloud and is mirrored into the
AI-Vault (`95-Mirror`). Each run sends a desktop notification. The briefs
are personal, so they are never committed here.

Run now: `systemctl --user start brief@weekly.service`.
Test without touching the real folder: `bluefin/scripts/brief.sh weekly --out /tmp/x`.

### clean-to-delete: two-stage cleanup of ~/ai/_to_delete

`~/ai/_to_delete` is a holding area: files are moved there instead of being
deleted.

- **Day 14:** one desktop reminder per file (urgent notification, up to 10
  file names listed).
- **Day 21:** the file is deleted, but only if its reminder went out at least
  7 days earlier. A file can never be deleted without a week's warning, even
  if the timer didn't run for a while.
- Empty folders inside `_to_delete` are removed.
- A reminder counts only once the pop-up was actually shown. If nobody is
  logged in to the desktop, the pop-up can't appear: the file is not marked,
  the run logs a WARN, and the next day's run tries again.

Age is measured from when the file **arrived** in the folder (ctime), not from
its modified time; `mv` keeps the old modified time.

State: `~/.local/state/clean-to-delete/` (`notified` and `deleted.log`).
Run log: `~/ai/notes/health/clean-to-delete-<host>.log`, one line per run; the
health report flags it when it says WARN or is older than 26 hours.
Preview without changing anything:

```bash
~/bin/clean-to-delete.sh --dry-run
```

### AI-Vault: mirror, health check and note publishing

The Obsidian AI-Vault lives in the Syncthing-shared folder, so the Bluefin
laptop and the Mac Mini both have it: `~/Documents/syncshared/AI-Vault` on
Bluefin, `~/syncshared/AI-Vault` on the Mac (moved there on 2026-11-29).
Syncthing is the only tool that syncs it. Obsidian's per-device files are
kept out of sync by a `.stignore` at the top of the shared folder, which must
exist on each device because `.stignore` itself never syncs:

```
AI-Vault/.obsidian/workspace*.json
AI-Vault/.trash
(?d).DS_Store
```

- **obsidian-mirror** (every 30 minutes): copies `~/ai/notes` into the
  vault's `95-Mirror/ai-notes` as read-only files. It never deletes: items
  gone from the source move to `95-Mirror/_removed/YYYY-MM-DD/`. It stops
  without changing anything if `~/ai/notes` looks empty. Optional skip list:
  `~/ai/sysadmin/obsidian/mirror-excludes.txt`, one pattern per line. That
  file is personal and is not kept in this repo.
  Log: `journalctl --user -u obsidian-mirror`
- **obsidian-vault-check.sh** (run by hand): read-only checks of the vault's
  folders, Obsidian settings, the Syncthing ignore rules, that pCloud has no
  sync pair for the vault, the mirror, sync-conflict copies and stray secrets.
- **publish-notes.sh** (`shared/scripts/`, the same file on every machine): puts
  note files in `~/ai/notes`, the Syncthing notes folder and the vault's
  `AI Sessions` folder. Run it on whichever machine you are working on. It finds
  the vault by name in Obsidian's own vault list.
  - **An old copy never replaces a newer one.** pCloud and Syncthing deliver at
    different speeds, so a machine can hold an old copy for a while. Each publish
    adds a line to a ledger that says which version replaced which. A copy that
    the ledger knows as replaced is brought up to date, not spread.
  - **Edits made apart on two machines are never merged by guesswork.** The script
    changes nothing, names both files and exits with code 3. `--force FILE` settles it.
  - **An edit that goes back to an earlier text is not undone.** If a note in one of the places has
    an earlier text, but was written after the last publish, the script also stops with code 3.
    `--force FILE` keeps the edit. The 5-minute sync job does not ask: it brings such a copy up to date.
  - **Every replaced version is saved** in `<syncshared>/.publish-history`, which
    Syncthing shares. `--history NAME` lists them; `--force` on one brings it back.
  - `--check` (read only) lists notes whose copies differ. `--archive` moves each
    original into a `published/` folder beside it. `--downloads` does that for every
    `.md` in `~/Downloads` (alias `pubmdnotes`). `--where` lists the places.
  - Tests: `bash shared/tests/publish-notes.test.sh`

### Notes hub: the same notes on every machine and in every Claude app

The private repo `ai-notes` on GitHub is the source of truth for all notes. `notes-sync.py`
runs every 5 minutes on each machine (launchd `com.oriel.notes-sync`, `notes-sync.timer`) and
right after each `publish-notes.sh`. It adds GitHub to the local places and replaces none.

- **Both ways.** A change on one machine, or in a Claude web session, reaches the hub and then
  the other machine. `publish-notes.sh` writes the local places, so replaced versions are saved.
- **Two edits of one note are joined** line by line. If the same lines changed, the hub version
  stays, the other version is saved in `conflicts/` in the hub, and a desktop notice comes.
- **An old copy is never uploaded.** If pCloud or Syncthing brings one back, it is replaced. If
  somebody edited it, only the edit is joined with the newer text.
- **It never deletes a note.** A missing note is written again. A note that was removed from the
  hub stays on the machine.
- **Secrets:** gitleaks scans each upload. A note with a possible secret stays on the machine.
  `hub-excludes.txt` in the hub lists what never goes there.
- **It stops by itself** if half of the notes are missing, or if more than 60 would change.
- **Key:** each machine has its own deploy key, which opens only that one repo.
- **Log:** `~/ai/notes/health/notes-sync-<host>.log`, read by the daily health reports.
- **Look first:** `~/ai/sysadmin/notes-sync/notes-sync.py --dry-run` changes nothing.
- **Tests:** `bash shared/tests/notes-sync.test.sh`

**Set up a machine**, also a new one (needs `git`, `gh` signed in, `gitleaks`):

```
bash ~/ai/sysadmin/notes-sync/notes-setup.sh --prepare
```

Read the trial run. Then start the job:

```
bash ~/ai/sysadmin/notes-sync/notes-setup.sh --start
```

Undo (the notes stay): `bash ~/ai/sysadmin/notes-sync/notes-setup.sh --undo`

### Stack facts: what each machine really has

`shared/scripts/stack-facts.sh` runs every night on both machines (`stack-facts.timer`
at 04:35 on Bluefin, launchd `com.oriel.stack-facts` at 02:35 on the Mac). It looks up
what is installed and running, and pushes the result to the branch `facts` of the
private stack-map repo, so the maps can show where the plan and the machines differ.

- **What it looks up:** only the items in stack-map's `collect/<host>.yaml`. A list can
  choose only from fixed kinds of checks. It can't hold a command, and no listed program
  is run.
- **What it refuses:** a field that is not in stack-map's `schema/facts.yaml`, and text
  that looks like a secret, a private address or a path. Then it pushes nothing.
- **Key:** each machine has its own deploy key for that one repo. `main` is protected
  there, so the key can push facts but can't change the plan.
- **Log:** `~/ai/notes/health/stack-facts-<host>.log`, read by the daily health report.
  A desktop notice comes on FAIL.
- **Try it:** `~/ai/sysadmin/stack-facts/stack-facts.sh --dry-run` prints the report and
  writes nothing. Tests: `bash shared/tests/stack-facts.test.sh`.

**Set up a machine** (once; needs `git`, `gh`, `yq`, `jq`):

```
K=~/.ssh/id_ed25519_stackmap_facts
ssh-keygen -t ed25519 -N '' -f $K -C "facts-$(hostname -s)"
gh repo deploy-key add $K.pub -w \
-R OWNER/stack-map -t "facts-$(hostname -s)"
```

```
D=~/.local/share/stack-facts/repo
C="ssh -i $K -o IdentitiesOnly=yes -o IdentityAgent=none"
C="$C -o BatchMode=yes -o ConnectTimeout=20"
git -c core.sshCommand="$C" clone -b facts \
git@github.com:OWNER/stack-map.git $D
git -C $D config core.sshCommand "$C"
git -C $D config user.name "stack-facts $(hostname -s)"
git -C $D config user.email stack-facts@localhost
git -C $D config commit.gpgsign false
```

Then add `collect/<host>.yaml` in stack-map, and install the timer or the launchd job
(see Install).

### Model watch: better versions of the AI models in use

`bluefin/scripts/model-watch.py` runs on Mondays at 12:00 (`model-watch.timer`). It is
**report only**: it never changes a model setting.

1. **Watch.** It reads which cloud models Hermes and aichat use, and compares them with the
   public OpenRouter list and the list of the AI gateway. It also warns when a model in use
   gets more than 10% more expensive, has an end date or is gone.
2. **Trial.** When a new version for Hermes is at least 7 days old and in the gateway, the old
   and the new model do the same tasks three times: the last IT Morning Brief, a task with
   several tools, and a long summary. Fixed checks come first. Then Claude compares the answers
   without the model names. A trial stops at $1; a normal one costs a few cents.
3. **Advice.** *Switch* (new dated version, at least as good, at most $1 a month more), *Your
   decision* (more expensive, or a new generation) or *Stay*.

The cost per month comes from Hermes's own token counts of the last 30 days. Input and output
are scaled apart, because real use is mostly input and the test tasks are mostly output.
Answers differ from run to run, so a close result can change if you repeat the trial.

- **Report:** `~/ai/notes/health/model-watch-<date>.md`. **Log:** `model-watch-<host>.log` in the
  same folder, read by the daily health report. A desktop notice comes only with news or a failure.
- **Look now, change nothing:** `~/ai/sysadmin/model-watch/model-watch.py watch --dry-run`
- **Compare two models now:** `~/ai/sysadmin/model-watch/model-watch.py trial OLD NEW`
- **Tests** (offline): `bluefin/tests/model-watch.test.sh`
- **Needs:** the system Python with PyYAML (part of Fedora), Hermes and Claude Code.

### Automation pack: auto-deploy, drift check, "Needs you", Claude Desktop auto-update

The aim: a person acts only where it is needed for safety or security, and
logs, notices and reports say what happened.

- **auto-deploy (GitOps).** Merging a PR into `main` is the deploy step.
  Hourly, `shared/scripts/auto-deploy.sh` pulls a dedicated pull-only clone
  (Bluefin: `~/.local/share/auto-deploy/workstation-automation`; Mac:
  `~/dev/workstation-automation`), and only if that clone is on `main`, clean
  and equal to `origin/main`, installs each `deploy` file from the manifest that
  differs, then compares it again. The previous copy is kept as `<file>.prev`.
  `check` files (systemd units, the launchd plist, anything needing sudo) are
  only compared: a difference is **DRIFT**, applied by hand with the Install
  lines below. Log: `~/ai/notes/health/auto-deploy-<host>.log`; status:
  `auto-deploy-<host>.status` (both synced, so each machine's health report
  can read the other's). Notices: on a deploy, on an error, when drift first
  appears, and on the second pull failure in a row. Try it safely with
  `auto-deploy.sh REPO MANIFEST --dry-run`.
- **Rules pull.** `shared/scripts/pull-ai-config.sh` runs hourly on every machine with
  auto-deploy and brings `~/dev/ai-config` and, on the laptops, `~/dev/stack-map` to
  GitHub's `main`. (On the Mac, the Setup Map build pulls stack-map.) If a folder is on
  another branch, the script returns it to `main` only when that branch was pushed, is
  fully merged, has no uncommitted files and was not touched for an hour. It never
  commits, pushes, merges or deletes a branch. One log line per run:
  `~/ai/notes/health/ai-config-pull-<host>.log`. `WARN`: stack-map failed, or a folder
  is behind and its last commit is 7 days old. `FAIL`: ai-config failed. One notice on
  the second problem in a row. The timer and the launchd agent are in the private
  ai-config repo. Tests: `bash shared/tests/pull-ai-config.test.sh`.
- **Drift and status in the health report.** `health-check.sh` adds read-only
  sections for both machines' auto-deploy status, the ai-config pulls, Claude
  Desktop auto-update and open PRs.
- **"Needs you".** The health report ends with a fixed (not AI-written)
  `## Needs you (N)` list: drift, failing or stalled jobs (no run for over 3
  hours), Claude Desktop failures or rollbacks, PRs waiting for review and
  failed user services. If nobody is logged in to the desktop, a "Log in on
  the desktop" line comes first: pCloud (which brings the Mac's logs), the
  GitHub login kept in the keyring and pop-ups all wait for a login, so the
  other items are often knock-on effects. A notice is sent when N > 0. The weekly and monthly
  briefs repeat the newest list and mention deploys, updates and rollbacks.
- **Claude Desktop auto-update.** Daily at 04:20,
  `claude-desktop-appimage.sh auto-update` installs a newer release only if
  it is at least 3 days old, GitHub publishes its SHA-256 (the download must
  match), and the app is closed or you are away (screen locked or 15 minutes
  without input). It backs up `~/.claude`, keeps the old AppImage as
  `.previous`, and checks the new one: version, no new `[FAIL]` lines in
  `--doctor` compared with before, and that it restarts and keeps running.
  If any check fails it **rolls back on its own**. Every run logs one line to
  `~/ai/notes/health/claude-desktop-autoupdate-<host>.log`; each update,
  rollback or failure sends a notice. It replaces the older notify-only
  `claude-desktop-update-check.timer` (`notify-on` still recreates that if
  auto-update is turned off).
- **LLM Wiki move (Mac, one-time).** `mac/scripts/llm-wiki-move.sh`
  `check | move | undo`, run in Terminal on the Mac (SSH cannot read
  `~/Documents`). It moves the wiki to `~/obsidian/llm-wiki`, leaves a link at
  the old path, and points Obsidian at the new one. If iCloud
  "Desktop & Documents Folders" is on, `move` needs `--leave-icloud`, because
  the wiki leaves iCloud. It also refuses while any wiki file is an iCloud-only
  placeholder (download them first with `brctl download`).
- **LLM Wiki git backup (Mac, hourly).** `mac/scripts/llm-wiki-backup.sh`
  replaces the iCloud copy with history and an off-site copy: it commits every
  change in `~/obsidian/llm-wiki` and pushes to a private GitHub repo. Before
  committing it scans the new lines for things that look like credentials (GitHub,
  Anthropic, OpenAI, AWS, Slack tokens, private keys); a match blocks the commit
  and sends a notice. It runs as a launchd agent because the repo is private and
  the GitHub login is in the keychain, which SSH sessions cannot reach.
  One-time setup: `llm-wiki-backup.sh --init <repo URL>`. Log:
  `~/ai/notes/health/llm-wiki-backup-<host>.log`; failures and stalls appear
  under "Needs you".
- **wintermute-lab vault pull (Mac, hourly).** `mac/scripts/wintermute-vault-pull.sh`
  keeps a read-only copy of the Hermes Cloud agent's notes repo
  (`orielfrancis/wintermute-vault`) in `~/obsidian/wintermute-vault`, through a
  read-only deploy key (SSH alias `github-wintermute-ro`). It never pushes. It
  fails loudly, leaving the copy as it was, if GitHub's history was rewritten or
  the Mac copy has local edits; it warns (with a notice) when a pulled change looks
  like a secret (the LLM Wiki list plus Craft MCP addresses), and once when the
  agent has gone quiet (no commit for 8 days; it commits a weekly summary every
  Sunday). One fetch failure stays quiet; a second in a row sends a notice. Tests:
  `bash mac/tests/wintermute-vault-pull.test.sh`. Log:
  `~/ai/notes/health/wintermute-vault-pull-<host>.log`; WARN/FAIL lines and
  stalls appear under "Needs you".
- **Rex health check (Mac, hourly).** `mac/scripts/rex-health.sh` asks the
  Mac's own Rex terminal server and each remote Rex host (default label
  `bluefin`) whether they answer. It is read-only: it never starts, stops or
  changes a server (`--autostart=false`). It fails if the `rex` command is
  missing or the Mac's server does not answer (a notice on the second failure in
  a row, so a restart during a Rex update stays quiet). It warns, with one notice
  per new problem, when the Mac's Rex Tailscale node is not running, a server
  lets other tailnet members connect, the two machines run different Rex
  versions, or a remote host has not answered for 24 hours (a sleeping laptop is
  normal, so shorter gaps only show on the OK line). A notice also tells you
  when Rex updated itself. Tests: `bash mac/tests/rex-health.test.sh`. Log:
  `~/ai/notes/health/rex-health-<host>.log`; WARN/FAIL lines and stalls appear
  under "Needs you".
- **Setup Map (Mac, hourly).** `mac/scripts/setup-map-build.sh` builds one
  self-contained, interactive page that shows how the AI stack connects: the
  places (machines and cloud services), what runs in each, how they connect,
  and step-by-step journeys that end in "lands in". Its data is the inventory
  `shared/setup-map.yaml` in the private stack-map repo (this public repo holds
  only the generic script and page template). Each run first pulls the clone
  `~/dev/stack-map` (fast-forward only, read-only deploy key, SSH alias
  `github-stackmap-ro`) and names the commit it used in its log line
  (`data=<commit>`). If the pull fails, it builds from the last copy and says
  WARN: a notice comes on the second network failure in a row, or at once if
  the clone has local changes or GitHub's history was rewritten. It then checks the inventory (unique ids,
  known references, every journey lands somewhere), compares it with what the
  machines show (launchd agents, both machines' auto-deploy status files, the
  health logs, `~/obsidian` folders) and flags anything not on the map as
  "unmapped", then swaps the new page in only after checking it, keeping
  `index.prev.html`. A bad inventory leaves the old page live. Output:
  `~/ai/setup-map/site/index.html` and a copy at
  `AI-Vault/10-AI-Stack/setup-map.html`. Notices on FAIL and when the number of
  unmapped things rises. Tests: `bash mac/tests/setup-map-build.test.sh`. Log:
  `~/ai/notes/health/setup-map-<host>.log` (in the daily health report).
  The page reaches the tailnet in two hops: `com.oriel.setup-map-serve` runs
  `mac/scripts/setup-map-serve.py` (installed by auto-deploy to
  `~/ai/sysadmin/setup-map/`) with the macOS system Python. It serves the site
  folder on `127.0.0.1:8787`, this Mac only, and Tailscale Serve forwards `/map`
  to it. The server is Python's `http.server` with one change: a folder asked
  for without its final slash gets a relative redirect (`./system/`), so
  `/map/system` lands on `/map/system/`. The stock server's absolute redirect
  (`/system/`) dropped the `/map` prefix that Tailscale strips on the way in.
  Tests: `bash mac/tests/setup-map-serve.test.sh`. A running server keeps the
  code it started with: after auto-deploy installs a new version, restart it
  with `launchctl kickstart -k gui/$(id -u)/com.oriel.setup-map-serve`.
  The Tailscale app cannot serve a folder itself ("Path serving is not
  supported on macOS"). Each hourly build checks that the page answers there;
  if not, its log line is WARN `page server not answering` and one notice goes
  out per outage. Requests are logged to `~/ai/setup-map/serve.log`.
  The same run then builds the **System Map** (`mac/scripts/system-map-build.sh`),
  the live version of the Nov 7 "AI Workstation Stack — System Map": hand-placed
  map, routing tiers, who-can-see-what, project status, "what changed recently"
  and rules. Its hand-maintained content is `shared/system-map.yaml` in stack-map;
  each run adds status from the health logs (the daily report's rules), a
  comparison with the nightly facts (see below), a timeline of merged pull requests and session summaries, and a count of Setup
  Map parts it does not show yet. It swaps its own page
  (`~/ai/setup-map/site/system/`, tailnet `/map/system/`, vault copy
  `AI-Vault/10-AI-Stack/system-map.html`), so an error in one map never blocks
  the other; its result is the `; system ...` part of the same log line. Tests:
  `bash mac/tests/system-map-build.test.sh`.
  **Differences:** a box can say what it expects (`expect:` lines in the inventory).
  The build compares them with the newest report of each machine, from the branch
  `facts` of the stack-map clone. A mismatch marks the box, and a machine without a
  report for 72 hours is marked as late and not compared. The log line counts both
  (`drift=N stale=N`) and says WARN above 0, so the daily health report lists it. A
  notice comes when the number goes up. Versions are shown, not compared. On a screen
  narrower than 700 pixels, a list of boxes replaces the map.
- **Firewall Map (Mac, hourly, same run as the Setup Map).**
  `mac/scripts/firewall-map-build.py` builds a page that shows who can open a connection to what:
  a picture where you select a network, a table of every path, the doors of each device, the SSH
  keys, the latest changes and the open points. The text is `shared/firewall-map.yaml` in the
  private stack-map repo. Every path between two places must be in it, so that the page has no gaps.
  Each run also tries a list of doors from the Mac (`nc`, and `ssh` without a key or password) and
  compares them with the plan. A door that is not as planned gives WARN and one notice. A device
  that answers on no door counts as silent, not as wrong. The page is on the tailnet only
  (`/map/firewall/`), with no vault copy. The result is the `; firewall ...` part of the Setup Map's
  log line. Tests: `bash mac/tests/firewall-map-build.test.sh`.
- **Notes Map (Mac, hourly, same run as the Setup Map).**
  `mac/scripts/notes-map-build.py` builds a page that shows how the notes travel: which Claude app
  writes them, the notes hub, and every place that gets a copy. You can follow one note step by
  step. The boxes, lines and steps are `shared/notes-map.yaml` in the private stack-map repo. Each
  run only reads. It compares every note of the hub (the Mac's own copy of it) with each folder,
  reads the memory of the nightly Craft check, and reads the last log line of each job. A note that
  is newer than the `late` time of a place is "on the way", not wrong. A place that is behind, a
  job that is late or failed, or a waiting conflict gives WARN and one notice. The page is on the
  tailnet only (`/map/notes/`), with no vault copy, because it shows the names of notes. The result
  is the `; notes ...` part of the Setup Map's log line. Tests:
  `bash mac/tests/notes-map-build.test.sh`.
- **Network Map (Mac, hourly, same run as the Setup Map).**
  `mac/scripts/network-map-build.py` builds a page of the home network: networks, devices,
  Tailscale, DNS and the router's health. It compares two records that are kept apart:
  - **The plan**, `shared/network-map.yaml` in the private stack-map repo: names, where each
    device belongs, what the router must say about itself.
  - **The reading**: the router prints `shared/scripts/router-network-report.sh`, and
    `tailscale status` adds the tailnet.

  The page flags a device on the wrong network, an always-on device that was missed two
  readings in a row, a new device, a slow cable, a failed router check and newer firmware.
  **Privacy:** a device list shows who is home. The reading stays in `~/ai/setup-map/state/network/`
  on the Mac, the page is on the tailnet only (`/map/network/`), there is no vault copy, and the
  health log gets counts only. **Access:** the job's SSH key can run the report and nothing else.
  If the router or Tailscale does not answer, the page uses the last reading, says so, and the log
  line says WARN. A mistake in the plan keeps the old page. Notices: on FAIL, when a router check
  starts to fail, and on the second run in a row without a reading. The result is the
  `; network ...` part of the Setup Map's log line. Before the setup below, it says
  `network off` and does nothing. Tests: `bash mac/tests/network-map-build.test.sh`.

  Setup, by hand, once. A clean install of the router's firmware removes steps 2 and 3, so do them
  again after it. `ROUTER` is the router's address.
  1. On the Mac, make the key: `ssh-keygen -t ed25519 -N '' -C network-report -f ~/.ssh/id_ed25519_network_report`
  2. Copy `shared/scripts/router-network-report.sh` to `/root/` on the router, with mode 700.
  3. Add one line to `/etc/dropbear/authorized_keys` on the router. The part before the key is
     what limits it:
     `command="/root/router-network-report.sh",no-port-forwarding,no-agent-forwarding,no-X11-forwarding,no-pty <public key>`
  4. On the Mac, save the router's host key in `~/.ssh/known_hosts_network_report`, and compare its
     fingerprint with the one that the router shows.
  5. Prove the limit: `ssh -i ~/.ssh/id_ed25519_network_report root@ROUTER id` must print the
     report. If it prints `uid=0`, the key is not limited: remove the line at once.

  Undo: remove the line from `authorized_keys`, and move the key and
  `~/ai/setup-map/state/network/` to `~/ai/_to_delete/`. The job says `network off` again.
- **Mac `_to_delete` cleanup (daily 10:00).** `mac/scripts/clean-to-delete.sh`
  follows Oriel's Mac rule: a notice on day 5 ("deleted in 2 days") and day 6
  ("deleted tomorrow") for each item, deletion from day 7, and never without a
  reminder at least about a day earlier (if the Mac was off, deletion waits a
  day). Each top-level file or folder is one item, and its age is the time it
  arrived (`ctime`, set by `mv`). `--dry-run` reports only. Log:
  `~/ai/notes/health/clean-to-delete-<host>.log`; deletions also go to
  `~/.local/state/clean-to-delete/deleted.log`. Bluefin keeps its 14/21-day schedule.
- **Mac restic backup to pCloud (daily 02:30).** `mac/scripts/restic-backup.sh`
  saves everything tied to the AI work (`mac/backup/include.txt`: the vaults,
  `~/ai`, `~/dev`, Claude Code and Claude Desktop settings, Hermes config,
  `~/.config`, scripts, and credentials such as `~/.ssh` and `~/.gnupg`), without
  reinstallable programs, caches, models or `~/ai/_to_delete`. `~/Documents` and
  `~/Desktop` are not included. restic **encrypts on the Mac** and keeps 7 daily,
  5 weekly and 12 monthly copies in pCloud `Backups/restic-mac`, reached through
  rclone. Sundays: prune plus an integrity check (5% of the data read back).
  The 1st of the month: a **restore test** that restores sample files and compares
  them with the originals. The password lives in the login keychain (service
  `restic-mac-backup`) **and must also be kept in 1Password**: without it nothing
  can be restored. Log: `~/ai/notes/health/restic-backup-<host>.log`; FAIL, WARN or
  no backup for 26 hours appear under "Needs you".
- **Bluefin restic backup to pCloud (daily 03:00).** `bluefin/scripts/restic-backup.sh`
  is the laptop's version of the Mac job: the same tool, the same encryption and the same
  retention, in its own repository, pCloud `Backups/restic-bluefin`. The lists are
  `bluefin/backup/include.txt` and `exclude.txt`. The differences:
  - **Live databases.** SQLite's own backup function copies each database of Hermes, T3 Code,
    Rex and Open WebUI first, and the copy is checked. No app stops. The backup holds the
    copies (`~/.local/state/restic-backup/`) and not the live files.
  - **Due dates.** The laptop can be off on any day, so prune and integrity check run 7 days
    after their last success, and the restore test 30 days after its last success.
  - **Restore test.** It reads sample folders back from pCloud and compares them in memory.
    It leaves no copies of keys on the disk.
  - **Password.** It is in `~/.config/restic/bluefin-password` (mode 600), because the keyring
    is locked when nobody is logged in. **It must also be in 1Password.**

  Log and alerts are the same as on the Mac. Tests: `bash bluefin/tests/restic-backup.test.sh`.
- **Study files to Markdown (Mac, run by hand).** `mac/scripts/to-markdown.sh`
  copies a PDF, Word, PowerPoint, Excel or EPUB file into the study library
  `~/syncshared/study/` (optionally `--topic NAME`) and converts it with
  Microsoft's MarkItDown to `NAME.md` next to it, with a short header (source,
  date, tool version, pages). Claude can then read or search the text instead of
  the whole PDF: no page images, so roughly a third to half fewer tokens per page.
  It never overwrites (an older `.md` becomes `.md.prev`; an unchanged result is
  left alone), and warns when a PDF has under 200 characters of text per page
  (scanned: keep using the PDF). `--dry-run` changes nothing. Needs MarkItDown,
  installed once with `uv tool install 'markitdown[pdf,docx,pptx,xlsx]'`. Log:
  `~/ai/notes/health/to-markdown-<host>.log`; a desktop notice on a failure or a
  scanned PDF.

## Authentication

Lid-aware fingerprint and YubiKey taps for `sudo` and polkit prompts, set up
through a custom authselect profile. Unlike the timers above, this part
changes system PAM files and is applied by hand, not by an installer.

- Lid closed (docked): no fingerprint wait; YubiKey tap or password.
- Lid open: fingerprint works as before.
- Login and lock screens: password (plus fingerprint with the lid open),
  no YubiKey.

Steps, tests and rollbacks: [bluefin/auth/README.md](bluefin/auth/README.md).

### uresourced drop-in: restart after a crash

`uresourced` is part of Fedora, not this repo. Its user service gives apps
that are playing or recording audio a priority boost. Version 0.5.4 (Fedora
44) sometimes segfaults while reading a PipeWire node: five times between
Oct 28 and Nov 8, 2026, with the stack ending in `node_event_info` →
`strtoll`. The stock unit has no `Restart=`, so one crash leaves it stopped
until the next login. The drop-in adds `Restart=on-failure` (10-second
delay). It works around the crash but doesn't fix it.
Check: `systemctl --user show uresourced -p Restart -p NRestarts`.
Crash history: `coredumpctl list uresourced`.

### hermes-gateway drop-in: keep the container online

Hermes runs its command tools and its browser in a rootless Podman container. `pasta` connects
that container to the network, and it runs inside the gateway's own service. When the gateway
stops, systemd kills `pasta` too, but the container keeps running, without a network. The
drop-in stops the container before each start of the gateway. Hermes starts it again when it
needs it, with a new `pasta`. Files in the container's work folders stay.
Check: `podman exec <container> curl -sI https://github.com`, also after a gateway restart.

## Laptop firewall

`bluefin/scripts/laptop-firewall.sh` gives each network its own firewalld zone. Fedora's default zone
leaves ports 1025 to 65535 open on every network.

| Network | Zone | What can connect to the laptop |
|---|---|---|
| Main home network | `home` | SSH, Syncthing, Steam Remote Play and transfers, GSConnect, file sharing, discovery |
| Tailscale | `trusted` | Everything, also T3 Code (since 2026-12-17 only here) |
| Every other network | `public` | Discovery only |

It is not deployed automatically, because it needs root. Install a copy that only root can change:

```
cd ~/dev/workstation-automation
F=bluefin/scripts/laptop-firewall.sh
D=/usr/local/sbin/laptop-firewall
sudo install -o root -g root -m 755 $F $D
```

Put the name of the main Wi-Fi in a file, because this repo is public and must not hold it:

```
sudo vim /etc/laptop-firewall.profiles
```

Type one NetworkManager connection name on each line. `nmcli con show` lists the names.

Then run it:

```
laptop-firewall check
sudo laptop-firewall apply
sudo laptop-firewall keep
```

- `check` changes nothing. Before the first `apply` it shows `FAIL` lines.
- `apply` saves the old state, starts a 10-minute undo timer, changes the zones and tests them.
- `keep` stops the timer. Without it, the old state comes back by itself.
- `sudo laptop-firewall undo` puts the old state back at any later time.

To open one more port at home, for example for a game server, add it to `HOME_PORTS` in the script, then
install it again and run `undo`, `apply` and `keep`. Test the script with
`bluefin/tests/laptop-firewall.test.sh`. The test uses stand-ins and never touches the real firewall.

## Requirements

- Bluefin DX (or another Fedora Atomic desktop) with systemd user sessions.
- **All:** `notify-send` (part of the GNOME desktop) for notifications.
- **bluefin-health:**
  - Claude Code at `~/.local/bin/claude`, signed in.
  - Homebrew at `/home/linuxbrew/.linuxbrew/bin/brew`.
  - Already on Bluefin: `rpm-ostree`, `flatpak`, `fwupdmgr`, `tailscale`,
    `upower`, `tuned-adm`.
  - Optional: `sensors` (lm_sensors) for temperatures; the section says
    "not installed" without it.
- **brew-upgrade:** Homebrew at `/home/linuxbrew/.linuxbrew/bin/brew`.
- **clean-to-delete:** nothing extra.
- **briefs:** Claude Code at `~/.local/bin/claude`, signed in; `git`.

User timers run only while the user's systemd instance is running (that is,
while logged in), unless lingering is on (`loginctl enable-linger $USER`).

## Install

```bash
# Scripts (install -D creates the target folders)
install -Dm755 bluefin/scripts/health-check.sh    ~/ai/sysadmin/health/health-check.sh
install -Dm755 bluefin/scripts/hermes-phone-check.sh ~/ai/sysadmin/health/hermes-phone-check.sh
install -Dm755 bluefin/scripts/clean-to-delete.sh ~/bin/clean-to-delete.sh
install -Dm755 bluefin/scripts/brief.sh           ~/ai/sysadmin/briefs/brief.sh
install -Dm755 bluefin/scripts/obsidian-mirror.sh      ~/ai/sysadmin/obsidian/obsidian-mirror.sh
install -Dm755 bluefin/scripts/obsidian-vault-check.sh ~/ai/sysadmin/obsidian/obsidian-vault-check.sh
install -Dm755 shared/scripts/publish-notes.sh         ~/ai/sysadmin/publish-notes.sh
install -Dm755 bluefin/scripts/claude-desktop-appimage.sh ~/ai/sysadmin/claude-desktop/claude-desktop-appimage.sh
install -Dm755 shared/scripts/auto-deploy.sh           ~/ai/sysadmin/auto-deploy/auto-deploy.sh
install -Dm755 -t ~/ai/sysadmin/notes-sync shared/scripts/notes-sync.py shared/scripts/notes-setup.sh   # then "Notes hub" above
install -Dm755 shared/scripts/stack-facts.sh           ~/ai/sysadmin/stack-facts/stack-facts.sh
install -Dm755 bluefin/scripts/restic-backup.sh        ~/ai/sysadmin/backup/restic-backup.sh
install -Dm755 bluefin/scripts/model-watch.py          ~/ai/sysadmin/model-watch/model-watch.py
install -Dm644 -t ~/ai/sysadmin/backup bluefin/backup/include.txt bluefin/backup/exclude.txt
# restic backup, first time only (before its timer is enabled; needs the rclone remote "pcloud"):
~/ai/sysadmin/backup/restic-backup.sh init             # then copy the password into 1Password
# auto-deploy's own pull-only clone (public repo, no login), so ~/dev branches never affect deploys
git clone https://github.com/orielfrancis/workstation-automation.git ~/.local/share/auto-deploy/workstation-automation

# Units
install -Dm644 -t ~/.config/systemd/user bluefin/systemd/*.service bluefin/systemd/*.timer
install -Dm644 -t ~/.config/systemd/user/uresourced.service.d bluefin/systemd/uresourced.service.d/restart.conf
install -Dm644 -t ~/.config/systemd/user/hermes-gateway.service.d bluefin/systemd/hermes-gateway.service.d/container-network.conf
systemctl --user daemon-reload
systemctl --user enable --now brew-update.timer bluefin-health.timer brew-upgrade.timer clean-to-delete.timer brief-weekly.timer brief-monthly.timer obsidian-mirror.timer auto-deploy.timer claude-desktop-autoupdate.timer stack-facts.timer restic-backup.timer model-watch.timer
# The older notify-only Claude Desktop check is replaced by claude-desktop-autoupdate.timer:
systemctl --user disable --now claude-desktop-update-check.timer

# Check
systemctl --user list-timers brew-update.timer bluefin-health.timer brew-upgrade.timer clean-to-delete.timer brief-weekly.timer brief-monthly.timer obsidian-mirror.timer auto-deploy.timer claude-desktop-autoupdate.timer stack-facts.timer restic-backup.timer model-watch.timer
~/ai/sysadmin/auto-deploy/auto-deploy.sh ~/.local/share/auto-deploy/workstation-automation bluefin/deploy/manifest.txt --dry-run

# Mac Mini (run on the Mac, from its clone of this repo)
# First time only: clone it. The repo is public, so no GitHub login is needed,
# and this also works from the XPS over `ssh mac '...'`.
git clone https://github.com/orielfrancis/workstation-automation.git ~/dev/workstation-automation
# Every deploy: update the clone first (pull only; edits are made on the XPS through PRs).
git -C ~/dev/workstation-automation pull --ff-only
cd ~/dev/workstation-automation
install -m755 shared/scripts/publish-notes.sh ~/ai/sysadmin/publish-notes.sh
# Check: the deployed copy matches the repo (prints "same")
cmp -s shared/scripts/publish-notes.sh ~/ai/sysadmin/publish-notes.sh && echo same
# Hourly auto-deploy on the Mac (after this, merged Mac scripts deploy themselves)
install -m755 -d ~/ai/sysadmin/auto-deploy
install -m755 shared/scripts/auto-deploy.sh ~/ai/sysadmin/auto-deploy/auto-deploy.sh
install -m644 mac/launchd/com.oriel.workstation-automation-deploy.plist ~/Library/LaunchAgents/
launchctl bootstrap gui/$(id -u) ~/Library/LaunchAgents/com.oriel.workstation-automation-deploy.plist
# Undo: launchctl bootout gui/$(id -u)/com.oriel.workstation-automation-deploy, then move the plist to ~/ai/_to_delete/
# LLM Wiki git backup (after llm-wiki-move.sh move and a private GitHub repo exist)
~/ai/sysadmin/llm-wiki/llm-wiki-backup.sh --init https://github.com/OWNER/llm-wiki.git
install -m644 mac/launchd/com.oriel.llm-wiki-backup.plist ~/Library/LaunchAgents/
launchctl bootstrap gui/$(id -u) ~/Library/LaunchAgents/com.oriel.llm-wiki-backup.plist
# Undo: launchctl bootout gui/$(id -u)/com.oriel.llm-wiki-backup (the wiki's .git folder can stay; it is harmless)
# wintermute-lab vault pull (after the read-only deploy key, SSH alias and clone exist)
install -m644 mac/launchd/com.oriel.wintermute-vault-pull.plist ~/Library/LaunchAgents/
launchctl bootstrap gui/$(id -u) ~/Library/LaunchAgents/com.oriel.wintermute-vault-pull.plist
# Undo: launchctl bootout gui/$(id -u)/com.oriel.wintermute-vault-pull, then move the plist to ~/ai/_to_delete/
# Rex health check (after the Rex app is installed and auto-deploy has put the script in place)
install -m644 mac/launchd/com.oriel.rex-health.plist ~/Library/LaunchAgents/
launchctl bootstrap gui/$(id -u) ~/Library/LaunchAgents/com.oriel.rex-health.plist
# Undo: launchctl bootout gui/$(id -u)/com.oriel.rex-health, then move the plist to ~/ai/_to_delete/
# Stack facts (after its key and clone exist, see "Stack facts" above)
install -m644 mac/launchd/com.oriel.stack-facts.plist ~/Library/LaunchAgents/
launchctl bootstrap gui/$(id -u) ~/Library/LaunchAgents/com.oriel.stack-facts.plist
# Undo: launchctl bootout gui/$(id -u)/com.oriel.stack-facts, then move the plist to ~/ai/_to_delete/
# Notes hub (auto-deploy installs the scripts; notes-setup.sh makes the key and installs the job)
bash ~/ai/sysadmin/notes-sync/notes-setup.sh --prepare
bash ~/ai/sysadmin/notes-sync/notes-setup.sh --start
# Undo: bash ~/ai/sysadmin/notes-sync/notes-setup.sh --undo
# Setup Map (after ~/dev/stack-map is cloned with its read-only deploy key; needs: brew install yq jq)
install -m644 mac/launchd/com.oriel.setup-map-build.plist ~/Library/LaunchAgents/
launchctl bootstrap gui/$(id -u) ~/Library/LaunchAgents/com.oriel.setup-map-build.plist
# Undo: launchctl bootout gui/$(id -u)/com.oriel.setup-map-build, then move the plist to ~/ai/_to_delete/
# Setup Map page server (port 8787, this Mac only), then forward /map on the tailnet to it.
# Install the plist after auto-deploy has put ~/ai/sysadmin/setup-map/setup-map-serve.py in place.
# To replace a running copy, launchctl bootout gui/$(id -u)/com.oriel.setup-map-serve first.
install -m644 mac/launchd/com.oriel.setup-map-serve.plist ~/Library/LaunchAgents/
launchctl bootstrap gui/$(id -u) ~/Library/LaunchAgents/com.oriel.setup-map-serve.plist
tailscale serve --bg --set-path /map http://127.0.0.1:8787
# Undo: tailscale serve --https=443 --set-path /map off
# Undo: launchctl bootout gui/$(id -u)/com.oriel.setup-map-serve, then move the plist to ~/ai/_to_delete/
# Restic backup: tools, pCloud sign-in (browser), password (copy it into 1Password), then the daily job
brew install restic rclone
rclone config create pcloud pcloud
~/ai/sysadmin/backup/restic-backup.sh init
install -m644 mac/launchd/com.oriel.restic-backup.plist ~/Library/LaunchAgents/
launchctl bootstrap gui/$(id -u) ~/Library/LaunchAgents/com.oriel.restic-backup.plist
# Undo: launchctl bootout gui/$(id -u)/com.oriel.restic-backup (the backup in pCloud stays)
# _to_delete cleanup (preview first with --dry-run)
~/ai/sysadmin/clean-to-delete/clean-to-delete.sh --dry-run
install -m644 mac/launchd/com.oriel.clean-to-delete.plist ~/Library/LaunchAgents/
launchctl bootstrap gui/$(id -u) ~/Library/LaunchAgents/com.oriel.clean-to-delete.plist
# Undo: launchctl bootout gui/$(id -u)/com.oriel.clean-to-delete
# Nightly health report (after auto-deploy has installed the script; look first with --dry-run)
~/ai/sysadmin/health/mac-health-check.sh --dry-run
install -m644 mac/launchd/com.oriel.mac-health.plist ~/Library/LaunchAgents/
launchctl bootstrap gui/$(id -u) ~/Library/LaunchAgents/com.oriel.mac-health.plist
# Undo: launchctl bootout gui/$(id -u)/com.oriel.mac-health, then move the plist to ~/ai/_to_delete/
# Study files to Markdown: the tool once (auto-deploy installs to-markdown.sh)
uv tool install 'markitdown[pdf,docx,pptx,xlsx]'
~/ai/sysadmin/markitdown/to-markdown.sh --dry-run ~/Downloads/paper.pdf
# Undo: uv tool uninstall markitdown; move ~/ai/sysadmin/markitdown to ~/ai/_to_delete/

# System-level (needs sudo): turn off uupd's brew module. Back up the current file first.
sudo cp -a /etc/uupd/config.json /etc/uupd/config.json.bak-$(date +%F)
sudo cp bluefin/uupd/config.json /etc/uupd/config.json   # plain cp keeps the file's owner and SELinux label
uupd config-dump | grep -A2 '"brew"'                     # expect "disable": true
# Undo: sudo cp /etc/uupd/config.json.bak-<date> /etc/uupd/config.json
```

To install just one automation, copy its script (if any) and its two unit
files, then enable only that timer.

## Uninstall

```bash
systemctl --user disable --now brew-update.timer bluefin-health.timer brew-upgrade.timer clean-to-delete.timer brief-weekly.timer brief-monthly.timer obsidian-mirror.timer auto-deploy.timer claude-desktop-autoupdate.timer stack-facts.timer restic-backup.timer model-watch.timer

# Move the files to the holding folder instead of deleting them
mkdir -p ~/ai/_to_delete
mv ~/.config/systemd/user/{brew-update,bluefin-health,brew-upgrade,clean-to-delete,obsidian-mirror}.{service,timer} ~/ai/_to_delete/
mv ~/ai/sysadmin/obsidian/obsidian-mirror.sh ~/ai/sysadmin/obsidian/obsidian-vault-check.sh ~/ai/sysadmin/publish-notes.sh ~/ai/_to_delete/
mv ~/.config/systemd/user/brief@.service ~/.config/systemd/user/brief-{weekly,monthly}.timer ~/ai/_to_delete/
mv ~/ai/sysadmin/health/health-check.sh ~/bin/clean-to-delete.sh ~/ai/sysadmin/briefs/brief.sh ~/ai/_to_delete/
mv ~/ai/sysadmin/health/hermes-phone-check.sh ~/ai/_to_delete/
mv ~/.config/systemd/user/uresourced.service.d ~/ai/_to_delete/uresourced.service.d-$(date +%F)
mv ~/.config/systemd/user/hermes-gateway.service.d ~/ai/_to_delete/hermes-gateway.service.d-$(date +%F)
mv ~/.config/systemd/user/{auto-deploy,claude-desktop-autoupdate}.{service,timer} ~/ai/_to_delete/
mv ~/.config/systemd/user/restic-backup.{service,timer} ~/ai/sysadmin/backup ~/ai/_to_delete/   # the backups in pCloud stay
mv ~/ai/sysadmin/auto-deploy ~/ai/sysadmin/claude-desktop ~/ai/_to_delete/
systemctl --user daemon-reload
```

Reports in `~/ai/notes/health/`, briefs in `~/ai/notes/briefs/`, raw data in `~/ai/sysadmin/health/raw/` and
the state in `~/.local/state/clean-to-delete/` are left in place.

**If you uninstall `clean-to-delete`, nothing empties `~/ai/_to_delete`
anymore**, including the files just moved there.

## Development

`.devcontainer/` holds a dev container for editing and linting this repo.
It is for **authoring and linting only**: the scripts and units target the
Bluefin host, so don't run them, `systemctl`, `brew` or `flatpak` inside it.

What the container provides:

- **Base image** `mcr.microsoft.com/devcontainers/base:ubuntu-24.04`, pinned
  to the Ubuntu 24.04 tag so it can't move to a new release without notice.
- **ShellCheck** v0.11.0, pinned from the upstream GitHub release and checked
  against a SHA256 hash per architecture (amd64 and arm64). CI builds this
  same container and runs ShellCheck inside it.
- **Claude Code**, installed with Anthropic's native installer as the
  non-root `vscode` user, so the binary in `~/.local/bin` is user-owned and
  auto-update works.
- **VS Code extensions:** ShellCheck (`timonwong.shellcheck`) and Claude Code
  (`anthropic.claude-code`).
- **A named volume** mounted at `/home/vscode/.claude` that keeps the Claude
  Code login and settings across container rebuilds.

Requirements: Docker and the VS Code Dev Containers extension
(`ms-vscode-remote.remote-containers`). On Bluefin DX, run `ujust dx-groups`
first so your user is in the `docker` group.

Open it: in VS Code, run **Dev Containers: Reopen in Container** from the
Command Palette. After each build the container runs `shellcheck --version`
and `claude --version` to confirm both tools work.

Lint before proposing a script change:

```bash
shellcheck -S warning bluefin/scripts/*.sh mac/scripts/*.sh shared/scripts/*.sh
```

Commit, sign and push from the host, not the container: the GPG key isn't
available inside it.

## License

MIT. See [LICENSE](LICENSE).
