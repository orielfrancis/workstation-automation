#!/usr/bin/env bash
# laptop-firewall.sh - give each network of the laptop its own firewall zone (firewalld).
#
#   home     the main home network (Ethernet dock, main Wi-Fi): only the services in HOME_* below
#   trusted  Tailscale: everything, as before
#   public   every other network, for example a hotel: only device discovery (the default)
#
# Usage: laptop-firewall check         show PASS or FAIL for each point; changes nothing
#        sudo laptop-firewall apply    save the old state, start an undo timer, change, test
#        sudo laptop-firewall keep     stop the undo timer: the change stays
#        sudo laptop-firewall undo     put the old state back
#
# If nobody runs "keep" within UNDO_MIN minutes after "apply", the old state comes back by itself.
# Install it as root (README "Laptop firewall"), so that root never runs a file a user can change.
set -euo pipefail

HOME_PROFILES=("Wired connection 1")                 # NetworkManager name of the Ethernet dock
EXTRA=${LF_EXTRA:-/etc/laptop-firewall.profiles}     # more names, for example the main Wi-Fi: one per line
HOME_SERVICES=(ssh samba-client mdns dhcpv6-client syncthing kdeconnect steam-streaming steam-lan-transfer)
HOME_PORTS=()                                        # none: T3 Code (3773) is for Tailscale only
PUBLIC_SERVICES=(mdns dhcpv6-client)
TS_IF=tailscale0
UNDO_MIN=10
CONF=${LF_CONF:-/etc/firewalld}
STATE=${LF_STATE:-/var/lib/laptop-firewall}
TIMER=laptop-firewall-undo

die() { echo "STOP: $*" >&2; exit 1; }
root() { [[ ${LF_TEST:-} == 1 || $EUID -eq 0 ]] || die "run this with sudo"; }
words() { tr ' ' '\n' | sed '/^$/d' | sort | tr '\n' ' '; }
profile_exists() { nmcli -g connection.id con show "$1" >/dev/null 2>&1; }

if [[ -f $EXTRA ]]; then
  while IFS= read -r line; do [[ -z $line ]] || HOME_PROFILES+=("$line"); done < "$EXTRA"
fi

bad=0
t() { local d=$1; shift; if "$@" >/dev/null 2>&1; then echo "PASS  $d"; else echo "FAIL  $d"; bad=$((bad + 1)); fi; }
same() { [[ $1 == "$2" ]]; }

check() {
  local p dev
  t "firewalld runs" firewall-cmd --state
  t "unknown networks get the public zone" same "$(firewall-cmd --get-default-zone)" public
  t "public: only discovery" same "$(firewall-cmd --zone=public --list-services | words)" "$(echo "${PUBLIC_SERVICES[*]}" | words)"
  t "public: no extra ports" same "$(firewall-cmd --zone=public --list-ports)" ""
  t "home: the planned services" same "$(firewall-cmd --zone=home --list-services | words)" "$(echo "${HOME_SERVICES[*]}" | words)"
  t "home: the planned ports" same "$(firewall-cmd --zone=home --list-ports | words)" "$(echo "${HOME_PORTS[*]}" | words)"
  for p in "${HOME_PROFILES[@]}"; do
    profile_exists "$p" || continue
    t "$p is set to the home zone" same "$(nmcli -g connection.zone con show "$p")" home
    dev=$(nmcli -g GENERAL.DEVICES con show "$p" 2>/dev/null || true)
    [[ -z $dev ]] || t "$dev is in the home zone now" same "$(firewall-cmd --get-zone-of-interface="$dev" 2>/dev/null)" home
  done
  t "Tailscale is in the trusted zone" same "$(firewall-cmd --get-zone-of-interface=$TS_IF 2>/dev/null)" trusted
  t "Tailscale is connected" tailscale status --peers=false
  t "the internet answers" curl -sS -m 8 -o /dev/null https://www.gstatic.com/generate_204
  echo "failed checks: $bad"
  [[ $bad -eq 0 ]]
}

timer_stop() {
  systemctl stop "$TIMER.timer" 2>/dev/null || true
  systemctl reset-failed "$TIMER.service" "$TIMER.timer" 2>/dev/null || true
}

undo() {
  [[ -f $STATE/before/firewalld.conf && -f $STATE/zones.txt ]] || die "no saved state in $STATE"
  local after zone name
  after=$STATE/after-$(date +%Y-%m-%d-%H%M%S)
  cp -a "$CONF" "$after"                      # keep what is there now, for a later look
  find "$CONF" -mindepth 1 -delete
  cp -a "$STATE/before/." "$CONF/"
  restorecon -R "$CONF" 2>/dev/null || true
  while IFS=$'\t' read -r zone name; do
    [[ $zone == - ]] && zone=
    nmcli con mod "$name" connection.zone "$zone" || echo "could not reset the zone of $name" >&2
  done < "$STATE/zones.txt"
  firewall-cmd --reload
  mv "$STATE/before" "$STATE/undone-$(date +%Y-%m-%d-%H%M%S)"
  timer_stop
  logger -t laptop-firewall "undo: the old firewall state is back" || true
  echo "undone: the old firewall state is back"
}

apply() {
  local self p s z
  self=$(readlink -f "$0")
  [[ ${LF_TEST:-} == 1 || $(stat -c '%U %a' "$self") == "root 755" ]] || die "install the script first (README: Laptop firewall)"
  [[ -f $CONF/firewalld.conf ]] || die "$CONF/firewalld.conf not found"
  [[ ! -e $STATE/before ]] || die "already applied. Run undo first, or check."
  for s in "${HOME_SERVICES[@]}"; do firewall-cmd --info-service="$s" >/dev/null || die "firewalld does not know the service $s"; done
  mkdir -p "$STATE"; chmod 700 "$STATE"
  : > "$STATE/zones.txt"
  for p in "${HOME_PROFILES[@]}"; do
    profile_exists "$p" || continue
    z=$(nmcli -g connection.zone con show "$p"); printf '%s\t%s\n' "${z:--}" "$p" >> "$STATE/zones.txt"
  done
  cp -a "$CONF" "$STATE/before"
  systemd-run --quiet --unit="$TIMER" --on-active="${UNDO_MIN}min" "$self" undo \
    || { mv "$STATE/before" "$STATE/unused-$(date +%s)"; die "the undo timer did not start; nothing was changed"; }
  echo "saved the old state; it comes back in $UNDO_MIN minutes unless you run keep"
  trap 'echo "a step failed"; undo; exit 1' ERR

  for s in $(firewall-cmd --permanent --zone=home --list-services); do
    [[ " ${HOME_SERVICES[*]} " == *" $s "* ]] || firewall-cmd -q --permanent --zone=home --remove-service="$s"
  done
  for s in "${HOME_SERVICES[@]}"; do firewall-cmd -q --permanent --zone=home --add-service="$s"; done
  for p in "${HOME_PORTS[@]}"; do firewall-cmd -q --permanent --zone=home --add-port="$p"; done
  for s in $(firewall-cmd --permanent --zone=public --list-services); do
    [[ " ${PUBLIC_SERVICES[*]} " == *" $s "* ]] || firewall-cmd -q --permanent --zone=public --remove-service="$s"
  done
  for s in "${PUBLIC_SERVICES[@]}"; do firewall-cmd -q --permanent --zone=public --add-service="$s"; done
  firewall-cmd -q --permanent --zone=trusted --change-interface="$TS_IF"
  firewall-cmd -q --set-default-zone=public
  firewall-cmd -q --reload
  while IFS=$'\t' read -r _ p; do nmcli con mod "$p" connection.zone home; done < "$STATE/zones.txt"
  trap - ERR
  sleep "${LF_WAIT:-5}"

  if check; then
    logger -t laptop-firewall "apply: changed, waiting for keep" || true
    echo
    echo "Changed. Test from another device now. Then run this within $UNDO_MIN minutes:"
    echo "  sudo laptop-firewall keep"
  else
    echo "a check failed, so the old state comes back now"
    undo; exit 1
  fi
}

keep() {
  [[ -e $STATE/before ]] || die "nothing to keep: the change is not active"
  timer_stop
  if systemctl is-active --quiet "$TIMER.timer"; then die "the undo timer still runs"; fi
  logger -t laptop-firewall "keep: the new firewall state stays" || true
  echo "kept. To go back later: sudo laptop-firewall undo"
}

case ${1:-} in
  check) check ;;
  apply) root; apply ;;
  keep) root; keep ;;
  undo) root; undo ;;
  *) sed -n '2,16p' "$0"; exit 1 ;;
esac
