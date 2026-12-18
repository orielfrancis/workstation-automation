#!/usr/bin/python3 -I
"""notes-map-build.py - build the Notes Map page (Mac Mini), called by setup-map-build.sh.

The page shows how the notes travel: which Claude app writes them, the notes hub (a private GitHub
repo), and every place that gets a copy. You can follow one note step by step. The plan (boxes,
lines, journeys) is shared/notes-map.yaml in the private stack-map repo. Each run adds what it finds:
the newest notes, which places have them, and the last run of each job.

Steps: read and check the plan, look at the hub, the folders and the logs (read-only), build the page,
check it, swap it in (the previous page is kept as index.prev.html). If the plan has a mistake, the
old page stays live.

Usage:   notes-map-build.py            (run each hour by setup-map-build.sh)
         notes-map-build.py --check    read and check the plan only
Output:  ~/ai/setup-map/site/notes/index.html (tailnet /map/notes/)
State:   ~/ai/setup-map/state/notes/ (what was wrong at the last run, and the last failure)
Prints one line for the caller's log:
         notes rebuilt notes=N places=A/B jobs=C/D
         notes FAIL <reason> (old page kept)
         notes off (no plan)
Exit:    0 OK or off, 3 WARN (a place is behind, a job is late or failed, or a conflict waits), 1 FAIL.
Alerts:  a notice when something is newly wrong, and on a new FAIL.
How a place is tested: every note of the hub must be the same in the folder. A note that is newer
than the "late" minutes of the place is "on the way", not wrong.
Needs:   yq, git. Standard library only; works with the macOS system Python (3.9).
Test overrides: NF_HOME (stands for ~ in the plan), NF_INVENTORY, NF_TEMPLATE, NF_FONTS, NF_SITE,
         NF_STATE, NF_NOW, SM_NOTIFY. Tests: mac/tests/notes-map-build.test.sh
"""
import datetime
import hashlib
import html
import json
import os
import re
import shutil
import subprocess
import sys
import time

HERE = os.path.dirname(os.path.abspath(__file__))
HOME = os.path.expanduser("~")
ENV = os.environ
os.environ["PATH"] = "/opt/homebrew/bin:/home/linuxbrew/.linuxbrew/bin:/usr/local/bin:/usr/bin:/bin:/usr/sbin:/sbin"
ROOT = ENV.get("NF_HOME") or HOME
INV = ENV.get("NF_INVENTORY") or HOME + "/dev/stack-map/shared/notes-map.yaml"
TEMPLATE = ENV.get("NF_TEMPLATE") or HERE + "/notes-template.html"
FONTS = ENV.get("NF_FONTS") or HERE + "/system-template.html"
SITE = ENV.get("NF_SITE") or HOME + "/ai/setup-map/site/notes"
STATE = ENV.get("NF_STATE") or HOME + "/ai/setup-map/state/notes"
NOW = int(ENV.get("NF_NOW") or time.time())
SHOWN = 12       # how many of the newest notes the page lists
COLORS = ("teal", "violet", "rust", "slate", "sand", "blue")
CHECKS = ("hub", "folder", "craft", "job", "follows")
ID_RE = re.compile(r"^[a-z0-9][a-z0-9-]*$")
STAMP_RE = re.compile(r"^(\d{4}-\d\d-\d\dT\d\d:\d\d:\d\d)([+-]\d\d):?(\d\d) (\w+)")
# ok: as it must be. wait: on the way, or the next night does it. bad: needs a look. none: not tested.
WORD = {"ok": "Up to date", "wait": "On the way", "bad": "Needs a look", "none": "Not tested by itself"}


class Problem(Exception):
    pass


def e(x):
    return html.escape(str(x), quote=True)


def real(p):
    return ROOT + p[1:] if p.startswith("~") else p


def read_file(p, default=""):
    try:
        with open(p, encoding="utf-8", errors="replace") as f:
            return f.read()
    except OSError:
        return default


def write(name, text):
    path = os.path.join(STATE, name)
    with open(path + ".tmp", "w", encoding="utf-8") as f:
        f.write(text)
    os.replace(path + ".tmp", path)


def notify(title, text):
    cmd = ENV.get("SM_NOTIFY")
    args = [cmd, title, text] if cmd else [
        "osascript", "-e", "on run argv", "-e",
        "display notification (item 2 of argv) with title (item 1 of argv)", "-e", "end run", title, text]
    try:
        subprocess.run(args, stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL, timeout=20, check=False)
    except (OSError, subprocess.SubprocessError):
        pass


# ---------- 1. The plan ----------
def need(ok, text):
    if not ok:
        raise Problem("invalid plan: " + text)


def texts(x, keys, where):
    need(isinstance(x, dict), where + " must be a map")
    for k in keys:
        need(isinstance(x.get(k), str) and x[k], "%s: %s is missing, or is not text (put times and dates in quotes)" % (where, k))


def numbers(x, keys, where):
    for k in keys:
        need(isinstance(x.get(k), int) and not isinstance(x[k], bool) and x[k] >= 0, "%s: %s must be a number" % (where, k))


def read_plan():
    p = subprocess.run(["yq", "-o=json", "-I=0", ".", INV], stdout=subprocess.PIPE, stderr=subprocess.PIPE, check=False)
    if p.returncode != 0:
        raise Problem("yaml: " + p.stderr.decode("utf-8", "replace").replace(INV, "the plan").replace("\n", " ")[:160])
    try:
        plan = json.loads(p.stdout)
    except ValueError:
        raise Problem("invalid plan: none, or more than one YAML document")
    need(isinstance(plan, dict), "it must be a map")
    texts(plan.get("page"), ("title", "reviewed"), "page")
    plan["hosts"] = plan.get("hosts") or {}
    need(isinstance(plan["hosts"], dict), "hosts must be a map")
    ids = {}
    for k, keys in (("boxes", ("id", "kind", "name", "color")), ("apps", ("id", "name", "journey")),
                    ("places", ("id", "name", "check", "where", "what", "filled")), ("jobs", ("id", "name", "when", "does", "runbook")),
                    ("links", ("id",)), ("journeys", ("id", "name")), ("whatif", ("q", "a"))):
        plan[k] = plan.get(k) or []
        need(isinstance(plan[k], list), k + " must be a list")
        ids[k] = []
        for x in plan[k]:
            texts(x, keys, "an entry in " + k)
            if "id" in keys:
                need(ID_RE.match(x["id"]) and not any(x["id"] in v for v in ids.values()), "%s %s: bad or double id" % (k, x["id"]))
                ids[k].append(x["id"])
    chips = [c for b in plan["boxes"] for c in b.get("chips") or []]
    need(sorted(chips) == sorted(ids["apps"] + ids["places"]), "each app and each place must be a chip in exactly one box")
    for b in plan["boxes"]:
        numbers(b, ("x", "y", "w", "h"), "box " + b["id"])
        need(b["kind"] in ("app", "hub", "place") and b["color"] in COLORS, "box %s: unknown kind or color" % b["id"])
    for a in plan["apps"]:
        need(a["journey"] in ids["journeys"], "app %s: unknown journey" % a["id"])
    hubs = [p for p in plan["places"] if p["check"] == "hub"]
    need(len(hubs) == 1, "exactly one place must have check: hub")
    for p in plan["places"]:
        w = "place " + p["id"]
        need(p["check"] in CHECKS, w + ": unknown check " + p["check"])
        if p["check"] in ("hub", "folder"):
            texts(p, ("path",), w)
        if p["check"] in ("folder", "craft"):
            numbers(p, ("late",), w)
        need(p["check"] != "job" or p.get("job") in ids["jobs"], w + ": unknown job")
        need(p["check"] != "follows" or p.get("follows") in ids["places"], w + ": follows must name a place")
        need(p.get("open") is None or str(p["open"]).startswith("https://"), w + ": open must be an https address")
    for j in plan["jobs"]:
        numbers(j, ("late",), "job " + j["id"])
        need(isinstance(j.get("log") or j.get("hub_file"), str), "job %s: log or hub_file is missing" % j["id"])
    for x in plan["links"]:
        pts = x.get("pts")
        need(isinstance(pts, list) and len(pts) > 1 and all(isinstance(q, list) and len(q) == 2 and all(isinstance(n, int) for n in q) for q in pts),
             "link %s: pts must be a list of [x, y]" % x["id"])
        x["label"] = [str(t) for t in x.get("label") or []]
    for j in plan["journeys"]:
        need(isinstance(j.get("steps"), list) and j["steps"], "journey %s has no steps" % j["id"])
        for s in j["steps"]:
            texts(s, ("box", "when", "text"), "a step of " + j["id"])
            s["links"] = s.get("links") or []
            need(s["box"] in ids["boxes"], "journey %s: unknown box %s" % (j["id"], s["box"]))
            need(all(n in ids["links"] for n in s["links"]), "journey %s: unknown link in %s" % (j["id"], ", ".join(map(str, s["links"]))))
    return plan


# ---------- 2. What is there now (read-only) ----------
def git(hub, *args):
    p = subprocess.run(["git", "--git-dir", hub, "-c", "core.quotePath=false"] + list(args), stdout=subprocess.PIPE, stderr=subprocess.PIPE, check=False)
    if p.returncode != 0:
        raise Problem("the hub copy could not be read: " + p.stderr.decode("utf-8", "replace").strip().replace(hub, "the hub copy")[:120])
    return p.stdout.decode("utf-8", "replace")


def source(author, subject, hosts):
    """Which app or computer brought a note to the hub, from the signature of the upload."""
    if author.startswith("notes-sync "):
        host = author.split(" ", 1)[1]
        return hosts.get(host, host)
    s = subject.lower()
    if author == "Claude":
        return "Phone app" if "phone" in s else "Browser extension" if "extension" in s else "Web browser" if "web browser" in s else "Claude without a computer"
    return "Directly on GitHub"


def look_at_hub(plan):
    place = next(p for p in plan["places"] if p["check"] == "hub")
    hub = real(place["path"])
    ref = "refs/remotes/origin/main"
    files = {}
    for line in git(hub, "ls-tree", "-r", ref).splitlines():
        meta, name = line.split("\t", 1)
        files[name] = meta.split()[2]
    notes = {n[6:]: b for n, b in files.items() if re.match(r"notes/[^/]+\.md$", n)}
    state = settings = {}
    try:
        settings = json.loads(git(hub, "show", ref + ":craft/settings.json"))
        state = json.loads(git(hub, "show", ref + ":craft/state.json"))
    except (Problem, ValueError):
        pass
    for n in settings.get("skip_notes") or []:
        notes.pop(n, None)
    newest, times, when, how = [], {}, 0, ""
    log = git(hub, "log", "--no-merges", "-n", "400", "--format=%x01%ct%x02%an%x02%s", "--name-only", ref, "--", "notes")
    for part in log.split("\x01")[1:]:
        head, _, names = part.partition("\n")
        t, author, subject = head.split("\x02", 2)
        when, how = int(t), source(author, subject, plan["hosts"])
        for n in names.split("\n"):
            n = n[6:] if n.startswith("notes/") else ""
            if n not in notes or n in times:
                continue
            times[n] = when
            if len(newest) < SHOWN:
                newest.append({"name": n[:-3], "time": when, "from": how, "in": {}})
    conflicts = [n for n in files if n.startswith("conflicts/")]
    return {"dir": hub, "ref": ref, "notes": notes, "newest": newest, "times": times, "conflicts": conflicts, "craft": state}


def blob(path):
    try:
        with open(path, "rb") as f:
            data = f.read()
    except OSError:
        return ""
    return hashlib.sha1(b"blob %d\0" % len(data) + data).hexdigest()


def look_at_jobs(plan, hub):
    out = {}
    for j in plan["jobs"]:
        word, t, said = "", 0, ""
        if j.get("hub_file"):
            try:
                t = int(git(hub["dir"], "log", "-n", "1", "--format=%ct", hub["ref"], "--", j["hub_file"]).strip() or 0)
                word = "OK" if t else ""
            except Problem:
                pass
        else:
            for line in reversed(read_file(real(j["log"])).splitlines()[-50:]):
                m = STAMP_RE.match(line)
                if m:
                    t = int(datetime.datetime.strptime(m[1] + m[2] + m[3], "%Y-%m-%dT%H:%M:%S%z").timestamp())
                    word = m[4]
                    break
            m = STAMP_RE.match(read_file(real(j["stamp"])).strip() + " OK") if j.get("stamp") else None
            if m:
                s = int(datetime.datetime.strptime(m[1] + m[2] + m[3], "%Y-%m-%dT%H:%M:%S%z").timestamp())
                if s > t:
                    t, word = s, "OK"
        late = NOW - t > j["late"] * 3600
        state = "bad" if not t or late or word not in ("OK", "WARN") else "ok" if word == "OK" else "wait"
        said = "No run found" if not t else "Late" if late else {"OK": "Good", "WARN": "Good, with a remark"}.get(word, "Failed")
        out[j["id"]] = {"state": state, "time": t, "said": said}
    return out


def look_at_places(plan, hub, jobs):
    out = {}
    newest = hub["newest"]
    shown = {n["name"] + ".md": n for n in newest}
    for p in plan["places"]:
        if p["check"] == "hub":
            n = len(hub["conflicts"])
            out[p["id"]] = {"state": "bad" if n else "ok", "time": newest[0]["time"] if newest else 0,
                            "said": "%d notes%s" % (len(hub["notes"]), ". %d conflict%s to combine: ask Claude" % (n, "" if n == 1 else "s") if n else "")}
        elif p["check"] == "folder":
            same, last, way, gone = 0, 0, 0, []
            for name, b in hub["notes"].items():
                when = hub["times"].get(name, 0)
                if blob(os.path.join(real(p["path"]), name)) == b:
                    word, same, last = "ok", same + 1, max(last, when)
                elif NOW - when < p["late"] * 60:
                    word, way = "wait", way + 1
                else:
                    word = "bad"
                    gone.append(name[:-3])
                if name in shown:
                    shown[name]["in"][p["id"]] = word
            said = "All %d notes" % same if not way and not gone else "%d of %d notes" % (same, len(hub["notes"]))
            said += (", %d on the way" % way if way else "") + (". Missing or old: %s%s" % (", ".join(gone[:2]), " and %d more" % (len(gone) - 2) if len(gone) > 2 else "") if gone else "")
            out[p["id"]] = {"state": "bad" if gone else "wait" if way else "ok", "time": last, "said": said}
        elif p["check"] == "craft":
            good, wait, late = 0, 0, 0
            for name, b in hub["notes"].items():
                known = hub["craft"].get(name) if isinstance(hub["craft"], dict) else None
                ok = False
                if isinstance(known, dict) and known.get("page"):
                    try:
                        text = git(hub["dir"], "cat-file", "blob", b)
                        ok = hashlib.sha256(text.encode()).hexdigest()[:16] == known.get("note")
                    except Problem:
                        pass
                fresh = NOW - hub["times"].get(name, 0) < p["late"] * 60
                good, wait, late = good + ok, wait + (not ok and fresh), late + (not ok and not fresh)
                if name in shown:
                    shown[name]["in"][p["id"]] = "ok" if ok else "wait" if fresh else "bad"
            job = next((jobs[j["id"]] for j in plan["jobs"] if j.get("hub_file")), {"state": "ok", "time": 0})
            said = "%d pages checked" % good + (", %d for tonight's check" % wait if wait else "") + (", %d not checked yet" % late if late else "")
            out[p["id"]] = {"state": "bad" if late or job["state"] == "bad" else "ok", "time": job["time"], "said": said}
        elif p["check"] == "job":
            j = jobs[p["job"]]
            out[p["id"]] = {"state": j["state"], "time": j["time"], "said": "Last run: " + j["said"].lower()}
        else:
            out[p["id"]] = {"state": "none", "time": 0, "said": "Follows the same folder on the Mac"}
    return out


# ---------- 3. The page ----------
def ago(t):
    """The time, and a place where the page itself writes how long ago that was."""
    if not t:
        return "–"
    return '<time data-t="%d">%s</time>' % (t, datetime.datetime.fromtimestamp(t).strftime("%Y-%m-%d %H:%M"))


def pill(state, word=""):
    return '<span class="pill %s">%s</span>' % (state, e(word or WORD[state]))


def table(head, rows, cls=""):
    out = '<table%s><thead><tr>%s</tr></thead><tbody>' % (' class="%s"' % cls if cls else "", "".join('<th scope="col">%s</th>' % e(h) for h in head))
    for r in rows:
        out += "<tr>%s</tr>" % "".join("<td%s>%s</td>" % (' data-h="%s"' % e(h) if i else "", c) for i, (h, c) in enumerate(zip(head, r)))
    return out + "</tbody></table>"


def build_page(plan, hub, jobs, places):
    page = read_file(TEMPLATE)
    if not page:
        raise Problem("the template is missing")
    m = re.search(r"/\* fonts:start.*?fonts:end \*/", read_file(FONTS), re.S)
    tested = [p for p in plan["places"] if places[p["id"]]["state"] != "none"]
    good = sum(1 for p in tested if places[p["id"]]["state"] != "bad")
    fine = sum(1 for j in jobs.values() if j["state"] != "bad")
    last = hub["newest"][0] if hub["newest"] else None
    strip = "".join('<a href="#%s" class="st%s"><b>%s</b><span>%s</span></a>' % x for x in (
        ("newest", "", len(hub["notes"]), "notes in the hub"),
        ("places", "" if good == len(tested) else " warnst", "%d/%d" % (good, len(tested)), "places up to date"),
        ("jobs", "" if fine == len(jobs) else " warnst", "%d/%d" % (fine, len(jobs)), "jobs on time"),
        ("newest", "", ago(last["time"]) if last else "–", "last change")))
    boxes = {c: b for b in plan["boxes"] for c in b["chips"]}
    cols = [p for p in plan["places"] if p["check"] in ("folder", "craft")]
    tick = {"ok": ("yes", "✓", "has it"), "wait": ("soon", "…", "on the way"), "bad": ("gap", "!", "needs a look")}
    feed = []
    for n in hub["newest"][:SHOWN]:
        cells = ['<b class="nt">%s</b>' % e(n["name"]), ago(n["time"]), e(n["from"])]
        for p in cols:
            c, sign, say = tick[n["in"].get(p["id"], "bad")]
            say = "checked" if p["check"] == "craft" and c == "yes" else "tonight's check" if p["check"] == "craft" and c == "soon" else say
            cells.append('<span class="tick %s" title="%s"><i aria-hidden="true">%s</i><span class="tw">%s</span></span>' % (c, e(say), sign, e(say)))
        feed.append(cells)
    heads = ["Note", "Changed", "Came from"] + ["%s, %s" % (boxes[p["id"]]["name"], p["name"]) if p["check"] == "folder" else boxes[p["id"]]["name"] for p in cols]
    rows = []
    for p in plan["places"]:
        s = places[p["id"]]
        name = '<b>%s</b><small>%s</small>' % (e(boxes[p["id"]]["name"]), e(p["name"]))
        where = '<a href="%s" rel="noreferrer">%s</a>' % (e(p["open"]), e(p["where"])) if p.get("open") else e(p["where"])
        rows.append([name, pill(s["state"]), '%s<small>%s</small>' % (e(s["said"]), ago(s["time"]) if s["time"] else ""), "%s<small>%s</small>" % (e(p["what"]), where), e(p["filled"])])
    jrows = [["<b>%s</b>" % e(j["name"]), pill(jobs[j["id"]]["state"], jobs[j["id"]]["said"]), ago(jobs[j["id"]]["time"]), e(j["when"]),
              "%s<small><code>%s</code></small>" % (e(j["does"]), e(j["runbook"]))] for j in plan["jobs"]]
    data = {"boxes": plan["boxes"], "apps": plan["apps"], "links": plan["links"], "journeys": plan["journeys"], "now": NOW,
            "places": [{"id": p["id"], "name": p["name"], "where": p["where"], "what": p["what"], "filled": p["filled"], "state": places[p["id"]]["state"],
                        "said": places[p["id"]]["said"], "time": places[p["id"]]["time"], "word": WORD[places[p["id"]]["state"]]} for p in plan["places"]]}
    parts = {
        "FONTS": m.group(0) if m else "", "TITLE": e(plan["page"]["title"]), "STRIP": strip,
        "WHEN": "Built at %s. Text last reviewed on %s." % (datetime.datetime.fromtimestamp(NOW).strftime("%Y-%m-%d %H:%M"), e(plan["page"]["reviewed"])),
        "NEWEST": table(heads, feed, "feed"), "PLACES": table(["Place", "State", "What the Mac found", "What it is", "Who fills it"], rows, "places"),
        "JOBS": table(["Job", "Last run", "Time", "When it runs", "What it does"], jrows, "jobs"),
        "WHATIF": "".join("<div class=\"card\"><h3>%s</h3><p>%s</p></div>" % (e(x["q"]), e(x["a"])) for x in plan["whatif"]),
        "DATA": json.dumps(data, ensure_ascii=True).replace("<", "\\u003c").replace(">", "\\u003e").replace("&", "\\u0026")}
    page = re.sub(r"\{\{([A-Z]+)\}\}", lambda x: parts.get(x[1], x[0]), page)
    if re.search(r"\{\{[A-Z]+\}\}", page) or not page.rstrip().endswith("</html>") or not 1024 < len(page) < 5000000:
        raise Problem("the built page is damaged or has an odd size (%d)" % len(page))
    return page


def main():
    if not os.path.isfile(INV):
        print("notes off (no plan)")
        return 0
    plan = read_plan()
    if sys.argv[1:] == ["--check"]:
        print("notes plan OK")
        return 0
    os.makedirs(STATE, mode=0o700, exist_ok=True)
    os.makedirs(SITE, exist_ok=True)
    hub = look_at_hub(plan)
    jobs = look_at_jobs(plan, hub)
    places = look_at_places(plan, hub, jobs)
    page = build_page(plan, hub, jobs, places)
    live, tmp = os.path.join(SITE, "index.html"), os.path.join(SITE, ".index.tmp")
    with open(tmp, "w", encoding="utf-8") as f:
        f.write(page)
    if os.path.exists(live):
        shutil.copy2(live, os.path.join(SITE, "index.prev.html"))
    os.replace(tmp, live)
    boxes = {c: b["name"] for b in plan["boxes"] for c in b["chips"]}
    wrong = ["%s, %s" % (boxes[p["id"]], p["name"]) for p in plan["places"] if places[p["id"]]["state"] == "bad"]
    wrong += [j["name"] for j in plan["jobs"] if jobs[j["id"]]["state"] == "bad"]
    try:
        before = json.loads(read_file(os.path.join(STATE, "wrong.json"), "[]"))
    except ValueError:
        before = []
    new = [w for w in wrong if w not in before]
    if new:
        notify("Notes map", "Needs a look: " + "; ".join(new[:3]))
    write("wrong.json", json.dumps(wrong))
    if read_file(os.path.join(STATE, "last.fail")):
        write("last.fail", "")
    tested = [s for s in places.values() if s["state"] != "none"]
    print("notes rebuilt notes=%d places=%d/%d jobs=%d/%d" % (len(hub["notes"]), sum(1 for s in tested if s["state"] != "bad"), len(tested),
                                                              sum(1 for s in jobs.values() if s["state"] != "bad"), len(jobs)))
    return 3 if wrong else 0


def guarded():
    try:
        return main()
    except Problem as p:
        why = str(p)
    except Exception as x:  # a bug must show up in the log and as a notice, not as silence
        why = "unexpected %s: %s" % (type(x).__name__, str(x)[:120])
    why = " ".join(why.split())
    if os.path.isdir(STATE):
        if read_file(os.path.join(STATE, "last.fail")) != why:
            notify("Notes map build failed", why + ". The old page stays live.")
        write("last.fail", why)
    print("notes FAIL %s (old page kept)" % why)
    return 1


if __name__ == "__main__":
    sys.exit(guarded())
