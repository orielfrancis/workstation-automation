#!/usr/bin/env python3
"""notes-sync.py - keep this machine's notes and the private GitHub repo "ai-notes" equal.

GitHub (the hub) is the source of truth. Each machine keeps full local copies. Every run:
  1. Get the newest version of the hub.
  2. Put right the notes whose local copies differ (publish-notes.sh decides which is newer).
  3. Compare each note with the hub and with the version of the last sync:
       changed here only      -> upload it
       changed in the hub     -> write it to the local places
       changed in both        -> join the edits; if the same lines changed, the hub version stays
                                 and the local version is saved in the hub folder conflicts/
       an old copy came back  -> replace it, never upload it; if it was edited, join only the edit
  4. Scan what will be uploaded for secrets. A note with a possible secret stays on this machine.
  5. Upload, then write the local places with publish-notes.sh, which saves each replaced version.

It never deletes a note. A note that is missing here is written again from the hub. A note that was
removed from the hub stays here and is not uploaded again.

Usage:   notes-sync.py              one run (launchd com.oriel.notes-sync, notes-sync.timer)
         notes-sync.py --dry-run    show what a run would do; no upload, no note is changed
         notes-sync.py --allow-many permit a run that changes more than 60 notes
Install: ~/ai/sysadmin/notes-sync/notes-sync.py (deployed by auto-deploy)
Setup:   notes-setup.sh (key, hub copy, job). Undo: notes-setup.sh --undo
Places:  ~/.local/share/notes-hub/sync.git   the job's own copy of the hub (no sync tool touches it)
         ~/.local/state/notes-sync/          the version of each note at the last sync
Log:     ~/ai/notes/health/notes-sync-<host>.log: a line when something happened, else one an hour
           OK ... | WARN ... (a note waits for a decision) | FAIL ... (the run stopped)
Alerts:  a desktop notice for a new WARN, and for the second FAIL in a row.
Test overrides: NS_NOTES NS_HUB NS_STATE NS_LOG NS_HOST NS_NOTIFY NS_PUBLISH NS_GITLEAKS NS_RETRY_WAIT
Tests:   bash shared/tests/notes-sync.test.sh
Exit:    0 on OK and WARN, 1 on FAIL, 3 when another run was busy for more than 90 seconds.
Python 3.9 (the macOS system Python), standard library only.
"""
import fcntl
import fnmatch
import hashlib
import json
import os
import re
import socket
import subprocess
import sys
import tempfile
import time
from collections import Counter
from pathlib import Path

HOME = Path.home()
ENV = os.environ
ENV["PATH"] = "/opt/homebrew/bin:/home/linuxbrew/.linuxbrew/bin:/usr/local/bin:/usr/bin:/bin:/usr/sbin:/sbin"
ENV.update(GIT_TERMINAL_PROMPT="0", LC_ALL="C", NOTES_SYNC_RUNNING="1")

HOST = re.sub(r"[^A-Za-z0-9._-]", "_", ENV.get("NS_HOST") or socket.gethostname().split(".")[0])
NOTES = Path(ENV.get("NS_NOTES") or HOME / "ai/notes")
HUB = Path(ENV.get("NS_HUB") or HOME / ".local/share/notes-hub/sync.git")
STATE_DIR = Path(ENV.get("NS_STATE") or HOME / ".local/state/notes-sync")
LOG = Path(ENV.get("NS_LOG") or HOME / f"ai/notes/health/notes-sync-{HOST}.log")
PUBLISH = ENV.get("NS_PUBLISH") or str(HOME / "ai/sysadmin/publish-notes.sh")
GITLEAKS = ENV.get("NS_GITLEAKS") or "gitleaks"
REF = "refs/remotes/origin/main"
MAX_CHANGES = 60
MAX_SIZE = 5 * 1024 * 1024
OLD_COPY_TIME = 24 * 3600
WAIT_BEFORE_NOTICE = 30 * 60      # a copy that is still on its way gets this long before a notice

DRY = "--dry-run" in sys.argv
ALLOW_MANY = "--allow-many" in sys.argv


class Stop(Exception):
    """A reason to end the run."""


# ---------- log and notices ----------
def now_text():
    return time.strftime("%Y-%m-%dT%H:%M:%S%z")


def last_result():
    """OK, WARN or FAIL from the last log line."""
    try:
        return (LOG.read_text(encoding="utf-8").splitlines()[-1].split(" ") + ["", ""])[1]
    except (OSError, IndexError):
        return ""


def log(text, quiet=False):
    """Write one line. A quiet line (nothing happened) is written only once an hour."""
    if DRY:
        print(text)
        return
    if quiet and last_result() == text.split(" ")[0] and time.time() - LOG.stat().st_mtime < 3540:
        return
    LOG.parent.mkdir(parents=True, exist_ok=True)
    with LOG.open("a", encoding="utf-8") as f:
        f.write(f"{now_text()} {text}\n")


def notify(title, text):
    if DRY:
        return
    if ENV.get("NS_NOTIFY"):
        cmd = [ENV["NS_NOTIFY"], title, text]
    elif sys.platform == "darwin":
        cmd = ["osascript", "-e", "on run argv", "-e",
               "display notification (item 2 of argv) with title (item 1 of argv)", "-e", "end run", title, text]
    else:
        cmd = ["notify-send", "-u", "critical", "-a", "Notes sync", title, text]
    try:
        subprocess.run(cmd, stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL, timeout=20, check=False)
    except (OSError, subprocess.TimeoutExpired):
        pass


# ---------- git ----------
def git_run(*args, data=None, env=None):
    return subprocess.run(["git", "--git-dir", str(HUB), "-c", "http.lowSpeedLimit=1000",
                           "-c", "http.lowSpeedTime=60", *args], input=data, stdout=subprocess.PIPE,
                          stderr=subprocess.PIPE, env={**ENV, **(env or {})}, timeout=180, check=False)


def problem(result):
    """The one line of git's answer that says what went wrong."""
    text = result.stderr.decode(errors="replace")
    rows = [x.strip() for x in text.splitlines() if re.search(r"fatal:|error:|ERROR:|rejected|ssh:", x)]
    return (rows + [text.strip()])[0][:160]


def git(*args, data=None, env=None):
    """Run git on the job's own copy of the hub; return its output as bytes."""
    r = git_run(*args, data=data, env=env)
    if r.returncode != 0:
        raise Stop(f"git {args[0]}: {problem(r)}")
    return r.stdout


def blob_of(data):
    """The id that git gives to this content."""
    return hashlib.sha1(b"blob %d\0" % len(data) + data).hexdigest()


def content(blob):
    return git("cat-file", "blob", blob)


def store(data):
    return git("hash-object", "-w", "--stdin", data=data).decode().strip()


def fetch():
    spec = f"+refs/heads/main:{REF}"
    if git_run("fetch", "-q", "origin", spec).returncode != 0:
        time.sleep(float(ENV.get("NS_RETRY_WAIT") or 15))
        git("fetch", "-q", "origin", spec)
    return git("rev-parse", REF).decode().strip()


def hub_files(commit):
    """{path: (mode, blob)} for every plain file in the hub."""
    out = {}
    for row in git("ls-tree", "-r", "-z", commit).split(b"\0"):
        if row:
            meta, path = row.split(b"\t", 1)
            mode, _, blob = meta.decode().split()
            if mode in ("100644", "100755"):
                out[path.decode("utf-8", "surrogateescape")] = (mode, blob)
    return out


def history(commit, path):
    """The changes of one note in the hub, newest first: (time, commit title, blob before, blob after)."""
    out, when, title = [], 0, ""
    raw = git("log", "--format=%x00%ct %s", "--raw", "--no-abbrev", "--no-renames", commit, "--", f"notes/{path}")
    for row in raw.decode(errors="replace").splitlines():
        if row.startswith("\0"):
            when, title = row[1:].split(" ", 1)
        elif row.startswith(":"):
            out.append((int(when), title, *row.split()[2:4]))
    return out


def changed_at(commit, path):
    return int(git("log", "-1", "--format=%ct", commit, "--", f"notes/{path}").decode().strip() or 0)


# ---------- local notes ----------
def excluded(path, patterns):
    """The part of the rsync pattern rules that hub-excludes.txt uses: NAME, NAME/ and wildcards."""
    parts = path.split("/")
    return any(fnmatch.fnmatchcase(part, p.rstrip("/"))
               for p in patterns for part in (parts[:-1] if p.endswith("/") else parts))


def local_files(patterns):
    out = {}
    for folder, dirs, names in os.walk(NOTES):
        rel = os.path.relpath(folder, NOTES)
        rel = "" if rel == "." else rel + "/"
        dirs[:] = [d for d in dirs if not excluded(f"{rel}{d}/x", patterns)]
        for n in names:
            p = Path(folder, n)
            if not excluded(rel + n, patterns) and p.is_file() and not p.is_symlink() and not re.search(r"[\t\n]", n):
                out[rel + n] = p
    return out


def local_blob(path):
    p = NOTES / path
    return blob_of(p.read_bytes()) if p.is_file() else None


def mode_of(p):
    return "100755" if os.access(p, os.X_OK) else "100644"


# ---------- publish-notes.sh ----------
def publish(*args):
    r = subprocess.run(["/bin/bash", PUBLISH, *args], stdout=subprocess.PIPE, stderr=subprocess.STDOUT,
                       timeout=300, check=False)
    return r.returncode, r.stdout.decode(errors="replace")


def checksum(data):
    return hashlib.sha256(data).hexdigest()


def ledger(name):
    """What publish-notes.sh knows: {"current": [...], "tip": [...], "known": [...]}, each a list of words."""
    out = {"current": [], "tip": [], "known": []}
    for row in publish("--versions", name)[1].splitlines():
        words = row.split()
        if words and words[0] in out:
            out[words[0]] += words[1:]
    return out


def remember_written(name):
    """Note the ledger line that this job caused, so that it is not taken for a restore by a person."""
    save("written.json", {**load("written.json"), name: ledger(name)["current"]})


def restored_on_purpose(path, data, hub_time):
    """True if somebody used publish-notes.sh --force on this machine, after the hub's last change, to
    make exactly this version current. What this job itself wrote does not count."""
    current = [] if "/" in path else ledger(path)["current"]
    return (len(current) == 3 and current[0] == checksum(data) and int(current[1]) > hub_time
            and current[2] == HOST and current != load("written.json").get(path))


def settle_places(waiting):
    """Notes whose local places differ. publish-notes.sh brings them to the newest version. Where it
    finds edits made apart, return all of them, {path: [data, ...]}, to be joined one by one."""
    code, out = publish("--check")
    if code not in (0, 3):
        raise Stop("publish-notes.sh --check failed")
    apart = {}
    for row in out.splitlines():
        name = row[len("DIFFERENT"):].strip()
        if not row.startswith("DIFFERENT") or not (NOTES / name).is_file():
            continue
        if DRY:
            waiting[name] = "the copies on this machine differ; a real run settles them first"
        elif publish(str(NOTES / name))[0] == 0:
            remember_written(name)
        else:
            places = re.findall(r"^  ok +(/.*)$", publish("--where")[1], re.M)
            versions = [p.read_bytes() for p in (Path(x, name) for x in places) if p.is_file()]
            known = ledger(name)
            replaced = set(known["known"]) - set(known["tip"])
            apart[name] = [x for x in dict.fromkeys(versions) if checksum(x) not in replaced]
    return apart


# ---------- decide ----------
def merge(mine, base, theirs):
    """Join two edits line by line. None if the same lines changed, or if it is not possible."""
    other = content(theirs)
    if base is None or b"\0" in mine or b"\0" in other or git_run("cat-file", "-e", base).returncode != 0:
        return None
    with tempfile.TemporaryDirectory() as t:
        names = [Path(t, n) for n in ("here", "before", "hub")]
        for p, data in zip(names, (mine, content(base), other)):
            p.write_bytes(data)
        r = subprocess.run(["git", "merge-file", "-p", *map(str, names)], stdout=subprocess.PIPE,
                           stderr=subprocess.DEVNULL, check=False)
    return r.stdout if r.returncode == 0 else None


def join_on_old_copy(data, last, theirs, changes):
    """The joined text if this local edit was made on an old copy; None if it is a normal edit.

    pCloud or Syncthing can bring an old copy back, and somebody can edit it before the next run. An
    upload would then take away newer text that another machine or the web wrote. Signs of this: the
    local text is more like a version from before such a change, and the edit and that change are in
    different places. (In the same place, somebody has simply rewritten the newer text.) Taking back
    text that this machine wrote itself is a normal edit too."""
    mine = Counter(data.splitlines())

    def distance(blob):
        other = Counter(content(blob).splitlines())
        return sum(((mine - other) + (other - mine)).values())

    best, start, by_others = min(distance(x) for x in (last, theirs)), None, False
    for when, title, before, _ in changes:
        if time.time() - when > OLD_COPY_TIME or not before.strip("0"):
            break
        by_others = by_others or not title.endswith(f" from {HOST}")
        d = distance(before)
        if d < best:
            best, start = d, before if by_others else None
    return merge(data, start, theirs) if start else None


class Plan:
    """What one run will do."""

    def __init__(self):
        self.upload = {}      # path: (mode, data)   goes to the hub
        self.write = {}       # path: blob           goes to the local places
        self.conflict = {}    # path: [(mode, data)] local versions that are saved in conflicts/
        self.rejoined = []    # edits on an old copy, joined with the newer text
        self.same = {}        # path: blob
        self.before = {}      # path: blob or None   what was here when the plan was made
        self.only_here = 0    # removed from the hub on purpose, still on this machine


def make_plan(commit, base, waiting, apart):
    everything = hub_files(commit)
    if "hub-excludes.txt" not in everything:
        raise Stop("hub-excludes.txt is missing in the hub; nothing was synced")
    rows = content(everything["hub-excludes.txt"][1]).decode().splitlines()
    patterns = [x.strip() for x in rows if x.strip() and not x.startswith("#")]
    hub = {p[6:]: v[1] for p, v in everything.items() if p.startswith("notes/") and not excluded(p[6:], patterns)}
    local = local_files(patterns)
    for count, where in ((len(local), NOTES), (len(hub), "the hub")):
        if count < len(base) / 2:
            raise Stop(f"only {count} of {len(base)} notes are in {where}; nothing was synced")

    plan = Plan()
    for path in sorted(set(local) | set(hub)):
        if path in waiting:
            continue
        theirs, last = hub.get(path), base.get(path)
        if path not in local:
            plan.before[path], plan.write[path] = None, theirs
            continue
        p = local[path]
        if p.stat().st_size > MAX_SIZE:
            waiting[path] = "it is larger than 5 MB"
            continue
        data = p.read_bytes()
        mine = plan.before[path] = blob_of(data)
        if path not in apart and mine == theirs:
            plan.same[path] = mine
        elif path not in apart and theirs is None and mine == last:
            plan.only_here += 1                       # removed from the hub on purpose
        elif path not in apart and mine == last:
            plan.write[path] = theirs
        else:
            combine(plan, commit, path, apart.get(path, [data]), last, theirs, mode_of(p), waiting, bool(base))
    return everything, plan


def combine(plan, commit, path, versions, last, theirs, mode, waiting, synced_before):
    """Join the local versions of one note (nearly always one) with the version in the hub."""
    changes = history(commit, path) if theirs else []
    in_history = {x for c in changes for x in c[2:]}
    result, spare = theirs, []
    for data in versions:
        blob = blob_of(data)
        if blob == result:
            continue
        if not data.strip() and theirs:
            waiting[path] = "it is empty on this machine"
            return
        if blob in in_history:
            # An old copy that a sync tool brought back, or one that --force brought back on purpose.
            if restored_on_purpose(path, data, changes[0][0]):
                result = blob
            continue
        if result is None:
            result = store(data)
            continue
        if not synced_before:
            # The first sync has no last version to compare with: never guess.
            waiting[path] = "this machine and the hub have different versions, and this is the first sync"
            return
        joined = join_on_old_copy(data, last, result, changes) if last else None
        if joined is not None:
            plan.rejoined.append(path)
        else:
            joined = data if last == result else merge(data, last, result)
        if joined is None:
            spare.append((mode, data))
        else:
            result = store(joined)
    if spare:
        plan.conflict[path] = spare
    if result != theirs:
        plan.upload[path] = (mode, content(result))
    if result == theirs or len(versions) > 1 or result != plan.before[path]:
        plan.write[path] = result


def with_secrets(files):
    """The paths whose content looks like it has a secret. Nothing is uploaded if the scan cannot run."""
    with tempfile.TemporaryDirectory() as t:
        root, report, paths = Path(t, "scan"), Path(t, "report.json"), list(files)
        for i, path in enumerate(paths):
            p = root / str(i) / Path(path).name
            p.parent.mkdir(parents=True)
            p.write_bytes(files[path][1])
        try:
            r = subprocess.run([GITLEAKS, "dir", str(root), "--no-banner", "--redact=100", "--exit-code", "9",
                                "--report-format", "json", "--report-path", str(report)],
                               cwd=t, stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL, timeout=120, check=False)
        except (OSError, subprocess.TimeoutExpired) as e:
            raise Stop("the secret scan could not run (brew install gitleaks); nothing was uploaded") from e
        if r.returncode == 0:
            return set()
        if r.returncode != 9:
            raise Stop("the secret scan failed; nothing was uploaded")
        top = os.path.realpath(root)
        return {paths[int(os.path.relpath(os.path.realpath(x["File"]), top).split(os.sep)[0])]
                for x in json.loads(report.read_text())}


# ---------- upload ----------
def make_index(files):
    """INDEX.md, the same text as tools/make-index.py in the hub makes. It is kept here too, so that
    this machine never runs code that it downloaded from the hub."""
    def entry(path, always):
        name, title = path.split("/")[-1], ""
        if name.endswith(".md") and path.count("/") == 1:
            for row in content(files[path][1]).decode("utf-8", "replace").splitlines():
                if row.startswith("# "):
                    title = row[2:].strip().replace("|", "\\|")
                    break
        show = title and (always or title != name[:-3])
        return f"- [{name}]({path.replace(' ', '%20')})" + (f": {title}" if show else "")

    dated, live, other = [], [], []
    for path in sorted((p for p in files if p.startswith("notes/")), key=lambda p: p.split("/")):
        name = path.split("/")[-1]
        if not name.endswith(".md") or path.count("/") != 1:
            other.append(path)
        else:
            (dated if re.match(r"\d{4}-\d\d-\d\d-", name) else live).append(path)
    out = ["# Index", "", f"{len(dated) + len(live)} notes. Made by `tools/make-index.py`. Do not edit by hand.", "",
           "## Dated notes, newest first", ""]
    month = ""
    for path in sorted(dated, reverse=True):
        if path[6:13] != month:
            month = path[6:13]
            out += ["", f"### {month}", ""]
        out.append(entry(path, False))
    out += ["", "## Notes without a date", ""] + [entry(p, True) for p in live]
    out += ["", "## Other files", ""] + [entry(p, False) for p in other]
    return ("\n".join(out) + "\n").encode("utf-8", "surrogateescape")


def push(commit, everything, files, message):
    """One commit on top of the hub, uploaded. Returns it, or None if somebody else was first."""
    tree = dict(everything)
    for path, (mode, data) in files.items():
        tree[path] = (mode, store(data))
    tree["INDEX.md"] = ("100644", store(make_index(tree)))
    with tempfile.TemporaryDirectory() as t:
        env = {"GIT_INDEX_FILE": str(Path(t, "index"))}
        git("read-tree", commit, env=env)
        rows = [f"{m} {b}\t{p}".encode("utf-8", "surrogateescape") for p, (m, b) in tree.items()
                if everything.get(p) != (m, b)]
        git("update-index", "-z", "--index-info", data=b"".join(x + b"\0" for x in rows), env=env)
        tree_id = git("write-tree", env=env).decode().strip()
    new = git("commit-tree", tree_id, "-p", commit, "-m", message).decode().strip()
    r = git_run("push", "-q", "origin", f"{new}:refs/heads/main")
    if r.returncode == 0:
        git("update-ref", REF, new)
        return new
    if re.search(rb"\[rejected\]|fetch first|non-fast-forward|cannot lock ref", r.stderr):
        return None
    raise Stop(f"git push: {problem(r)}")


# ---------- write the local places ----------
def write_local(path, mode, blob, expected, when):
    """Write one note from the hub. Returns False if somebody changed it here in the meantime."""
    if local_blob(path) != expected:
        return False
    target = NOTES / path
    with tempfile.TemporaryDirectory() as t:
        new = Path(t, target.name)
        new.write_bytes(content(blob))
        new.chmod(0o755 if mode == "100755" else 0o644)
        os.utime(new, (when, when))
        if "/" not in path and not path.startswith("."):
            # The edits are already joined, so this version is right for every place.
            # publish-notes.sh saves each version that it replaces.
            code, out = publish("--force", str(new))
            if local_blob(path) != blob:              # (exit code 1 can also mean: no Obsidian here)
                raise Stop(f"could not write {path} ({code}): {out.strip()[-160:]}")
            remember_written(path)
            return True
        if target.is_file():                          # files in subfolders are only in ~/ai/notes
            kept = STATE_DIR / "replaced" / f"{path}.{time.strftime('%Y%m%d-%H%M%S')}"
            kept.parent.mkdir(parents=True, exist_ok=True)
            kept.write_bytes(target.read_bytes())
        target.parent.mkdir(parents=True, exist_ok=True)
        target.write_bytes(new.read_bytes())
        target.chmod(new.stat().st_mode & 0o777)
        os.utime(target, (when, when))
    return True


# ---------- one run ----------
def load(name):
    try:
        return json.loads((STATE_DIR / name).read_text())
    except (OSError, ValueError):
        return {}


def save(name, value):
    if not DRY:
        tmp = STATE_DIR / (name + ".tmp")
        tmp.write_text(json.dumps(value, indent=0, sort_keys=True))
        os.replace(tmp, STATE_DIR / name)


def run():
    for p, why in ((NOTES, "the notes folder is missing"), (HUB / "HEAD", "no hub copy; run notes-setup.sh"),
                   (Path(PUBLISH), "publish-notes.sh is missing")):
        if not p.exists():
            raise Stop(f"{why}: {p}")
    base = load("last-sync.json").get("notes", {})
    waiting = {}
    commit = fetch()
    apart = settle_places(waiting)

    for _ in range(3):
        everything, plan = make_plan(commit, base, waiting, apart)
        # On the first sync of a machine, many notes may arrive. Uploads are always limited.
        total = len(plan.upload) + len(plan.conflict) + (len(plan.write) if base else 0)
        if total > MAX_CHANGES and not ALLOW_MANY and not DRY:
            raise Stop(f"{total} notes would change in one run; look with --dry-run, then use --allow-many")

        files, note_of = {}, {}
        for path, v in plan.upload.items():
            files[f"notes/{path}"], note_of[f"notes/{path}"] = v, path
        for path, versions in plan.conflict.items():
            stem, ext = os.path.splitext(path)
            for i, v in enumerate(versions):
                spare = f"conflicts/{stem}.{HOST}.{time.strftime('%Y%m%d-%H%M%S')}{f'-{i + 1}' if i else ''}{ext}"
                files[spare], note_of[spare] = v, path
        for note in {note_of[x] for x in (with_secrets(files) if files else ())}:
            waiting[note] = "it has a possible secret, so it was not uploaded"
            files = {x: v for x, v in files.items() if note_of[x] != note}
            for part in (plan.upload, plan.conflict, plan.write):
                part.pop(note, None)

        if DRY:
            show(plan, waiting)
            return
        if not files:
            break
        names = sorted(note_of[p] for p in files)
        new = push(commit, everything, files, f"notes: {names[0] if len(names) == 1 else f'{len(names)} notes'} from {HOST}")
        if new:
            commit = new
            break
        commit = fetch()                              # somebody else was first: compare again
    else:
        raise Stop("the hub changed three times during this run; the next run tries again")

    hub = hub_files(commit)
    base.update(plan.same)
    for path in plan.upload:
        if path not in plan.write:
            base[path] = hub[f"notes/{path}"][1]
    save("last-sync.json", {"commit": commit, "notes": base})
    received = []
    for path, blob in sorted(plan.write.items()):
        when = changed_at(commit, path) or time.time()
        if write_local(path, hub[f"notes/{path}"][0], blob, plan.before[path], when):
            base[path] = blob
            received.append(path)
            save("last-sync.json", {"commit": commit, "notes": base})
    finish(commit, plan, received, waiting)


def show(plan, waiting):
    print(f"Trial run on {HOST}. Nothing was uploaded and no note was changed.")
    print(f"  the same here and in the hub: {len(plan.same)}")
    for title, rows in (("would upload", plan.upload), ("would write here", plan.write),
                        ("same lines changed in both (the hub stays, this version is saved)", plan.conflict),
                        ("edited on an old copy, joined with the newer text", plan.rejoined)):
        print(f"  {title}: {len(rows)}")
        for p in sorted(rows):
            print(f"    {p}{'  (not here yet)' if plan.before[p] is None else ''}")
    print(f"  removed from the hub, still here: {plan.only_here}")
    print(f"  waits: {len(waiting)}")
    for p, why in sorted(waiting.items()):
        print(f"    {p}: {why}")


def finish(commit, plan, received, waiting):
    """The log line and the notices."""
    t, old, rows = time.time(), load("waiting.json"), {}
    news = sorted(set(plan.conflict) | set(plan.rejoined))
    for p, why in waiting.items():
        since, told = old.get(p, {}).get("since", t), old.get(p, {}).get("told", False)
        if not told and ("secret" in why or t - since >= WAIT_BEFORE_NOTICE):
            told = True
            news.append(p)
        rows[p] = {"since": since, "told": told, "why": why}
    save("waiting.json", rows)

    parts = []
    for word, names in (("uploaded", sorted(plan.upload)), ("received", received), ("conflict", sorted(plan.conflict)),
                        ("joined with newer text", plan.rejoined)):
        if names:
            parts.append(f"{word} {len(names)} ({', '.join(names[:3])}{', ...' if len(names) > 3 else ''})")
    text = f"{'; '.join(parts) or 'unchanged'} at {commit[:7]}"
    open_rows = [f"{p}: {r['why']}" for p, r in sorted(rows.items()) if r["told"]]
    open_rows += [f"{p}: both versions are in the hub" for p in sorted(plan.conflict)]
    if open_rows:
        log(f"WARN {text}; needs a decision: {' | '.join(open_rows)[:600]}", quiet=not parts and not news)
    else:
        log(f"OK {text}", quiet=not parts)
    if news:
        notify(f"Notes sync on {HOST}", f"{len(news)} note(s) need a look: {', '.join(news)[:150]}. Ask Claude.")
    (STATE_DIR / "last-ok").write_text(now_text() + "\n")
    print(f"Notes hub: {text}")
    for p, why in sorted(waiting.items()):
        print(f"  waits: {p}: {why}")


def main():
    unknown = [a for a in sys.argv[1:] if a not in ("--dry-run", "--allow-many")]
    if unknown:
        print(__doc__)
        return 0 if unknown[0] in ("-h", "--help") else 2
    STATE_DIR.mkdir(parents=True, exist_ok=True)
    with (STATE_DIR / "lock").open("w") as lock:
        for tries in range(91):                       # another run is busy: wait for it, 90 seconds at most
            try:
                fcntl.flock(lock, fcntl.LOCK_EX | fcntl.LOCK_NB)
                break
            except OSError:
                if tries == 90:
                    print("Notes hub: another run is busy; the next run does the work.")
                    return 3
                time.sleep(1)
        try:
            run()
            save("failures.json", {"in a row": 0})
            return 0
        except (Stop, subprocess.TimeoutExpired, OSError) as e:
            n = load("failures.json").get("in a row", 0) + 1
            save("failures.json", {"in a row": n})
            log(f"FAIL {e}", quiet=n > 2)             # a long outage: one line an hour, one notice
            print(f"Notes hub: FAILED: {e}")
            if n == 2:
                notify(f"Notes sync failed on {HOST}", f"{e}. See {LOG}")
            return 1


if __name__ == "__main__":
    sys.exit(main())
