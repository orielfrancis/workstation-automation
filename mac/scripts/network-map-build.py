#!/usr/bin/python3 -I
"""network-map-build.py - build the Network Map page (Mac Mini), called by setup-map-build.sh.

The page shows the home network: networks, devices, Tailscale, DNS and the router's health. It
compares two things that are kept apart:
  - the plan: shared/network-map.yaml in the private stack-map repo (what the network is meant
    to be; setup-map-build.sh pulls the repo first),
  - a reading: what is there now. The router prints it (shared/scripts/router-network-report.sh,
    the only thing this job's SSH key can run), and "tailscale status" adds the tailnet.
The reading shows who is home, so it never leaves this Mac: it is not committed, not copied to the
AI-Vault, and not written to the health log, which gets counts only. The page is on the tailnet.

Steps: read and check the plan, take a reading, compare, build the page, check it, swap it in (the
previous page is kept as index.prev.html). If the plan has a mistake, the old page stays live. If
the router or Tailscale does not answer, the page uses the last good reading and says so.

Usage:   network-map-build.py            (run each hour by setup-map-build.sh)
         network-map-build.py --check    read and check the plan only
Output:  ~/ai/setup-map/site/network/index.html (tailnet /map/network/)
State:   ~/ai/setup-map/state/network/ (last reading, missed readings, last firmware check)
Prints one line for the caller's log:
         network rebuilt look=N router=A/B [; note]
         network FAIL <reason> (old page kept)
         network off (<what is missing>)     before the job is set up
Exit:    0 OK or off, 3 WARN (a router check fails, or a reading is old), 1 FAIL.
Alerts:  a notice on FAIL (not repeated while the same FAIL repeats), when a router check starts to
         fail, and on the second run in a row without a reading.
Needs:   yq, ssh, curl. Standard library only; works with the macOS system Python (3.9).
Test overrides: NM_INVENTORY, NM_TEMPLATE, NM_FONTS, NM_SITE, NM_STATE, NM_KEY, NM_KNOWN_HOSTS,
         NM_REPORT_CMD and NM_TAILNET_CMD (programs that print the report and the status JSON),
         NM_FIRMWARE_CMD (prints the vendor's list; empty skips it), NM_NOW, SM_NOTIFY.
         Tests: mac/tests/network-map-build.test.sh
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

HERE = os.path.dirname(os.path.abspath(__file__))
HOME = os.path.expanduser("~")
ENV = os.environ
os.environ["PATH"] = "/opt/homebrew/bin:/home/linuxbrew/.linuxbrew/bin:/usr/local/bin:/usr/bin:/bin:/usr/sbin:/sbin"
INV = ENV.get("NM_INVENTORY") or HOME + "/dev/stack-map/shared/network-map.yaml"
TEMPLATE = ENV.get("NM_TEMPLATE") or HERE + "/network-template.html"
FONTS = ENV.get("NM_FONTS") or HERE + "/system-template.html"
SITE = ENV.get("NM_SITE") or HOME + "/ai/setup-map/site/network"
STATE = ENV.get("NM_STATE") or HOME + "/ai/setup-map/state/network"
KEY = ENV.get("NM_KEY") or HOME + "/.ssh/id_ed25519_network_report"
KNOWN = ENV.get("NM_KNOWN_HOSTS") or HOME + "/.ssh/known_hosts_network_report"
NOW = int(ENV.get("NM_NOW") or time.time())
COLORS = ("teal", "violet", "rust", "slate", "sand", "blue")
MAC_RE = re.compile(r"^[0-9a-f]{2}(:[0-9a-f]{2}){5}$")
ID_RE = re.compile(r"^[a-z0-9][a-z0-9-]*$")
NET_RE = re.compile(r"^\d{1,3}\.\d{1,3}\.\d{1,3}$")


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


def load(name, default):
    try:
        return json.loads(read(name))
    except ValueError:
        return default


def write(name, text):
    tmp = path(name) + ".tmp"
    fd = os.open(tmp, os.O_WRONLY | os.O_CREAT | os.O_TRUNC, 0o600)
    with os.fdopen(fd, "w", encoding="utf-8") as f:
        f.write(text)
    os.replace(tmp, path(name))


def notify(title, text):
    cmd = ENV.get("SM_NOTIFY")
    if cmd:
        args = [cmd, title, text]
    else:
        args = ["osascript", "-e", "on run argv", "-e",
                "display notification (item 2 of argv) with title (item 1 of argv)", "-e", "end run", title, text]
    try:
        subprocess.run(args, stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL, timeout=20, check=False)
    except (OSError, subprocess.SubprocessError):
        pass


def run(args, limit):
    """The output of a program, or None if it failed or took too long."""
    try:
        p = subprocess.run(args, stdin=subprocess.DEVNULL, stdout=subprocess.PIPE, stderr=subprocess.DEVNULL,
                           timeout=limit, check=False)
    except (OSError, subprocess.SubprocessError):
        return None
    return p.stdout.decode("utf-8", "replace") if p.returncode == 0 else None


# ---------- 1. The plan ----------
def read_plan():
    p = subprocess.run(["yq", "-o=json", "-I=0", ".", INV], stdout=subprocess.PIPE, stderr=subprocess.PIPE, check=False)
    if p.returncode != 0:
        raise Problem("yaml: " + p.stderr.decode("utf-8", "replace").replace(INV, "the plan").replace("\n", " ")[:160])
    try:
        plan = json.loads(p.stdout)
    except ValueError:
        raise Problem("invalid plan: none, or more than one YAML document")
    if not isinstance(plan, dict):
        raise Problem("invalid plan: it must be a map")
    check_plan(plan)
    return plan


def need(ok, text):
    if not ok:
        raise Problem("invalid plan: " + text)


def check_plan(p):
    for k in ("page", "router", "access", "tailnet"):
        need(isinstance(p.get(k), dict), k + " must be a map")
    for k in ("networks", "devices", "expect", "dns", "house_wifi", "gaps"):
        p.setdefault(k, [])
        need(isinstance(p[k], list), k + " must be a list")
        need(k == "gaps" or all(isinstance(x, dict) for x in p[k]), k + " must be a list of maps")
    for k in ("hints", "makers"):
        p[k] = p.get(k) or {}
        need(isinstance(p[k], dict), k + " must be a map")
    need(p["networks"], "no networks")
    ids = set()
    for n in p["networks"]:
        i = n.get("id")
        need(isinstance(i, str) and ID_RE.match(i), "network id %r: use small letters, digits and dashes" % (i,))
        need(i not in ids, "duplicate network " + i)
        ids.add(i)
        need(isinstance(n.get("net"), str) and NET_RE.match(n["net"]), "network %s: net must look like 192.0.2" % i)
        need(isinstance(n.get("dev"), str), "network %s: dev is missing" % i)
        need(n.get("color") in COLORS, "network %s: color must be one of %s" % (i, ", ".join(COLORS)))
        need(isinstance(n.get("name"), str), "network %s: name is missing" % i)
    need(sum(1 for n in p["networks"] if n.get("upstream")) == 1, "exactly one network must have upstream: true")
    need(len(p["networks"]) <= 6, "the picture has room for 5 networks behind the router")
    macs = {}
    for d in p["devices"]:
        need(isinstance(d.get("name"), str), "a device has no name")
        need(d.get("net") in ids, "device %s: unknown network %s" % (d["name"], d.get("net")))
        d["macs"] = d.get("macs") or []
        need(isinstance(d["macs"], list), "device %s: macs must be a list" % d["name"])
        for m in d["macs"]:
            need(isinstance(m, str) and MAC_RE.match(m), "device %s: bad address %r (use small letters)" % (d["name"], m))
            need(m not in macs, "address %s is on two devices: %s and %s" % (m, macs.get(m), d["name"]))
            macs[m] = d["name"]
    for m in p["hints"]:
        need(MAC_RE.match(m), "hints: bad address " + m)
        need(m not in macs, "hints: %s is already the device %s" % (m, macs.get(m)))
    for x in p["expect"]:
        need(all(isinstance(x.get(k), str) for k in ("fact", "want", "label")),
             "expect: fact, want and label must be text (put on, off and numbers in quotes)")
    a = p["access"]
    need(isinstance(a.get("head"), list) and isinstance(a.get("rows"), list), "access must have head and rows")
    need(all(isinstance(r, list) and len(r) == len(a["head"]) for r in a["rows"]), "access: each row must have as many cells as the head")
    for d in p["dns"]:
        need(isinstance(d.get("path"), list) and isinstance(d.get("who"), str), "dns: each line needs who and path")


# ---------- 2. The reading ----------
def parse_report(text):
    """The router's report as data. Anything that does not fit the format is left out."""
    lines = (text or "").splitlines()
    if not lines or lines[0].strip() != "v 1" or lines[-1].strip() != "end":
        return None
    r = {"facts": {}, "ssids": [], "seen": [], "names": {}}
    leases = []
    for x in lines[1:-1]:
        m = re.match(r"^fact ([a-z0-9-]{1,40}) ([A-Za-z0-9._,-]{1,80})$", x)
        if m:
            r["facts"][m[1]] = m[2]
            continue
        m = re.match(r"^ssid (.{1,64})$", x)
        if m:
            r["ssids"].append(m[1])
            continue
        m = re.match(r"^seen ([a-z0-9.-]{1,20}) (\d{1,3}(?:\.\d{1,3}){3}) ([0-9a-f]{2}(?::[0-9a-f]{2}){5})$", x)
        if m:
            r["seen"].append([m[1], m[2], m[3]])
            continue
        m = re.match(r"^lease (\d{1,3}(?:\.\d{1,3}){3}) ([0-9a-f]{2}(?::[0-9a-f]{2}){5}) ([A-Za-z0-9._-]{1,63})$", x)
        if m:
            leases.append(m.groups())
    for _, mac, name in leases:
        if name != "-":
            r["names"][mac] = name
    return r if r["facts"].get("firmware") else None


def parse_tailnet(text):
    try:
        d = json.loads(text or "")
        people = [d["Self"]] + list((d.get("Peer") or {}).values())
    except (ValueError, KeyError, TypeError):
        return None
    out = []
    for p in people:
        dns = str(p.get("DNSName") or "")
        if ".mullvad.ts.net" in dns or not p.get("TailscaleIPs"):
            continue
        out.append({"id": dns.split(".")[0] or str(p.get("HostName")), "os": str(p.get("OS") or ""),
                    "ip": str(p["TailscaleIPs"][0]), "on": bool(p.get("Online")),
                    "last": str(p.get("LastSeen") or "")[:10], "exit": bool(p.get("ExitNodeOption")),
                    "routes": [str(x) for x in (p.get("PrimaryRoutes") or [])]})
    return out or None


def router_args(plan):
    if ENV.get("NM_REPORT_CMD"):
        return [ENV["NM_REPORT_CMD"]]
    return ["ssh", "-T", "-F", "/dev/null", "-i", KEY, "-o", "IdentitiesOnly=yes", "-o", "IdentityAgent=none",
            "-o", "BatchMode=yes", "-o", "ConnectTimeout=10", "-o", "ServerAliveInterval=15",
            "-o", "StrictHostKeyChecking=yes", "-o", "UserKnownHostsFile=" + KNOWN,
            "root@" + str(plan["router"].get("address"))]


def tailnet_args():
    if ENV.get("NM_TAILNET_CMD"):
        return [ENV["NM_TAILNET_CMD"]]
    app = "/Applications/Tailscale.app/Contents/MacOS/Tailscale"
    return [app if os.access(app, os.X_OK) else "tailscale", "status", "--json"]


def newest_firmware(plan):
    """The newest version on the vendor's list, looked up once a day. None if it is not known."""
    url = plan["router"].get("firmware_list")
    cached = load("firmware.json", {})
    if cached.get("version") and NOW - cached.get("at", 0) < 86400:
        return cached["version"]
    if "NM_FIRMWARE_CMD" in ENV:
        text = run([ENV["NM_FIRMWARE_CMD"]], 20) if ENV["NM_FIRMWARE_CMD"] else None
    else:
        text = run(["curl", "-fsS", "-m", "15", url], 20) if isinstance(url, str) and url.startswith("https://") else None
    found = re.findall(r"^(\d+(?:\.\d+)+)\s", text or "", re.M)
    if not found:
        return cached.get("version")
    best = max(found, key=version)
    write("firmware.json", json.dumps({"at": NOW, "version": best}))
    return best


def version(v):
    return [int(x) for x in re.findall(r"\d+", v or "")]


def take_reading(plan):
    last = load("reading.json", {})
    report = parse_report(run(router_args(plan), 180))
    tail = parse_tailnet(run(tailnet_args(), 30))
    if report:
        last["report"], last["report_at"] = report, NOW
    if tail:
        last["tailnet"], last["tailnet_at"] = tail, NOW
    if not last.get("report"):
        raise Problem("the router gave no report, and there is no earlier one")
    write("reading.json", json.dumps(last))
    return last, bool(report), bool(tail)


# ---------- 3. Compare ----------
def compare(plan, reading, fresh):
    nets = plan["networks"]
    by_dev = {n["dev"]: n for n in nets}
    name_of = {n["id"]: n["name"] for n in nets}
    rep = reading["report"]
    here = {}
    for dev, ip, mac in rep["seen"]:
        if dev in by_dev and (mac not in here or not by_dev[dev].get("upstream")):
            here[mac] = (by_dev[dev]["id"], ip)
    on_net = {i: "the " + (n if n.lower().endswith("network") else n + " network") for i, n in name_of.items()}
    missed = load("missed.json", {})
    makers = plan["makers"]

    def maker(mac):
        if mac[:8] in makers:
            return str(makers[mac[:8]])
        return "private address" if int(mac[:2], 16) & 2 else "unknown maker"

    rows = {n["id"]: [] for n in nets}
    look, now_missed, used = [], {}, set()
    for d in plan["devices"]:
        hits = [m for m in d["macs"] if m in here]
        used.update(hits)
        # A device with two addresses (cable and Wi-Fi) is in place if one of them is.
        hits.sort(key=lambda m: here[m][0] != d["net"])
        row = {"name": d["name"], "ip": "", "maker": maker(d["macs"][0]) if d["macs"] else "", "cable": bool(d.get("cable")),
               "note": str(d.get("note") or ""), "state": "away"}
        if hits:
            net, row["ip"] = here[hits[0]]
            row["maker"] = maker(hits[0])
            row["state"], row["note"] = "ok", ""
            if net != d["net"]:
                row["state"], row["note"] = "moved", "belongs on " + on_net[d["net"]]
                look.append(("decide", "%s is on %s" % (d["name"], on_net[net]), "It belongs on %s. Now at %s." % (on_net[d["net"]], row["ip"])))
            rows[net].append(row)
            continue
        if d.get("always"):
            n = missed.get(d["name"], 0) + (1 if fresh else 0)
            now_missed[d["name"]] = n
            row["state"] = "gone"
            if n >= 2:
                look.append(("check", d["name"] + " was not seen", "Expected on %s. Missed %d readings in a row." % (on_net[d["net"]], n)))
        row["note"] = row["note"] or "not seen"
        rows[d["net"]].append(row)
    unnamed = 0
    for mac, (net, ip) in here.items():
        if mac in used:
            continue
        mk = maker(mac)
        label = plan["hints"].get(mac) or rep["names"].get(mac) or (mk + " device" if mk not in ("private address", "unknown maker") else "Unknown device")
        rows[net].append({"name": label, "ip": ip, "maker": mk, "cable": False, "note": "not named yet", "state": "new"})
        if next(n for n in nets if n["id"] == net).get("upstream"):
            unnamed += 1
        else:
            look.append(("check", "New device on %s: %s" % (on_net[net], label), "At %s. Tell Claude what it is." % ip))
    if unnamed:
        up = next(n["name"] for n in nets if n.get("upstream"))
        look.append(("check", "%s: %d device%s no name yet" % (up, unnamed, " has" if unnamed == 1 else "s have"), "Tell Claude what they are, and the page will name them."))
    if fresh:
        write("missed.json", json.dumps(now_missed))
    order = {"moved": 0, "gone": 1, "new": 2, "ok": 3, "away": 4}
    for k in rows:
        rows[k].sort(key=lambda r: (order[r["state"]], [int(x) for x in r["ip"].split(".")] if r["ip"] else [999], r["name"]))

    health = []
    for x in plan["expect"]:
        got = rep["facts"].get(x["fact"], "no answer")
        ok = got == x["want"]
        health.append((ok, x["label"], "" if ok else "Expected %s, the router says %s" % (x["want"], got)))
    for n in nets:
        if n.get("ssid") and not n.get("upstream"):
            ok = n["ssid"] in rep["ssids"]
            health.append((ok, "Wi-Fi %s is on air" % n["ssid"], "" if ok else "The router does not send this name"))
    tail = reading.get("tailnet") or []
    t = plan["tailnet"].get("router")
    if t:
        me = next((x for x in tail if x["id"] == t), None)
        ok = bool(me and me["on"])
        health.append((ok, "The router is on Tailscale", "" if ok else "Not online there"))
    return rows, look, health, tail


# ---------- 4. The page ----------
def node(i, x, y, w, h, title, subs, color, pip="", go=""):
    link = ' data-go="%s" tabindex="0" role="link"' % go if go else ""
    s = '<g class="node" id="n-%s"%s><title>%s</title><rect class="box" x="%d" y="%d" width="%d" height="%d" rx="9"/>' % (i, link, e(title), x, y, w, h)
    s += '<rect x="%d" y="%d" width="5" height="%d" rx="2.5" fill="var(--%s)"/><text class="t" x="%d" y="%d">%s</text>' % (x, y, h, color, x + 14, y + 21, e(title))
    for j, z in enumerate(z for z in subs if z):
        s += '<text class="s" x="%d" y="%d">%s</text>' % (x + 14, y + 40 + j * 15, e(z))
    if pip:
        s += '<circle cx="%d" cy="%d" r="5" fill="var(--%s)"/>' % (x + w - 14, y + 16, pip)
    return s + "</g>"


def line(d, color="slate", dash=False):
    return '<path class="edge" d="%s" stroke="var(--%s)"%s/>' % (d, color, ' stroke-dasharray="6 5"' if dash else "")


def plural(n, word):
    return "%d %s%s" % (n, word, "" if n == 1 else "s")


def picture(plan, rows, health, tail, fw):
    up = next(n for n in plan["networks"] if n.get("upstream"))
    inner = [n for n in plan["networks"] if not n.get("upstream")]
    pip = {n["id"]: "decide" if any(r["state"] == "moved" for r in rows[n["id"]]) else
           "check" if any(r["state"] in ("gone", "new") for r in rows[n["id"]]) else "ok" for n in plan["networks"]}
    count = {k: sum(1 for r in v if r["ip"]) for k, v in rows.items()}
    good = sum(1 for h in health if h[0])
    main, rt, sw = plan["router"].get("upstream") or {}, plan["router"], plan["router"].get("switch")
    s = ['<rect class="zone sandz" x="16" y="196" width="388" height="372" rx="14"/><text class="zt" x="34" y="222">%s · %s.x</text>' % (e(up["name"]), e(up["net"])),
         '<rect class="zone tealz" x="424" y="196" width="760" height="372" rx="14"/><text class="zt" x="442" y="222">Behind the %s</text>' % e(rt.get("name", "router")),
         line("M330,56 V88"), line("M330,154 V196"), line("M430,121 H640 V240"), line("M640,320 V392"),
         line("M920,120 H700 V240", "blue", True), '<text class="el" x="752" y="112">Tailscale</text>']
    w = min(164, int((728 - 12 * (len(inner) - 1)) / max(1, len(inner))))
    step = w + (728 - w * len(inner)) / max(1, len(inner) - 1) if len(inner) > 1 else 0
    mid = [int(442 + i * step + w / 2) for i in range(len(inner))]
    if mid:
        s.append(line("M%d,392 H%d" % (min(mid + [640]), max(mid + [640]))))
        s += [line("M%d,392 V420" % x, n["color"]) for x, n in zip(mid, inner)]
    s.append(node("internet", 230, 16, 200, 40, "Internet", [], "slate"))
    s.append(node("upstream", 230, 88, 200, 66, main.get("name", "Main router"), [main.get("sub")], "slate", "", up["id"]))
    on = sum(1 for t in tail if t["on"])
    s.append(node("tail", 920, 40, 264, 96, "Tailscale network", ["%d of %s online" % (on, plural(len(tail), "device")), "Private access from anywhere", "Mullvad: allowed on %s" % plural(len(plan["tailnet"].get("mullvad") or []), "device")], "blue", "ok" if tail else "check", "tailnet"))
    s.append(node("router", 500, 240, 280, 80, rt.get("name", "Router"), ["%s · firmware %s" % (rt.get("address"), fw), "%d of %s passed" % (good, plural(len(health), "check"))], "teal", "ok" if good == len(health) else "decide", "health"))
    if sw:
        s.insert(8, line("M780,280 H890"))
        s.append(node("switch", 890, 240, 200, 80, sw.get("name", "Switch"), [sw.get("sub"), sw.get("note")], "slate"))
    for i, n in enumerate(inner):
        k = n["id"]
        s.append(node(k, int(442 + i * step), 420, w, 124, n["name"], [n.get("ssid"), "%s.x%s" % (n["net"], " · VLAN %s" % n["vlan"] if n.get("vlan") else ""), plural(count[k], "device") + " here", "All in place" if pip[k] == "ok" else "Needs a look"], n["color"], pip[k], k))
    for i, x in enumerate(plan["house_wifi"][:5]):
        s.append(node("wifi%d" % i, 34, 240 + 61 * i, 168, 54, x.get("ssid", ""), ["%s Wi-Fi" % x.get("maker", "")], "sand", "", "wifi"))
    s.append(node(up["id"], 218, 240, 168, 100, "Devices", [plural(count[up["id"]], "device") + " seen", "All in place" if pip[up["id"]] == "ok" else "Needs a look"], "sand", pip[up["id"]], up["id"]))
    return '<svg viewBox="0 0 1200 584" class="map" role="img" aria-label="The internet, the main router, the %s and its networks">%s</svg>' % (e(rt.get("name", "router")), "".join(s))


def stamp(t):
    return datetime.datetime.fromtimestamp(t).strftime("%Y-%m-%d %H:%M")


def items(rows):
    return "".join('<li><span class="pip" style="background:var(--%s)"></span><div><b>%s</b><span>%s</span></div></li>' % (c, e(a), e(b)) for c, a, b in rows)


def table(head, rows):
    out = "<thead><tr>%s</tr></thead><tbody>" % "".join("<th>%s</th>" % e(h) for h in head)
    for r in rows:
        out += "<tr>%s</tr>" % "".join("<td%s>%s</td>" % (' data-h="%s"' % e(h) if i else "", c) for i, (h, c) in enumerate(zip(head, r)))
    return out + "</tbody>"


def build_page(plan, reading, rows, look, health, tail, notes):
    with open(TEMPLATE, encoding="utf-8") as f:
        page = f.read()
    with open(FONTS, encoding="utf-8") as f:
        m = re.search(r"/\* fonts:start.*?fonts:end \*/", f.read(), re.S)
    fw = reading["report"]["facts"]["firmware"]
    total = sum(1 for v in rows.values() for r in v if r["ip"])
    good = sum(1 for h in health if h[0])
    on = sum(1 for t in tail if t["on"])
    strip = "".join('<a href="#%s" class="st%s"><b>%s</b><span>%s</span></a>' % x for x in (
        ("look", " warnst" if look else "", len(look), "needs a look" if len(look) == 1 else "need a look"),
        ("nets", "", total, "devices seen"), ("health", "" if good == len(health) else " warnst", "%d/%d" % (good, len(health)), "router checks"),
        ("tailnet", "", "%d/%d" % (on, len(tail)), "Tailscale online")))
    label = {"ok": "In place", "moved": "On another network", "gone": "Expected, not seen", "away": "Away or off", "new": "No name yet"}
    cards = ""
    for n in plan["networks"]:
        k = n["id"]
        lis = ""
        for r in rows[k]:
            lis += '<li class="d %s"><span class="pip" title="%s"></span><span class="dn"><b>%s</b>%s</span><span class="di"><code>%s</code>%s<small>%s</small></span></li>' % (
                r["state"], label[r["state"]], e(r["name"]), '<span class="nt">%s</span>' % e(r["note"]) if r["note"] else "", e(r["ip"] or "–"),
                '<span class="w">cable</span>' if r["cable"] else "", e(r["maker"]))
        cards += '<article class="card netc%s" id="%s" style="--c:var(--%s)"><h3>%s<span class="ct">%d here</span></h3><p class="sub"><code>%s.x</code>%s%s</p><p class="pur">%s</p><ul class="devs">%s</ul></article>' % (
            " wide" if n.get("upstream") else "", k, n["color"], e(n["name"]), sum(1 for r in rows[k] if r["ip"]), e(n["net"]),
            " · VLAN %s" % e(n["vlan"]) if n.get("vlan") else "", " · Wi-Fi: %s" % e(n["ssid"]) if n.get("ssid") else "", e(n.get("purpose", "")), lis or '<li class="hint">Nothing connected</li>')

    def cell(v):
        v = {True: "yes", False: "no"}.get(v, v)
        return {"yes": '<span class="yes">Yes</span>', "no": '<span class="no">No</span>', "gap": '<span class="part">Yes, to be closed</span>'}.get(v, '<span class="part">%s</span>' % e(v))
    acc = plan["access"]
    access = table(acc["head"], [["<b>%s</b>" % e(r[0])] + [cell(v) for v in r[1:]] for r in acc["rows"]])
    names, allowed = plan["tailnet"].get("names") or {}, plan["tailnet"].get("mullvad") or []
    trs = []
    for t in sorted(tail, key=lambda t: (not t["on"], t["id"])):
        role = (["Offers an exit node"] if t["exit"] else []) + (["Opens " + " and ".join(t["routes"])] if t["routes"] else [])
        trs.append(["<b>%s</b><br><small>%s · %s</small>" % (e(names.get(t["id"], t["id"])), e(t["id"]), e(t["os"])),
                    '<span class="yes">Online</span>' if t["on"] else '<span class="no">Last seen %s</span>' % e(t["last"]),
                    "<code>%s</code>" % e(t["ip"]), "Allowed" if t["id"] in allowed else "–", e(", ".join(role) or "–")])
    dns = "".join('<div class="dnsr"><b>%s</b><span class="chain">%s</span></div>' % (e(d["who"]), "<i>→</i>".join("<span>%s</span>" % e(x) for x in d["path"])) for d in plan["dns"])
    seen = {m for _, _, m in reading["report"]["seen"]}
    wifi = table(["Name", "Maker", "Its wired side", "Note"], [["<b>%s</b>" % e(x.get("ssid")), e(x.get("maker", "–")),
                 ("–" if not x.get("macs") else '<span class="yes">Answers</span>' if any(m in seen for m in x["macs"]) else '<span class="no">Not seen</span>'), e(x.get("note") or "–")] for x in plan["house_wifi"]])
    hl = [("ok" if ok else "decide", a, b) for ok, a, b in health] + [("decide", "Known gap", str(g)) for g in plan["gaps"]]
    hl.sort(key=lambda x: x[0] == "ok")
    parts = {"FONTS": m.group(0) if m else "", "TITLE": e(plan["page"].get("title", "Network Map")),
             "WHEN": "Read from the router at %s. Plan last reviewed on %s." % (stamp(reading["report_at"]), e(plan["page"].get("reviewed", "?"))),
             "NOTES": "".join('<p class="old">%s</p>' % e(n) for n in notes), "STRIP": strip, "PICTURE": picture(plan, rows, health, tail, fw),
             "LOOK": items(look) or '<li class="hint">Nothing. The plan and the network agree.</li>', "HEALTH": items(hl), "NETS": cards, "ACCESS": access,
             "TAILNET": table(["Device", "State", "Address", "Mullvad", "Role"], trs), "DNS": dns, "WIFI": wifi}
    page = re.sub(r"\{\{([A-Z]+)\}\}", lambda m: parts.get(m[1], m[0]), page)
    for n in plan["networks"]:
        if 'id="%s"' % n["id"] not in page:
            raise Problem("the built page is missing the network " + n["id"])
    if re.search(r"\{\{[A-Z]+\}\}", page) or not page.rstrip().endswith("</html>") or not 1024 < len(page) < 5000000:
        raise Problem("the built page is damaged or has an odd size (%d)" % len(page))
    return page


def main():
    if not os.path.isfile(INV):
        print("network off (no plan)")
        return 0
    if sys.argv[1:] == ["--check"]:
        read_plan()
        print("network plan OK")
        return 0
    os.makedirs(STATE, mode=0o700, exist_ok=True)
    os.makedirs(SITE, exist_ok=True)
    if not ENV.get("NM_REPORT_CMD") and not os.path.isfile(KEY) and not os.path.exists(path("reading.json")):
        read_plan()
        print("network off (no router key)")
        return 0
    plan = read_plan()
    reading, fresh, tail_fresh = take_reading(plan)
    rows, look, health, tail = compare(plan, reading, fresh)
    newest, fw = newest_firmware(plan), reading["report"]["facts"]["firmware"]
    if newest and version(newest) > version(fw):
        look.insert(0, ("decide", "Newer firmware: " + newest, "The router has %s. Ask Claude to read the notes first." % fw))
    notes, rc, tell = [], 0, []
    if not fresh:
        rc = 3
        notes.append("The router did not answer. The device list is from %s." % stamp(reading["report_at"]))
        tell.append("router reading is old")
    if not tail_fresh:
        rc = 3
        notes.append("Tailscale did not answer. Its list is " + ("from %s." % stamp(reading["tailnet_at"]) if reading.get("tailnet_at") else "empty."))
        tell.append("tailscale reading is old")
    n = 0 if fresh and tail_fresh else load("quiet.json", 0) + 1
    if n == 2:
        notify("Network map", "No reading twice in a row: " + ", ".join(tell))
    write("quiet.json", json.dumps(n))
    bad = [a for ok, a, _ in health if not ok]
    new = [a for a in bad if a not in load("failing.json", [])]
    if bad:
        rc = 3
    if new:
        notify("Network map", "Router check failed: " + "; ".join(new[:3]))
    write("failing.json", json.dumps(bad))
    page = build_page(plan, reading, rows, look, health, tail, notes)
    live, tmp = os.path.join(SITE, "index.html"), os.path.join(SITE, ".index.tmp")
    with open(tmp, "w", encoding="utf-8") as f:
        f.write(page)
    if os.path.exists(live):
        shutil.copy2(live, os.path.join(SITE, "index.prev.html"))
    os.replace(tmp, live)
    if read("last.fail"):
        write("last.fail", "")
    print("network rebuilt look=%d router=%d/%d%s" % (len(look), len(health) - len(bad), len(health), "".join(" ; " + t for t in tell)))
    return rc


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
            notify("Network map build failed", why + ". The old page stays live.")
        write("last.fail", why)
    print("network FAIL %s (old page kept)" % why)
    return 1


if __name__ == "__main__":
    sys.exit(guarded())
