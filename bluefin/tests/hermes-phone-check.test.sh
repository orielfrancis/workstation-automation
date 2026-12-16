#!/usr/bin/env bash
# Tests hermes-phone-check.sh with stand-ins for tailscale and curl, and the "Needs you" part of
# health-check.sh. It never touches Tailscale or Hermes. Usage: bluefin/tests/hermes-phone-check.test.sh
set -uo pipefail
D=$(readlink -f "$(dirname "$0")/../scripts")
T=$(mktemp -d); trap 'rm -r "$T"' EXIT
bad=0
mkdir -p "$T/bin" "$T/hermes"
printf '#!/usr/bin/env bash\n[ -z "${TS_DOWN:-}" ] || exit 1\ncat "%s/serve.json"\n' "$T" > "$T/bin/tailscale"
# Gives one answer per call from CODES; the last one repeats.
cat > "$T/bin/curl" <<'F'
#!/usr/bin/env bash
echo "${*: -1}" >> "$CALLS"
n=$(wc -l < "$CALLS"); read -ra c <<< "$CODES"
[ "$n" -gt "${#c[@]}" ] && n=${#c[@]}
printf '%s' "${c[$((n - 1))]}"
F
chmod +x "$T"/bin/*
export PATH=$T/bin:$PATH HERMES_HOME=$T/hermes HPC_WAIT=0 CALLS=$T/calls CODES=401
U=https://laptop.example.ts.net
config() { printf 'dashboard:\n  public_url: "https://wrong.example"\nwebapp:\n  enabled: true\n  port: 9119\n%s' "$1" > "$T/hermes/config.yaml"; }
serve() { printf '{"Web":{"laptop.example.ts.net:443":{"Handlers":{"/":{"Proxy":"%s"}}}}%s}' "$1" "${2:-}" > "$T/serve.json"; }
good() { config "  public_url: $U"$'\n'; serve http://127.0.0.1:9119; }
# t NAME EXIT TEXT: run the check, compare the exit code, look for TEXT, and allow one line only.
t() {
  local out rc; : > "$CALLS"
  out=$("$D/hermes-phone-check.sh" 2>&1); rc=$?
  if [ "$rc" = "$2" ] && [[ "$out" == *"$3"* ]] && [ "$(wc -l <<< "$out")" = 1 ]; then echo "ok    $1"
  else echo "FAIL  $1 (exit $rc): $out"; bad=$((bad + 1)); fi
}
good;                                         t "healthy" 0 "OK    "
grep -qx "$U/api/sessions" "$CALLS" || { echo "FAIL  asked the wrong address"; bad=$((bad + 1)); }
config "  public_url: '$U'"$'\n';             t "quoted address" 0 "OK    "
good; CODES="000 502 401"                     t "recovers during a restart" 0 "OK    "
good; CODES=000                               t "no answer" 1 "does not answer"
good; CODES=502                               t "unexpected answer" 1 "HTTP 502"
good; CODES=200                               t "no sign-in needed" 1 "NO SIGN-IN NEEDED"
config "";                                    t "not in use (ignores dashboard.public_url)" 0 "OFF   "
good; echo '{}' > "$T/serve.json";            t "Serve off" 1 "Serve is off"
good; : > "$T/serve.json";                    t "Serve gives no text" 1 "Serve is off"
good; serve http://127.0.0.1:3000;            t "Serve points elsewhere" 1 "not to Hermes"
good; serve http://127.0.0.1:9119 ',"AllowFunnel":{"laptop.example.ts.net:443":true}'
                                              t "Funnel on" 1 "OPEN TO THE INTERNET"
good; TS_DOWN=1                               t "Tailscale down" 1 "Tailscale does not answer"
mv "$T/hermes/config.yaml" "$T/away";         t "no settings file" 1 "Cannot read"

# The block of health-check.sh between the two markers, fed with a made-up raw file.
block=$(sed -n '/^# hermes-phone: start/,/^# hermes-phone: end/p' "$D/health-check.sh")
h() {
  local NEEDS="" RAW=$T/raw; need() { NEEDS="$NEEDS$1"; }
  printf '\n===== Hermes phone access =====\n%s\n===== Next =====\nFAIL  other\n' "$2" > "$RAW"
  eval "$block"
  if { [ -z "$3" ] && [ -z "$NEEDS" ]; } || { [ -n "$3" ] && [[ "$NEEDS" == *"$3"* ]]; }; then echo "ok    report: $1"
  else echo "FAIL  report: $1: $NEEDS"; bad=$((bad + 1)); fi
}
[ -n "$block" ] || { echo "FAIL  markers not found in health-check.sh"; bad=$((bad + 1)); }
h "OK is quiet"          "OK    fine" ""
h "OFF is quiet"         "OFF   not in use" ""
h "FAIL needs you"       "FAIL  Serve is off"$'\n'"(exit code 1)" "Serve is off"
h "no result needs you"  "(exit code 124)" "did not finish"
echo; if [ "$bad" = 0 ]; then echo "All tests passed"; else echo "$bad failed"; exit 1; fi
