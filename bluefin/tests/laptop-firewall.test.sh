#!/usr/bin/env bash
# Tests laptop-firewall.sh with stand-ins for firewall-cmd, nmcli, systemd-run and others.
# It never touches the real firewall. Usage: bluefin/tests/laptop-firewall.test.sh
set -uo pipefail
SCRIPT=$(readlink -f "$(dirname "$0")/../scripts/laptop-firewall.sh")
T=$(mktemp -d); trap 'rm -r "$T"' EXIT
bad=0
ok() { local d=$1; shift; if "$@" >/dev/null 2>&1; then echo "ok    $d"; else echo "FAIL  $d"; bad=$((bad + 1)); fi; }
no() { local d=$1; shift; if "$@" >/dev/null 2>&1; then echo "FAIL  $d"; bad=$((bad + 1)); else echo "ok    $d"; fi; }
mkdir -p "$T/bin"
cat > "$T/bin/firewall-cmd" <<'F'
#!/usr/bin/env bash
# state: $LF_CONF/firewalld.conf (default zone), $LF_CONF/ZONE.{services,ports,ifs}; runtime copy in $RT
perm=; zone=; D=$RT
for a in "$@"; do case $a in --permanent) perm=1; D=$LF_CONF ;; --zone=*) zone=${a#*=} ;; esac; done
[[ -n ${FAIL_ON:-} && "$*" == *"$FAIL_ON"* ]] && exit 1
add() { grep -qxF -- "$2" "$1" 2>/dev/null || echo "$2" >> "$1"; }
del() { [[ -f $1 ]] && { grep -vxF -- "$2" "$1" > "$1.n"; mv "$1.n" "$1"; }; return 0; }
for a in "$@"; do case $a in
  --state) echo running ;;
  --info-service=*) ;;
  --get-default-zone) cat "$RT/firewalld.conf" ;;
  --set-default-zone=*) echo "${a#*=}" | tee "$RT/firewalld.conf" > "$LF_CONF/firewalld.conf" ;;
  --list-services) tr '\n' ' ' < "$D/$zone.services"; echo ;;
  --list-ports) cat "$D/$zone.ports" 2>/dev/null | tr '\n' ' ' | sed 's/ $//' ;;
  --add-service=*) add "$D/$zone.services" "${a#*=}" ;;
  --remove-service=*) del "$D/$zone.services" "${a#*=}" ;;
  --add-port=*) add "$D/$zone.ports" "${a#*=}" ;;
  --change-interface=*) add "$D/$zone.ifs" "${a#*=}" ;;
  --reload) rm -r "$RT"; cp -R "$LF_CONF" "$RT" ;;
  --get-zone-of-interface=*) i=${a#*=}
    if [[ $i == eth9 ]]; then z=$(cat "$NM/Wired connection 1"); echo "${z:-$(cat "$RT/firewalld.conf")}"
    else f=$(grep -lxF "$i" "$RT"/*.ifs 2>/dev/null) || exit 2; basename "$f" .ifs; fi ;;
esac; done
exit 0
F
cat > "$T/bin/nmcli" <<'F'
#!/usr/bin/env bash
if [[ $1 == -g ]]; then [[ -f $NM/$5 ]] || exit 10
  case $2 in connection.zone) cat "$NM/$5" ;; GENERAL.DEVICES) [[ $5 == Wired* ]] && echo eth9 ;; *) echo "$5" ;; esac; exit 0
fi
[[ $2 == mod ]] && echo "$5" > "$NM/$3"
F
printf '#!/usr/bin/env bash\n[[ -z ${NO_TIMER:-} ]] || exit 1\necho "$@" > "$TM"\n' > "$T/bin/systemd-run"
cat > "$T/bin/systemctl" <<'F'
#!/usr/bin/env bash
case $1 in stop) [[ ! -e $TM ]] || mv "$TM" "$TM.stopped" ;; is-active) [[ -e $TM ]] ;; esac
F
for c in logger restorecon tailscale curl; do printf '#!/usr/bin/env bash\nexit 0\n' > "$T/bin/$c"; done
chmod +x "$T"/bin/*
echo "Home Wi-Fi" > "$T/extra"
export PATH=$T/bin:$PATH LF_TEST=1 LF_WAIT=0 LF_CONF=$T/conf LF_EXTRA=$T/extra LF_STATE=$T/state RT=$T/rt NM=$T/nm TM=$T/timer
fresh() {
  for d in conf rt nm state; do [[ ! -e $T/$d ]] || rm -r "${T:?}/$d"; done; rm -f "$TM" "$TM.stopped"
  mkdir -p "$T/conf" "$T/nm"
  echo FedoraWorkstation > "$T/conf/firewalld.conf"
  printf 'ssh\nmdns\ndhcpv6-client\n' > "$T/conf/public.services"
  printf 'ssh\nmdns\nsamba-client\ndhcpv6-client\n' > "$T/conf/home.services"
  cp -R "$T/conf" "$T/rt"; cp -R "$T/conf" "$T/orig"; echo > "$T/nm/Wired connection 1"; echo > "$T/nm/Home Wi-Fi"
}
restored() { diff -r "$T/orig" "$T/conf" && diff -r "$T/orig" "$T/rt" && [[ -z $(cat "$T/nm/Wired connection 1")$(cat "$T/nm/Home Wi-Fi") ]]; }
again() { rm -r "$T/orig"; fresh; }

fresh
no "check fails before the change" "$SCRIPT" check
no "check changes nothing and needs no state" test -e "$T/state"
no "keep refuses when nothing was applied" "$SCRIPT" keep
no "undo refuses when nothing was saved" "$SCRIPT" undo
ok "apply works" "$SCRIPT" apply
ok "the undo timer runs" grep -q -- '--on-active=10min .*laptop-firewall.sh undo' "$TM"
ok "check passes after apply" "$SCRIPT" check
no "SSH is closed on unknown networks" grep -qx ssh "$T/rt/public.services"
ok "T3 Code stays open at home" grep -qx 3773/tcp "$T/rt/home.ports"
ok "a Wi-Fi name from the extra file is in home" grep -qx home "$T/nm/Home Wi-Fi"
ok "the Ethernet profile is in home" grep -qx home "$T/nm/Wired connection 1"
no "a second apply refuses, so the saved state is safe" "$SCRIPT" apply
ok "keep works" "$SCRIPT" keep
no "keep stopped the timer" test -e "$TM"
ok "undo works after keep" "$SCRIPT" undo
ok "undo restores everything" restored
ok "apply works again after undo" "$SCRIPT" apply
again
FAIL_ON=--change-interface no "apply fails when a step fails" "$SCRIPT" apply
ok "a failed step restores everything" restored
no "a failed step stops the timer" test -e "$TM"
again
printf '#!/usr/bin/env bash\nexit 1\n' > "$T/bin/curl"
no "apply fails when the internet test fails" "$SCRIPT" apply
ok "a failed test restores everything" restored
printf '#!/usr/bin/env bash\nexit 0\n' > "$T/bin/curl"
again
NO_TIMER=1 no "apply refuses without an undo timer" "$SCRIPT" apply
ok "nothing changed without a timer" restored
echo "failed: $bad"; [[ $bad -eq 0 ]]
