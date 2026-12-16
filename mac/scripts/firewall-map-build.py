#!/usr/bin/python3 -I
"""firewall-map-build.py - build the Firewall Map page (Mac Mini), called by setup-map-build.sh.

The page shows who can open a connection to what: a picture where you select a network, a table of
every pair, the doors of each device, the SSH keys, the latest changes and the open points. The text
comes from shared/firewall-map.yaml in the private stack-map repo. Each run also tries the "doors" of
that file from this Mac, so that a door that opened or closed by itself shows up.

Steps: read and check the plan, try the doors, build the page, check it, swap it in (the previous
page is kept as index.prev.html). If the plan has a mistake, the old page stays live.

Usage:   firewall-map-build.py            (run each hour by setup-map-build.sh)
         firewall-map-build.py --check    read and check the plan only
Output:  ~/ai/setup-map/site/firewall/index.html (tailnet /map/firewall/)
State:   ~/ai/setup-map/state/firewall/ (which doors were wrong, and the last failure)
Prints one line for the caller's log:
         firewall rebuilt doors=A/B [; silent=N]
         firewall FAIL <reason> (old page kept)
         firewall off (no plan)
Exit:    0 OK or off, 3 WARN (a door is not as planned), 1 FAIL.
Alerts:  a notice when a door is newly wrong, and on a new FAIL.
A device that answers on none of its doors counts as silent (asleep or away), not as wrong.
Needs:   yq, nc, ssh. Standard library only; works with the macOS system Python (3.9).
Test overrides: FM_INVENTORY, FM_TEMPLATE, FM_FONTS, FM_SITE, FM_STATE, FM_NOW, SM_NOTIFY and
         FM_PROBE_CMD (called as: CMD port|ssh-keys HOST PORT; prints open, closed, keys or password).
         Tests: mac/tests/firewall-map-build.test.sh
"""
import datetime
import html
import json
import os
import re
import shutil
import subprocess
import sys
import time
from concurrent.futures import ThreadPoolExecutor

HERE = os.path.dirname(os.path.abspath(__file__))
HOME = os.path.expanduser("~")
ENV = os.environ
os.environ["PATH"] = "/opt/homebrew/bin:/home/linuxbrew/.linuxbrew/bin:/usr/local/bin:/usr/bin:/bin:/usr/sbin:/sbin"
INV = ENV.get("FM_INVENTORY") or HOME + "/dev/stack-map/shared/firewall-map.yaml"
TEMPLATE = ENV.get("FM_TEMPLATE") or HERE + "/firewall-template.html"
FONTS = ENV.get("FM_FONTS") or HERE + "/system-template.html"
SITE = ENV.get("FM_SITE") or HOME + "/ai/setup-map/site/firewall"
STATE = ENV.get("FM_STATE") or HOME + "/ai/setup-map/state/firewall"
NOW = int(ENV.get("FM_NOW") or time.time())
COLORS = ("teal", "violet", "rust", "slate", "sand", "blue")
STATES = {"yes": "Yes", "part": "Partly", "no": "Blocked", "gap": "Open, to be closed", "unknown": "Not known"}
ID_RE = re.compile(r"^[a-z0-9][a-z0-9-]*$")
HOST_RE = re.compile(r"^[A-Za-z0-9][A-Za-z0-9.-]*$")


class Problem(Exception):
    pass


def e(x):
    return html.escape(str(x), quote=True)


def path(name):
    return os.path.join(STATE, name)


def read(name, default=""):
    try:
        with open(path(name), encoding="utf-8") as f:
            return f.read()
    except OSError:
        return default


def write(name, text):
    tmp = path(name) + ".tmp"
    with open(tmp, "w", encoding="utf-8") as f:
        f.write(text)
    os.replace(tmp, path(name))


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
        need(isinstance(x.get(k), str) and x[k], "%s: %s is missing, or is not text (put yes, no and dates in quotes)" % (where, k))


def read_plan():
    p = subprocess.run(["yq", "-o=json", "-I=0", ".", INV], stdout=subprocess.PIPE, stderr=subprocess.PIPE, check=False)
    if p.returncode != 0:
        raise Problem("yaml: " + p.stderr.decode("utf-8", "replace").replace(INV, "the plan").replace("\n", " ")[:160])
    try:
        plan = json.loads(p.stdout)
    except ValueError:
        raise Problem("invalid plan: none, or more than one YAML document")
    need(isinstance(plan, dict), "it must be a map")
    texts(plan.get("page"), ("title", "reviewed", "start"), "page")
    for k in ("places", "devices", "ssh", "doors", "changes", "open"):
        plan[k] = plan.get(k) or []
        need(isinstance(plan[k], list), k + " must be a list")
    ids = []
    for x in plan["places"]:
        texts(x, ("id", "name", "sub", "color"), "a place")
        need(ID_RE.match(x["id"]) and x["id"] not in ids, "place %s: bad or double id" % x["id"])
        need(x["color"] in COLORS, "place %s: color must be one of %s" % (x["id"], ", ".join(COLORS)))
        ids.append(x["id"])
    need(3 <= len(ids) <= 8, "the picture needs 3 to 8 places")
    need(plan["page"]["start"] in ids, "page: start is not a place")
    flows = plan.get("flows")
    need(isinstance(flows, dict) and set(flows) == set(ids), "flows must have exactly one entry for each place")
    for a in ids:
        need(isinstance(flows[a], dict) and set(flows[a]) == set(ids) - {a}, "flows from %s must name each other place once" % a)
        for b, f in flows[a].items():
            texts(f, ("state", "why"), "flow %s to %s" % (a, b))
            need(f["state"] in STATES, "flow %s to %s: unknown state %s" % (a, b, f["state"]))
    dev = []
    for d in plan["devices"]:
        texts(d, ("id", "name", "guard", "out", "check", "change", "note"), "a device")
        need(ID_RE.match(d["id"]) and d["id"] not in dev + ids, "device %s: bad or double id" % d["id"])
        dev.append(d["id"])
        need(isinstance(d.get("in"), list), "device %s: in must be a list" % d["id"])
        for i in d["in"]:
            texts(i, ("what", "state", "from"), "device %s, in" % d["id"])
            need(i["state"] in STATES, "device %s: unknown state %s" % (d["id"], i["state"]))
    for s in plan["ssh"]:
        texts(s, ("from", "to", "command", "key", "spare", "touch", "password"), "an ssh line")
        need(s["password"] in ("yes", "no"), 'ssh: password must be "yes" or "no"')
    for d in plan["doors"]:
        texts(d, ("device", "label", "host", "want"), "a door")
        d["test"] = d.get("test", "port")
        need(d["device"] in dev, "door %s: unknown device %s" % (d["label"], d["device"]))
        need(HOST_RE.match(d["host"]) and isinstance(d.get("port"), int) and 0 < d["port"] < 65536, "door %s: bad host or port" % d["label"])
        need((d["test"], d["want"]) in (("port", "open"), ("port", "closed"), ("ssh-keys", "keys")), "door %s: want does not fit the test" % d["label"])
    for c in plan["changes"]:
        texts(c, ("date", "what", "where", "undo", "note"), "a change")
    need(all(isinstance(x, str) for x in plan["open"]), "open must be a list of texts")
    return plan


# ---------- 2. The doors ----------
def run(args):
    try:
        p = subprocess.run(args, stdin=subprocess.DEVNULL, stdout=subprocess.PIPE, stderr=subprocess.STDOUT, timeout=15, check=False)
        return p.returncode, p.stdout.decode("utf-8", "replace")
    except (OSError, subprocess.SubprocessError):
        return None, ""


def probe(d):
    """open, closed, keys, password, or "" when the device gave no useful answer."""
    cmd = ENV.get("FM_PROBE_CMD")
    if cmd:
        return run([cmd, d["test"], d["host"], str(d["port"])])[1].strip()
    if d["test"] == "port":
        rc, _ = run(["nc", "-z", "-G" if sys.platform == "darwin" else "-w", "3", d["host"], str(d["port"])])
        return "" if rc is None else "open" if rc == 0 else "closed"
    # Ask which sign-in methods the server offers. No key and no password is sent.
    _, out = run(["ssh", "-F", "/dev/null", "-p", str(d["port"]), "-o", "PreferredAuthentications=none", "-o", "PubkeyAuthentication=no",
                  "-o", "BatchMode=yes", "-o", "StrictHostKeyChecking=no", "-o", "UserKnownHostsFile=/dev/null", "-o", "ConnectTimeout=5",
                  "door-check@" + d["host"], "true"])
    m = re.search(r"Permission denied \(([^)]*)\)", out)
    return "" if not m else "password" if re.search(r"password|keyboard-interactive", m[1]) else "keys"


def try_doors(plan):
    doors = plan["doors"]
    with ThreadPoolExecutor(max_workers=4) as pool:
        for d, got in zip(doors, pool.map(probe, doors)):
            d["got"] = got
    for host in {d["host"] for d in doors}:
        mine = [d for d in doors if d["host"] == host]
        awake = any(d["got"] in ("open", "keys", "password") for d in mine)
        for d in mine:
            d["result"] = "silent" if not awake or not d["got"] else "ok" if d["got"] == d["want"] else "wrong"
    return doors


# ---------- 3. The page ----------
def pill(state):
    return '<span class="pill %s">%s</span>' % (state, e(STATES[state]))


def table(head, rows, cls=""):
    out = '<table%s><thead><tr>%s</tr></thead><tbody>' % (' class="%s"' % cls if cls else "", "".join('<th scope="col">%s</th>' % e(h) for h in head))
    for r in rows:
        out += "<tr>%s</tr>" % "".join("<td%s>%s</td>" % (' data-h="%s"' % e(h) if i else "", c) for i, (h, c) in enumerate(zip(head, r)))
    return out + "</tbody></table>"


def build_page(plan):
    with open(TEMPLATE, encoding="utf-8") as f:
        page = f.read()
    with open(FONTS, encoding="utf-8") as f:
        m = re.search(r"/\* fonts:start.*?fonts:end \*/", f.read(), re.S)
    places, flows, doors = plan["places"], plan["flows"], plan["doors"]
    good = sum(1 for d in doors if d["result"] == "ok")
    tried = [d for d in doors if d["result"] != "silent"]
    blocked = sum(1 for a in flows.values() for f in a.values() if f["state"] == "no")
    strip = "".join('<a href="#%s" class="st%s"><b>%s</b><span>%s</span></a>' % x for x in (
        ("doors", "" if good == len(tried) else " warnst", "%d/%d" % (good, len(tried)), "doors as planned"),
        ("pairs", "", blocked, "paths blocked"),
        ("ssh", "", sum(1 for s in plan["ssh"] if "YubiKey" in s["key"] and "no YubiKey" not in s["key"]), "SSH paths with a YubiKey"),
        ("open", " warnst" if plan["open"] else "", len(plan["open"]), "open points")))
    rows = []
    for a in places:
        cells = ['<b>%s</b>' % e(a["name"])]
        for b in places:
            f = flows[a["id"]].get(b["id"])
            cells.append('<span class="pill %s" title="%s">%s</span>' % (f["state"], e(f["why"]), e(STATES[f["state"]])) if f else '<span class="self">–</span>')
        rows.append(cells)
    cards = ""
    for d in plan["devices"]:
        mine = [x for x in doors if x["device"] == d["id"]]
        cards += '<article class="card dev" id="dev-%s"><h3>%s</h3><p class="sub">%s</p><h4>What can come in</h4><ul class="ins">%s</ul><h4>What can go out</h4><p>%s</p><dl><dt>Check it</dt><dd><code>%s</code></dd><dt>Change it</dt><dd>%s</dd><dt>Read more</dt><dd><code>%s</code></dd></dl>%s</article>' % (
            d["id"], e(d["name"]), e(d["guard"]), "".join("<li>%s<div><b>%s</b><span>%s</span></div></li>" % (pill(i["state"]), e(i["what"]), e(i["from"])) for i in d["in"]),
            e(d["out"]), e(d["check"]), e(d["change"]), e(d["note"]),
            '<p class="sub tested">%d of %d doors as planned in the last test</p>' % (sum(1 for x in mine if x["result"] == "ok"), len(mine)) if mine else "")
    names = {d["id"]: d["name"] for d in plan["devices"]}
    word = {"ok": '<span class="pill yes">As planned</span>', "wrong": '<span class="pill gap">Not as planned</span>', "silent": '<span class="pill unknown">No answer</span>'}
    say = {"open": "Open", "closed": "Closed", "keys": "Keys only", "password": "Offers a password", "": "–"}
    order = {"wrong": 0, "silent": 1, "ok": 2}
    dt = table(["Device", "Door", "Plan", "Found", "Result"], [
        ["<b>%s</b>" % e(names[d["device"]]), "%s <small>port %d</small>" % (e(d["label"]), d["port"]), say[d["want"]],
         say.get(d["got"], "–") if d["result"] != "silent" else "–", word[d["result"]]] for d in sorted(doors, key=lambda d: order[d["result"]])])
    ssh = "".join(
        '<li><div class="hop"><b>%s</b><i aria-hidden="true">→</i><span class="sr">to</span><b>%s</b></div><div class="keyl"><code>%s</code></div><dl><dt>Key</dt><dd>%s</dd><dt>Spare</dt><dd>%s</dd><dt>Touch</dt><dd>%s</dd><dt>Password works too</dt><dd>%s</dd></dl></li>' % (
            e(s["from"]), e(s["to"]), e(s["command"]), e(s["key"]), e(s["spare"]), e(s["touch"]),
            '<span class="pill gap">Yes</span>' if s["password"] == "yes" else '<span class="pill yes">No</span>') for s in plan["ssh"])
    data = {"places": [{k: p[k] for k in ("id", "name", "sub", "color")} for p in places], "flows": flows, "states": STATES, "start": plan["page"]["start"]}
    parts = {
        "FONTS": m.group(0) if m else "", "TITLE": e(plan["page"]["title"]), "STRIP": strip, "DEVICES": cards, "SSH": ssh, "DOORS": dt,
        "WHEN": "Doors tried at %s. Text last reviewed on %s." % (datetime.datetime.fromtimestamp(NOW).strftime("%Y-%m-%d %H:%M"), e(plan["page"]["reviewed"])),
        "PAIRS": table(["From ↓  To →"] + [p["name"] for p in places], rows, "pairs"),
        "CHANGES": table(["Date", "Change", "Device", "Way back", "Runbook"], [["<b>%s</b>" % e(c["date"]), e(c["what"]), e(c["where"]), e(c["undo"]), "<code>%s</code>" % e(c["note"])] for c in plan["changes"]]),
        "OPEN": "".join("<li>%s</li>" % e(x) for x in plan["open"]) or "<li>None.</li>",
        "DATA": json.dumps(data, ensure_ascii=True).replace("<", "\\u003c").replace(">", "\\u003e").replace("&", "\\u0026")}
    page = re.sub(r"\{\{([A-Z]+)\}\}", lambda x: parts.get(x[1], x[0]), page)
    if re.search(r"\{\{[A-Z]+\}\}", page) or not page.rstrip().endswith("</html>") or not 1024 < len(page) < 5000000:
        raise Problem("the built page is damaged or has an odd size (%d)" % len(page))
    return page


def main():
    if not os.path.isfile(INV):
        print("firewall off (no plan)")
        return 0
    plan = read_plan()
    if sys.argv[1:] == ["--check"]:
        print("firewall plan OK")
        return 0
    os.makedirs(STATE, mode=0o700, exist_ok=True)
    os.makedirs(SITE, exist_ok=True)
    doors = try_doors(plan)
    page = build_page(plan)
    live, tmp = os.path.join(SITE, "index.html"), os.path.join(SITE, ".index.tmp")
    with open(tmp, "w", encoding="utf-8") as f:
        f.write(page)
    if os.path.exists(live):
        shutil.copy2(live, os.path.join(SITE, "index.prev.html"))
    os.replace(tmp, live)
    names = {d["id"]: d["name"] for d in plan["devices"]}
    wrong = ["%s: %s" % (names[d["device"]], d["label"]) for d in doors if d["result"] == "wrong"]
    try:
        before = json.loads(read("wrong.json", "[]"))
    except ValueError:
        before = []
    new = [w for w in wrong if w not in before]
    if new:
        notify("Firewall map", "Not as planned: " + "; ".join(new[:3]))
    write("wrong.json", json.dumps(wrong))
    if read("last.fail"):
        write("last.fail", "")
    silent = sum(1 for d in doors if d["result"] == "silent")
    print("firewall rebuilt doors=%d/%d%s" % (sum(1 for d in doors if d["result"] == "ok"), len(doors) - silent, " ; silent=%d" % silent if silent else ""))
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
        if read("last.fail") != why:
            notify("Firewall map build failed", why + ". The old page stays live.")
        write("last.fail", why)
    print("firewall FAIL %s (old page kept)" % why)
    return 1


if __name__ == "__main__":
    sys.exit(guarded())
