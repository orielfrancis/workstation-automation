#!/bin/sh
# router-network-report.sh - read-only report of the home router, for the Network Map.
#
# Runs on the OpenWrt/GL.iNet router as the only thing one SSH key can do (forced command in
# /etc/dropbear/authorized_keys; setup: README "Network Map"). It takes no input: arguments and
# the command a client asks for are ignored. It changes no setting and writes no file.
# It pings each address of the upstream /24 a few times, because sleeping devices often miss the
# first one, and then prints what the router knows, one item per line:
#   v 1                          report format
#   fact KEY VALUE               health facts (firmware, port speeds, services ...)
#   ssid NAME                    a Wi-Fi name that is on air
#   seen NETDEV IP MAC           a device that answered, with the bridge or port it is on
#   lease IP MAC NAME            a DHCP lease (NAME is - if the device sent none)
#   end                          last line: a report without it is cut short
# No keys, passwords or Wi-Fi secrets are read or printed.
# BusyBox sh. Test override: NR_ROUNDS (ping rounds, default 4).
export PATH=/usr/sbin:/usr/bin:/sbin:/bin LC_ALL=C
rounds=${NR_ROUNDS:-4}

fact() { printf 'fact %s %s\n' "$1" "${2:-unknown}"; }
onoff() { if "$@" >/dev/null 2>&1; then echo on; else echo off; fi; }
get() { uci -q get "$1" 2>/dev/null; }

echo 'v 1'
fact firmware "$(head -n 1 /etc/glversion 2>/dev/null)"
fact uptime "$(cut -d. -f1 /proc/uptime)"
cloud=off
[ "$(get gl-cloud.@cloud[0].enable)" = 1 ] && cloud=on
pidof gl-cloud >/dev/null 2>&1 && cloud=on
for c in /proc/[0-9]*/cmdline; do
  # gl-cloud runs as "eco /usr/bin/gl-cloud", so its own name is not the process name
  case "$(tr '\0' ' ' < "$c" 2>/dev/null)" in *"/usr/bin/gl-cloud "*) cloud=on ;; esac
done
fact vendor-cloud "$cloud"
case "$(get ecm.global.enabled)" in 1) fact acceleration on ;; 0) fact acceleration off ;; *) fact acceleration ;; esac
case "$(cat /proc/sys/net/ipv6/conf/all/disable_ipv6 2>/dev/null)" in 1) fact ipv6 off ;; 0) fact ipv6 on ;; *) fact ipv6 ;; esac
fact adguard "$(onoff pidof AdGuardHome)"
fact discovery "$(if pidof avahi-daemon >/dev/null 2>&1 && grep -q '^enable-reflector=yes' /etc/avahi/avahi-daemon.conf 2>/dev/null; then echo on; else echo off; fi)"
fact internet "$(onoff ping -c 2 -W 3 1.1.1.1)"
fact dns "$(onoff nslookup example.com 127.0.0.1)"
fact reservations "$(uci -q show dhcp | grep -c '=host$')"
sw=$(swconfig dev switch1 show 2>/dev/null)
for p in 4 5 6 7; do
  l=$(printf '%s\n' "$sw" | grep "link: port:$p ")
  case "$l" in
    *"link:up"*) l=${l#*speed:}; fact "port-$p" "${l%%base*}" ;;
    *"link:down"*) fact "port-$p" down ;;
  esac
done
for b in /sys/class/net/br-*; do
  [ -d "$b/brif" ] || continue
  i=$(for m in "$b"/brif/*; do [ -e "$m" ] && basename "$m"; done | grep '\.' | tr '\n' ',')
  [ -n "$i" ] && fact "wired-$(basename "$b")" "${i%,}"
done
iwinfo 2>/dev/null | sed -n 's/^[^ ].* ESSID: "\(.*\)"$/ssid \1/p' | sort -u

up=$(get network.wan.device); up=${up:-eth0}
net=$(ip -4 addr show dev "$up" 2>/dev/null | sed -n 's/^ *inet \([0-9]*\.[0-9]*\.[0-9]*\)\.[0-9]*\/24 .*/\1/p' | head -n 1)
if [ -n "$net" ]; then
  r=0
  while [ "$r" -lt "$rounds" ]; do
    i=1
    while [ "$i" -le 254 ]; do
      ping -c 1 -W 2 "$net.$i" >/dev/null 2>&1 &
      [ $((i % 64)) -eq 0 ] && wait
      i=$((i + 1))
    done
    wait
    r=$((r + 1))
  done
  # the router's own address on that network
  m=$(cat "/sys/class/net/$up/address" 2>/dev/null)
  a=$(ip -4 addr show dev "$up" | sed -n 's/^ *inet \([0-9.]*\)\/.*/\1/p' | head -n 1)
  [ -n "$m" ] && echo "seen $up $a $m"
fi
# devices on the router's own networks: ask each known address twice, so the answer is fresh
for _ in 1 2; do
  for a in $( { awk '{print $3}' /tmp/dhcp.leases; ip -4 neigh show | awk '$3 ~ /^br-/ {print $1}'; } 2>/dev/null | sort -u); do
    ping -c 1 -W 2 "$a" >/dev/null 2>&1 &
  done
  wait
done
ip -4 neigh show 2>/dev/null | sed -n 's/^\([0-9.]*\) dev \([^ ]*\) lladdr \([0-9a-f:]*\) .*\(REACHABLE\|STALE\|DELAY\|PROBE\|PERMANENT\).*$/seen \2 \1 \3/p' | grep -E " ($up|br-[a-z0-9]+) "
awk '{n = $4; gsub(/[^A-Za-z0-9._-]/, "", n); if (n == "") n = "-"; print "lease", $3, $2, n}' /tmp/dhcp.leases 2>/dev/null
echo end
