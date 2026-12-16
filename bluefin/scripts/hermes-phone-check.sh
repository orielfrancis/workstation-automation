#!/usr/bin/env bash
# hermes-phone-check.sh: can the phones reach Hermes, and only with a sign-in? (READ-ONLY)
# Install location: ~/ai/sysadmin/health/hermes-phone-check.sh
# Run by:           health-check.sh (daily 04:45). By hand: the same path, no arguments.
# The phones use Tailscale Serve: HTTPS on port 443, passed to the Hermes gateway on 127.0.0.1.
# The address comes from webapp.public_url in ~/.hermes/config.yaml, so no name is stored here.
# It prints one line and changes nothing:
#   OK    the address answers and refuses a visitor without a sign-in (exit 0)
#   OFF   no address is set in Hermes, so phone access is not in use (exit 0)
#   FAIL  what is wrong, and what to do (exit 1)
set -uo pipefail
CONFIG="${HERMES_HOME:-$HOME/.hermes}/config.yaml"
TRIES="${HPC_TRIES:-3}"   # a gateway restart takes about 25 seconds, so try again before failing
WAIT="${HPC_WAIT:-20}"    # seconds between tries
fail() { echo "FAIL  $1"; exit 1; }

[ -r "$CONFIG" ] || fail "Cannot read the Hermes settings ($CONFIG)."
command -v jq >/dev/null || fail "jq is not installed, so the Tailscale settings were not checked."

# Only the public_url line inside the webapp: block; dashboard: has a key with the same name.
url=$(awk '/^webapp:/ {w = 1; next} /^[^ #]/ {w = 0} w && $1 == "public_url:" {print $2; exit}' "$CONFIG" | tr -d "\"'")
[ -n "$url" ] || { echo "OFF   Phone access is not in use (Hermes has no webapp.public_url)."; exit 0; }
port=$(awk '/^webapp:/ {w = 1; next} /^[^ #]/ {w = 0} w && $1 == "port:" {print $2; exit}' "$CONFIG")
port=${port:-9120}

serve=$(tailscale serve status --json 2>/dev/null) || fail "Tailscale does not answer. Check: tailscale status"
[ -n "$serve" ] || serve='{}'
# Funnel would open the sign-in page to the whole internet. Report it before anything else.
if printf '%s' "$serve" | jq -e '[.AllowFunnel // {} | .[]] | any' >/dev/null 2>&1; then
  fail "OPEN TO THE INTERNET: Tailscale Funnel is on. Turn it off: tailscale funnel reset"
fi
host=${url#*://}; host=${host%%/*}; case "$host" in *:*) ;; *) host="$host:443" ;; esac
proxy=$(printf '%s' "$serve" | jq -r --arg h "$host" '.Web[$h].Handlers["/"].Proxy // empty' 2>/dev/null)
case "$proxy" in
  "http://127.0.0.1:$port"|"http://localhost:$port") ;;
  "") fail "Tailscale Serve is off, so the phones cannot reach Hermes. Turn it on: tailscale serve --bg $port" ;;
  *)  fail "Tailscale Serve passes the address to $proxy, not to Hermes on port $port. Check: tailscale serve status" ;;
esac

# Ask for the chat list without a sign-in. Hermes must refuse (401).
code=000
for ((i = 1; i <= TRIES; i++)); do
  code=$(curl -s -o /dev/null -m 15 -w '%{http_code}' "$url/api/sessions" 2>/dev/null)
  case "$code" in 401) break ;; 200) break ;; esac
  [ "$i" -lt "$TRIES" ] && sleep "$WAIT"
done
case "$code" in
  401) echo "OK    The phone address answers and refuses visitors without a sign-in."; exit 0 ;;
  200) fail "NO SIGN-IN NEEDED: Hermes shows chats to every Tailscale device. Close it: tailscale serve --https=443 off" ;;
  000|"") fail "The phone address does not answer. Check: hermes gateway status" ;;
  *)   fail "The phone address gives an unexpected answer (HTTP $code). Check: hermes gateway status" ;;
esac
