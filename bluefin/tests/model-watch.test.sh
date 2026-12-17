#!/usr/bin/env bash
# Tests model-watch.py offline, with made-up model lists and a stand-in for notify-send.
# It never calls an AI model and never touches Hermes. Usage: bluefin/tests/model-watch.test.sh
set -uo pipefail
S=$(readlink -f "$(dirname "$0")/../scripts/model-watch.py")
T=$(mktemp -d); trap 'rm -r "$T"' EXIT
bad=0
export PYTHONDONTWRITEBYTECODE=1
mkdir -p "$T/bin" "$T/hermes/cron"
printf '#!/usr/bin/env bash\necho "$*" >> "%s/notices"\n' "$T" > "$T/bin/notify-send"
chmod +x "$T/bin/notify-send"
export PATH=$T/bin:$PATH HERMES_HOME=$T/hermes MW_AICHAT=$T/aichat.yaml MW_OUT=$T/out
export MW_STATE=$T/state.json MW_CATALOG=$T/catalog.json MW_GATEWAY=$T/gateway.json MW_CLAUDE=/bin/false
printf 'delegation:\n  model: a/x-v4.1-flash-1017\nauxiliary:\n  vision:\n    model: ""\n  titles:\n    model: a/x-v4.1-flash-1017\n' > "$T/hermes/config.yaml"
echo '{"jobs": [{"id": "1", "model": "a/x-v4.1-flash-1017"}, {"id": "2", "model": null}]}' > "$T/hermes/cron/jobs.json"
printf 'clients:\n  - name: ollama\n    models:\n      - name: local/ignored-1\n  - name: openrouter\n    models:\n      - name: z/glm-5.2\n' > "$T/aichat.yaml"
# m NAME DATE PRICE_IN [EXTRA]: one line of a model list
m() { printf '{"id": "%s", "created": %s, "pricing": {"prompt": "%s", "completion": "0.000001"}%s}' "$1" "$(date -u -d "$2 12:00" +%s)" "$3" "${4:-}"; }
list() { local IFS=,; printf '{"data": [%s]}' "$*"; }
old=$(m a/x-v4.1-flash-1017 2026-10-17 0.0000003); glm=$(m z/glm-5.2 2026-06-16 0.0000006)
# t NAME TEXT [NOT_TEXT]: dry run must print TEXT (and not NOT_TEXT)
t() {
  local out; out=$("$S" watch --dry-run 2>&1)
  if [[ "$out" == *"$2"* ]] && { [ -z "${3:-}" ] || [[ "$out" != *"$3"* ]]; }; then echo "ok    $1"
  else echo "FAIL  $1: $out"; bad=$((bad + 1)); fi
}
export MW_TODAY=2026-12-25
list "$old" "$glm" > "$T/gateway.json"
list "$old" "$glm" > "$T/catalog.json";                                                  t "up to date" "nothing new" "newer"
new=$(m a/x-v4.1-flash-1214 2026-12-14 0.0000003)
list "$old" "$new" "$glm" > "$T/catalog.json";                                           t "new version, not in the gateway" "Not in the gateway yet"
list "$old" "$new" "$glm" > "$T/gateway.json";                                           t "new version, ready" "Would report: a/x-v4.1-flash-1214 can replace a/x-v4.1-flash-1017 in Hermes"
MW_TODAY=2026-12-17                                                                      t "new version, too fresh" "Waiting until it is 7 days old" "can replace"
list "$old" "$(m a/x-v4.1-flash-1017-fast 2026-11-01 0.0000006)" "$(m a/x-v4.1-flash-1214:batch 2026-12-14 0.0000001)" "$(m a/x-v4.1-pro-1214 2026-12-14 0.000001)" "$glm" > "$T/catalog.json"
t "other variants do not count" "nothing new" "newer"
list "$old" "$glm" "$(m z/glm-5.3 2026-08-18 0.00000007)" "$(m z/glm-5.3-prime 2026-09-18 0.000001)" "$(m z/glm-5.10 2026-11-18 0.0000005)" > "$T/catalog.json"
t "new generation, 5.10 is newer than 5.3" "newer generation \`z/glm-5.10\`"
list "$old" "$glm" "$(m a/x-v5-flash 2026-12-01 0.0000003)" > "$T/catalog.json";         t "new main version" "newer generation \`a/x-v5-flash\`"
list "$old" "$new" "$(m a/x-v5-flash 2026-12-15 0.0000003)" "$glm" > "$T/catalog.json";  t "the smaller step comes first" "newer version \`a/x-v4.1-flash-1214\`"
list "$old" > "$T/catalog.json";                                                         t "model is gone" "no longer in the model list"
list "$(m a/x-v4.1-flash-1017 2026-10-17 0.0000003 ', "expiration_date": "2027-01-31"')" "$glm" > "$T/catalog.json"
t "model has an end date" "ends on 2027-01-31"

# Full runs: report, log, notice, price memory. Both models are up to date, so there is no trial.
list "$old" "$glm" > "$T/catalog.json"; list "$old" "$glm" > "$T/gateway.json"
ok() { if eval "$2"; then echo "ok    $1"; else echo "FAIL  $1"; bad=$((bad + 1)); fi; }
"$S" watch > /dev/null 2>&1
ok "quiet week: OK in the log, no notice" 'grep -q " OK 2 models checked" "$T"/out/model-watch-*.log && [ ! -e "$T/notices" ]'
list "$(m a/x-v4.1-flash-1017 2026-10-17 0.0000009)" "$glm" > "$T/gateway.json"; "$S" watch > /dev/null 2>&1
ok "higher price: WARN and a notice" 'tail -n 1 "$T"/out/model-watch-*.log | grep -q " WARN .*more expensive" && grep -q expensive "$T/notices"'
list "$old" "$glm" "$(m z/glm-5.3 2026-08-18 0.00000007)" > "$T/catalog.json"; "$S" watch > /dev/null 2>&1
ok "news for aichat: NEW" 'tail -n 1 "$T"/out/model-watch-*.log | grep -q " NEW .*z/glm-5.3"'
"$S" watch > /dev/null 2>&1
ok "the same news is reported once" 'tail -n 1 "$T"/out/model-watch-*.log | grep -q " OK "'
echo broken > "$T/catalog.json"; "$S" watch > /dev/null 2>&1 && bad=$((bad + 1))
ok "broken list: FAIL in the log, exit 1" ' tail -n 1 "$T"/out/model-watch-*.log | grep -q " FAIL "'

# The block of health-check.sh between the two markers, fed with made-up logs.
block=$(sed -n '/^# model-watch: start/,/^# model-watch: end/p' "$(dirname "$S")/health-check.sh")
[ -n "$block" ] || { echo "FAIL  markers not found in health-check.sh"; bad=$((bad + 1)); }
# h NAME LOG_LINE AGE_HOURS TEXT: TEXT must be in "Needs you"; an empty TEXT means nothing may be there.
h() {
  local NEEDS="" OUT_DIR=$T/hc AGE=$3; mkdir -p "$OUT_DIR"; echo "$2" > "$OUT_DIR/model-watch-x.log"
  need() { NEEDS="$NEEDS$1"; }; age_hours() { echo "$AGE"; }
  eval "$block"
  if { [ -z "$4" ] && [ -z "$NEEDS" ]; } || { [ -n "$4" ] && [[ "$NEEDS" == *"$4"* ]]; }; then echo "ok    report: $1"
  else echo "FAIL  report: $1: $NEEDS"; bad=$((bad + 1)); fi
}
h "OK is quiet"      "2026-12-21T12:00:00-0500 OK 3 models checked" 20 ""
h "NEW needs you"    "2026-12-21T12:00:00-0500 NEW ASK: a to b" 20 "your decision:** ASK: a to b"
h "FAIL needs you"   "2026-12-21T12:00:00-0500 FAIL URLError" 20 "failed:** URLError"
h "not running"      "2026-12-01T12:00:00-0500 OK 3 models checked" 300 "last ran 300h ago"

# The rules, the checks and the trial, with a stand-in for the AI models.
/usr/bin/python3 - "$S" <<'P' || bad=$((bad + 1))
import importlib.util, json, sys
spec = importlib.util.spec_from_file_location("mw", sys.argv[1]); mw = importlib.util.module_from_spec(spec); spec.loader.exec_module(mw)
bad = 0
def ok(name, good):
    global bad
    print("ok   " if good else "FAIL ", name); bad += not good
d = lambda *a: mw.decide(*a)[0]
ok("better and the same cost: switch", d("version", .8, .9, 1, 4, 0) == "SWITCH")
ok("equal and $1 more: switch", d("version", .9, .9, 3, 3, 1.0) == "SWITCH")
ok("better but $1.50 more: ask", d("version", .8, .9, 1, 4, 1.5) == "ASK")
ok("new generation: ask", d("generation", .8, .9, 1, 4, -1) == "ASK")
ok("more failed checks: stay", d("version", .9, .8, 1, 4, -1) == "STAY")
ok("Claude prefers the old one: stay", d("version", .9, .9, 4, 1, -1) == "STAY")
ok("tool answer, right", all(mw.check_tools("x\n**RESULT: alpha=Ines, delta=Mei, echo=Raj; free=347**", "").values()))
ok("tool answer, wrong", not any(mw.check_tools("RESULT: alpha=Ines, delta=Mei; free=347", "").values()))
feed = "IN WINDOW: v1.2.3 URL: https://x.org/releases/tag/v1.2.3"
good = "SECURITY none\nAI TOOLS\n- v1.2.3 https://x.org/releases/tag/v1.2.3\nSTUDY QUESTION q\nANSWER a"
ok("brief, right", all(mw.check_brief(good, feed).values()))
ok("brief, invented link and version", sum(mw.check_brief(good.replace("1.2.3", "9.9.9"), feed).values()) == 2)
ok("every fact is in the test log", all(f in mw.long_log() for f in mw.FACTS))
class Fake:
    """old: fails the tool task. new: right. Each call costs 0.01."""
    def __init__(self, url): self.spent = 0
    def run(self, model, prompt, tools=False):
        self.spent += .01
        text = ("RESULT: alpha=Ines, delta=Mei, echo=Raj; free=347" if model == "n" else "no idea") if tools else " ".join(mw.FACTS)
        return {"text": text, "cost": .01, "sent": 100, "tokens": 5, "seconds": 1}
mw.Runner, mw.judge, mw.brief_case, mw.month_tokens = Fake, lambda *a: "tie", lambda: None, lambda *a: (10**6, 10**7, 10**6)
use = (10**6, 2 * 10**7, 10**6)  # $1 input, $1 cached, $2 output at these prices
ok("month cost: real use", abs(mw.month_cost(use, (1, 2)) - 4) < 1e-9)
ok("month cost: twice the output adds only the output part", abs(mw.month_cost(use, (1, 2), 1, 2) - 6) < 1e-9)
t = mw.trial("o", "n", "version", "", {}); text = "\n".join(mw.trial_report(t))
ok("whole trial: switch, with the reasons", t["verdict"] == "SWITCH" and "Multi-tool task, o: right answer" in text and t["extra"] == 0)
class Broken(Fake):
    def run(self, model, prompt, tools=False):
        if model == "n": raise OSError("HTTP Error 400")
        return Fake.run(self, model, prompt, tools)
mw.Runner = Broken
ok("new model refuses the settings: no switch", mw.trial("o", "n", "version", "", {})["verdict"] != "SWITCH")
class Dear(Fake):
    def run(self, model, prompt, tools=False):
        if self.spent >= .05: raise mw.Budget("limit")
        return Fake.run(self, model, prompt, tools)
mw.Runner = Dear
ok("cost limit reached: ask", mw.trial("o", "n", "version", "", {})["verdict"] == "ASK")
sys.exit(1 if bad else 0)
P
[ "$bad" = 0 ] && echo "All tests passed." || { echo "$bad test(s) failed."; exit 1; }
