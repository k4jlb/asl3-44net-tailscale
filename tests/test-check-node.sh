#!/usr/bin/env bash
# Tests for check-node.sh (k4jlb/asl3-check-node). Run on any Linux box (NOT needed on a node).
# Every system command the check uses (ip, wg, tailscale, asterisk, systemctl,
# firewall-cmd, nmcli, curl, getent, ufw, nft, iptables) is replaced by a small
# stand-in, so each test fakes one kind of node. Nothing real is looked at or changed.
set -uo pipefail
HERE=$(cd "$(dirname "$0")" && pwd)
SCRIPT="$HERE/../check-node.sh"
T=$(mktemp -d); STUBS="$T/bin"; mkdir -p "$STUBS"
PASS=0; FAIL=0
pass() { echo "PASS  $*"; PASS=$((PASS+1)); }
fail() { echo "FAIL  $*"; FAIL=$((FAIL+1)); }

# --- stand-ins. They read the fake node from environment variables: ---------
# F_UP="wg0 tailscale0"  interfaces that are up      F_ADDR44="wg0 44.1.2.3/32"
# F_RULES=1 (4900/5000) F_CLOCK=1 (5001-5003)        F_V6=1  global IPv6 present
# F_HS=age-in-seconds or 0   F_ACTIVE="asterisk tailscaled firewalld NetworkManager"
# F_REG=1 registered    F_TSLOGIN=1    F_PUBIP=44.1.2.3   F_DNS=1
# F_ZONE_SVC="iax2 echolink"   F_NM="uuid:wg44net:44.5.6.7/32"   F_NOCMD="tailscale wg"
cat >"$STUBS/ip" <<'S'
#!/bin/bash
args="$*"
case "$args" in
  "link show dev "*) for i in $F_UP; do [[ "$i" == "${args##* }" ]] && exit 0; done; exit 1 ;;
  "-4 -o addr show dev "*) d=${args##* }; set -- ${F_ADDR44:-}; while (( $# )); do [[ "$1" == "$d" ]] && echo "5: $1    inet $2 scope global $1"; shift 2; done ;;
  "-4 -o addr show") set -- ${F_ADDR44:-}; while (( $# )); do for i in $F_UP; do [[ "$i" == "$1" ]] && echo "5: $1    inet $2 scope global $1"; done; shift 2; done ;;
  "rule show")
    echo "0:	from all lookup local"
    [[ "${F_RULES:-0}" == 1 ]] && printf '4900:\tfrom all fwmark 0x80000/0xff0000 lookup main\n5000:\tfrom all to 100.64.0.0/10 lookup 52\n'
    [[ "${F_CLOCK:-0}" == 1 ]] && printf '5001:\tfrom all ipproto udp dport 123 lookup main\n5002:\tfrom all ipproto udp dport 53 lookup main\n5003:\tfrom all ipproto tcp dport 53 lookup main\n'
    echo "5210:	from all fwmark 0x80000/0xff0000 lookup main"
    echo "32766:	from all lookup main" ;;
  "-6 -o addr show scope global") [[ "${F_V6:-0}" == 1 ]] && echo "3: wlan0    inet6 2600::1/64 scope global dynamic" ;;
esac
exit 0
S
cat >"$STUBS/wg" <<'S'
#!/bin/bash
[[ "${F_HS:-0}" == 0 ]] && { echo -e "PEERKEY=\t0"; exit 0; }
echo -e "PEERKEY=\t$(( $(date +%s) - F_HS ))"
S
cat >"$STUBS/systemctl" <<'S'
#!/bin/bash
u="${!#}"; for a in ${F_ACTIVE:-}; do [[ "$a" == "$u" ]] && exit 0; done; exit 3
S
cat >"$STUBS/tailscale" <<'S'
#!/bin/bash
[[ "${F_TSLOGIN:-0}" == 1 ]] || exit 1
[[ "$1" == ip ]] && echo 100.64.0.9; exit 0
S
cat >"$STUBS/asterisk" <<'S'
#!/bin/bash
case "$*" in
  *"iax2 show registry"*) echo "Host  dnsmgr Username  Perceived  Refresh  State"
     [[ "${F_REG:-0}" == 1 ]] && echo "1.2.3.4:443 Y 99999 5.6.7.8:4569 60 Registered" || echo "1.2.3.4:443 Y 99999 <Unregistered> 60 Request Sent" ;;
  *"rpt show registrations"*) echo "No such command 'rpt show registrations'" ;;
  *"rpt localnodes"*) printf '\nNode\n----\n99999\n' ;;
esac
S
cat >"$STUBS/firewall-cmd" <<'S'
#!/bin/bash
case "$*" in
  --get-zone-of-interface=tailscale0) echo "no zone"; exit 2 ;;
  --get-zone-of-interface=*) echo 44NetConnect ;;
  --get-default-zone) echo allstarlink ;;
  *--get-target) echo "${F_TARGET:-default}" ;;
  *--list-interfaces) echo "${F_ZONE_IFS:-wg0}" ;;
  *--list-sources) echo "" ;;
  *--list-services) echo "${F_ZONE_SVC:-}" ;;
  *--list-ports) echo "" ;;
esac
S
cat >"$STUBS/nmcli" <<'S'
#!/bin/bash
IFS=: read -r uu nm ad <<<"${F_NM:-}"
case "$*" in
  "-t -f UUID,TYPE,FILENAME connection show") [[ -n "$uu" ]] && echo "$uu:wireguard:/etc/NetworkManager/system-connections/$nm.nmconnection" ;;
  "-g connection.interface-name connection show"*) echo "$nm" ;;
  "-g ipv4.addresses connection show"*) echo "$ad" ;;
esac
S
# F_SYNC=0: clock not synchronized (default yes)
cat >"$STUBS/timedatectl" <<'S'
#!/bin/bash
[[ "$*" == *NTPSynchronized* ]] && { [[ "${F_SYNC:-1}" == 1 ]] && echo yes || echo no; }
exit 0
S
cat >"$STUBS/curl" <<'S'
#!/bin/bash
# F_GHVER / F_GHCN: version numbers "on GitHub" (VERSION file / check-node.sh); empty = GitHub not reachable
u="${!#}"
case "$u" in
  # Check Node must come from its own page; the setup version from the 44Net + Tailscale page.
  */k4jlb/asl3-44net-tailscale/main/VERSION) [[ -n "${F_GHVER:-}" ]] || exit 6; echo "$F_GHVER" ;;
  */k4jlb/asl3-check-node/main/check-node.sh) [[ -n "${F_GHCN:-}" ]] || exit 6; printf '#!/usr/bin/env bash\n# x\nSCRIPT_VERSION="%s"\n' "$F_GHCN" ;;
  *) echo -n "${F_PUBIP:-}" ;;
esac
S
cat >"$STUBS/getent" <<'S'
#!/bin/bash
[[ "${F_DNS:-1}" == 1 ]] && echo "1.2.3.4 STREAM register.allstarlink.org"
[[ "${F_DNS:-1}" == 1 ]]
S
printf '#!/bin/bash\nexit 1\n' >"$STUBS/nft"; cp "$STUBS/nft" "$STUBS/iptables"
cat >"$STUBS/ufw" <<'S'
#!/bin/bash
[[ -n "${F_UFW:-}" ]] || exit 1
echo "Status: active"
[[ "$*" == *verbose* ]] && echo "Default: ${F_UFW_DEFAULT:-deny} (incoming), allow (outgoing), disabled (routed)"
echo; echo "To                         Action      From"; echo "--                         ------      ----"
printf '%b\n' "$F_UFW"
S
# F_JOURNAL_U: the same record with "-o short-unix" (the clock's own dates). F_JOURNAL: what "journalctl -b -u asl3-clock-sync -o short-monotonic" prints
cat >"$STUBS/journalctl" <<'S'
#!/bin/bash
if [[ "$*" == *short-unix* ]]; then printf '%b' "${F_JOURNAL_U:-}"; else printf '%b' "${F_JOURNAL:-}"; fi
S
# F_SS: lines in "ss -H -tuln -p" form
cat >"$STUBS/ss" <<'S'
#!/bin/bash
printf '%b' "${F_SS:-}"
S
chmod +x "$STUBS"/*

# Build a PATH with the stand-ins first, minus any we "uninstall" (F_NOCMD).
run_check() {   # $1 test dir with etc/wireguard; rest: extra args
  local wgdir="$1"; shift
  local p="$T/path.$RANDOM"; mkdir -p "$p"
  for f in "$STUBS"/*; do
    n=$(basename "$f"); [[ " ${F_NOCMD:-} " == *" $n "* ]] || ln -s "$f" "$p/$n"
  done
  for n in bash awk grep sed sort tail head tr date basename printf cat; do
    [[ -e "$p/$n" ]] || ln -s "$(command -v $n)" "$p/$n"
  done
  OUT=$(CHECK_NODE_UPTIME="${CHECK_NODE_UPTIME:-99999}" PATH="$p" CHECK_NODE_WG_DIR="$wgdir" CHECK_NODE_SETUP_DIRS="${F_SETUPDIR:-$T/nosetup}" CHECK_NODE_NM_DISPATCH="${F_DISPATCH:-$T/nodispatch}" CHECK_NODE_STATE_DIR="${F_STATE:-$T/nostate}" bash "$SCRIPT" "$@" 2>&1); RC=$?
}
expect() {  # name, then grep patterns: +pattern must appear, -pattern must not
  local name="$1"; shift; local ok=1 pat
  for pat in "$@"; do
    case "$pat" in
      +*) grep -qE -- "${pat#+}" <<<"$OUT" || { ok=0; echo "   missing: ${pat#+}"; } ;;
      -*) grep -qE -- "${pat#-}" <<<"$OUT" && { ok=0; echo "   unwanted: ${pat#-}"; } ;;
    esac
  done
  if (( ok )); then pass "$name"; else fail "$name"; echo "$OUT" | sed 's/^/      | /'; fi
}
mkwg() { local d="$T/wg.$RANDOM"; mkdir -p "$d"; for n in "$@"; do printf '[Interface]\nAddress = 44.1.2.3/32\nPrivateKey = x\n' >"$d/$n.conf"; done; echo "$d"; }
reset_env() { unset F_GHVER F_GHCN F_SETUPDIR F_DISPATCH F_STATE; unset F_UFW F_UFW_DEFAULT F_SS F_TARGET F_ZONE_IFS; unset F_SYNC F_JOURNAL F_JOURNAL_U CHECK_NODE_UPTIME; unset F_UP F_ADDR44 F_RULES F_CLOCK F_V6 F_HS F_ACTIVE F_REG F_TSLOGIN F_PUBIP F_DNS F_ZONE_SVC F_NM F_NOCMD; }
good_all() {
  export F_UP="wg0 tailscale0" F_ADDR44="wg0 44.1.2.3/32" F_RULES=1 F_CLOCK=1 F_HS=30 \
    F_ACTIVE="asterisk tailscaled firewalld" F_REG=1 F_TSLOGIN=1 F_PUBIP=44.1.2.3 F_ZONE_SVC="iax2 echolink rtcm"
}

# 1. Healthy hand-made wg0 + Tailscale
reset_env; good_all; run_check "$(mkwg wg0)"
expect "wg0 + Tailscale healthy: no PROBLEM, exit 0" "+0 PROBLEM" "-PROBLEM  " "+\\*\\*\\* AllStar, 44Net and Tailscale check out: 44Net and Tailscale are working together with no problems\\. \\*\\*\\*$" "+44Net tunnel: wg0 \(made by hand\)" "+rules 4900 and 5000" "+5001-5003" "+changed nothing"
[[ $RC == 0 ]] && pass "healthy exit code 0" || fail "healthy exit code $RC"

# 2. Tunnel named 44net
reset_env; good_all; export F_UP="44net tailscale0" F_ADDR44="44net 44.1.2.3/32"; run_check "$(mkwg 44net)"
expect "tunnel named 44net found" "+44Net tunnel: 44net" "+0 PROBLEM"

# 3. Web page tunnel wg44net (NetworkManager) with helper missing
reset_env; good_all; export F_UP="wg44net tailscale0" F_ADDR44="wg44net 44.5.6.7/32" F_NM="u1:wg44net:44.5.6.7/32" F_ACTIVE="asterisk tailscaled firewalld NetworkManager"
run_check "$T/empty"
expect "wg44net found from web page" "+44Net tunnel: wg44net \(made by the AllStarLink web page\)" "+PROBLEM  rules helper for the web page tunnel is missing"

# 4. Tailscale only (no 44Net), IPv6 on, no firewall: no false alarms
reset_env; export F_UP="tailscale0" F_ACTIVE="asterisk tailscaled" F_REG=1 F_TSLOGIN=1 F_V6=1
run_check "$T/empty"
expect "Tailscale only: no PROBLEM" "+0 PROBLEM" "+AllStar and Tailscale check out" "+no 44Net tunnel on this node" "+only needed when a node has both" "+IPv6 is on. Fine without 44Net" "+no firewall running. Fine" "-ifconfig"
[[ $RC == 0 ]] && pass "Tailscale only exit code 0" || fail "Tailscale only exit code $RC"

# 5. 44Net only (no Tailscale installed)
reset_env; good_all; export F_UP="wg0" F_RULES=0 F_CLOCK=0 F_ACTIVE="asterisk firewalld" F_NOCMD="tailscale"
run_check "$(mkwg wg0)"
expect "44Net only: no PROBLEM, rules not asked for" "+0 PROBLEM" "+AllStar and 44Net check out" "+Tailscale is not installed" "+only needed when a node has both" "-missing"

# 6. Both, but routing rules missing, IPv6 on, extra services open on 44Net
reset_env; good_all; export F_RULES=0 F_CLOCK=0 F_V6=1 F_ZONE_SVC="iax2 cockpit http"
run_check "$(mkwg wg0)"
expect "problems found and explained (report only, no setup/firewall commands)" "+PROBLEM  the rules that keep Tailscale out" "+NOTE     power-cut clock fix" "+PROBLEM  IPv6 is on" "+open to the WHOLE INTERNET for:" "+- cockpit: Cockpit" "+- http: web pages" "+Step 4 on the 44Net \+ Tailscale GitHub page" "+Run the 44Net \+ Tailscale setup script, Step 3 on its GitHub page" "+3 PROBLEM" "+Wait at least 3 minutes" "+3 PROBLEMS FOUND" "-firewall-cmd --" "-Cut and paste" "-curl -fLO" "-tar -c"
[[ $RC == 1 ]] && pass "problem exit code 1" || fail "problem exit code $RC"

# 7. Tunnel down, old handshake, not registered, Tailscale logged out, DNS broken
reset_env; good_all; export F_UP="tailscale0" F_REG=0 F_TSLOGIN=0 F_DNS=0
run_check "$(mkwg wg0)"
expect "tunnel down etc." "+PROBLEM  wg0 is not running" "+wg-quick@wg0" "+not registered" "+not logged in" "+^    sudo tailscale up --accept-dns=false$" "+^    sudo systemctl start wg-quick@wg0$" "+Cut and paste this to see more" "+name lookups do not work"
reset_env; good_all; export F_HS=900; run_check "$(mkwg wg0)"
expect "stale handshake" "+no recent contact.*900 seconds"
reset_env; good_all; export F_HS=0; run_check "$(mkwg wg0)"
expect "no handshake" "+has not answered yet"

# 8. Split tunnel: non-44 public address is only a NOTE
reset_env; good_all; export F_PUBIP=203.0.113.5; run_check "$(mkwg wg0)"
expect "split tunnel note" "+NOTE     the internet sees this node as 203.0.113.5" "+0 PROBLEM"

# 9. Two tunnels running -> asks to pick; --interface picks
reset_env; good_all; export F_UP="wg0 44net tailscale0" F_ADDR44="wg0 44.1.2.3/32 44net 44.1.2.4/32"
D=$(mkwg wg0 44net); run_check "$D"
expect "two tunnels running" "+more than one 44Net tunnel is running" "+--interface NAME"
run_check "$D" --interface 44net
expect "--interface picks one" "+44Net tunnel: 44net"
run_check "$D" --interface nope
expect "--interface unknown name" "+no 44Net tunnel named 'nope'"

# 10. No firewall with 44Net is a PROBLEM
reset_env; good_all; export F_ACTIVE="asterisk tailscaled"; run_check "$(mkwg wg0)"
expect "no firewall with 44Net" "+PROBLEM  NO FIREWALL found" "+Step 4 on the 44Net \+ Tailscale GitHub page" "-firewall-44net.sh --"
export F_SS="tcp LISTEN 0 128 0.0.0.0:22 0.0.0.0:* users:((\"sshd\",pid=1,fd=3))\ntcp LISTEN 0 128 127.0.0.1:5038 0.0.0.0:* users:((\"asterisk\",pid=2,fd=3))\nudp UNCONN 0 0 0.0.0.0:4569 0.0.0.0:* users:((\"asterisk\",pid=2,fd=3))\ntcp LISTEN 0 128 [::]:9090 [::]:* users:((\"systemd\",pid=1,fd=3))\ntcp LISTEN 0 128 100.64.0.9:80 0.0.0.0:* users:((\"apache2\",pid=3,fd=3))\n"
run_check "$(mkwg wg0)"
expect "no firewall: listening programs listed" "+answer anyone on the internet" "+- 22/tcp +SSH, remote log-in to the node +\\[program: sshd\\]" "+- 9090/tcp +Cockpit" "-5038/tcp" "-4569" "-80/tcp"

# 10a. With a firewall: listening list has plain labels, important first, random UDP grouped,
#      and never repeats the port as its own label (as seen on a real node).
reset_env; good_all
export F_SS="tcp LISTEN 0 128 0.0.0.0:16080 0.0.0.0:* users:((\"allmon3\",pid=4,fd=3))\ntcp LISTEN 0 128 0.0.0.0:16700 0.0.0.0:* users:((\"allmon3\",pid=4,fd=4))\ntcp LISTEN 0 128 0.0.0.0:16701 0.0.0.0:* users:((\"allmon3\",pid=4,fd=5))\nudp UNCONN 0 0 0.0.0.0:43997 0.0.0.0:* users:((\"avahi-daemon\",pid=5,fd=3))\nudp UNCONN 0 0 0.0.0.0:46952 0.0.0.0:* users:((\"avahi-daemon\",pid=5,fd=4))\nudp UNCONN 0 0 0.0.0.0:54834 0.0.0.0:* users:((\"avahi-daemon\",pid=5,fd=5))\nudp UNCONN 0 0 0.0.0.0:5353 0.0.0.0:* users:((\"avahi-daemon\",pid=5,fd=6))\ntcp LISTEN 0 128 0.0.0.0:5038 0.0.0.0:* users:((\"asterisk\",pid=2,fd=3))\ntcp LISTEN 0 128 0.0.0.0:22 0.0.0.0:* users:((\"sshd\",pid=1,fd=3))\n"
run_check "$(mkwg wg0)"
expect "listening list: plain labels" "+NOTE     programs on this node waiting for connections" "+- 16080/tcp +Allmon3 web page$" "+- 16700/tcp +Allmon3 live status feed" "+- 43997/udp, 46952/udp, 54834/udp +random ports, normal +\\[program: avahi-daemon\\]" "+- 5353/udp +mDNS" "-16080/tcp \\(allmon3\\): 16080" "-: [0-9]+/(tcp|udp)$" "+0 PROBLEM"
LIST=$(grep -E '^ +- [0-9]' <<<"$OUT" | awk '{print $2}' | tr '\n' ' ')
[[ "$LIST" == "22/tcp 5038/tcp 16080/tcp 16700/tcp 16701/tcp 5353/udp 43997/udp, "* ]] && pass "listening list: SSH and 5038 first, random UDP last" || fail "listening list order: $LIST"
expect "node number wording and NOTE explained" "+NOTE     AllStar node number on this computer: 99999" "-number\\(s\\)" "+NOTE \\(information only, nothing to fix\\)"

# 10b. firewalld zone that also holds Wi-Fi: reported, no commands
reset_env; good_all; export F_ZONE_SVC="iax2 ssh" F_ZONE_IFS="wg0 wlan0"; run_check "$(mkwg wg0)"
expect "shared zone: report only" "+- ssh: SSH" "+Step 4 on the 44Net \+ Tailscale GitHub page" "--remove-service"
# 10c. zone target ACCEPT
reset_env; good_all; export F_TARGET=ACCEPT; run_check "$(mkwg wg0)"
expect "zone accepts everything" "+lets EVERYTHING in"
# 10d. ufw
reset_env; good_all; export F_ACTIVE="asterisk tailscaled" F_UFW="4569/udp                   ALLOW       Anywhere\n22/tcp                     ALLOW       Anywhere\n80/tcp on tailscale0        ALLOW       Anywhere\n22/tcp (v6)                ALLOW       Anywhere (v6)"
run_check "$(mkwg wg0)"
expect "ufw extras found" "+ufw lets these in" "+- 22/tcp: SSH" "-- 80/tcp" "-- 4569"
export F_UFW="4569/udp                   ALLOW       Anywhere"; run_check "$(mkwg wg0)"
expect "ufw clean" "+ufw: nothing extra" "+0 PROBLEM"
export F_UFW_DEFAULT=allow; run_check "$(mkwg wg0)"
expect "ufw default allow" "+lets EVERYTHING in by default"

# 11. Asterisk not running
reset_env; good_all; export F_ACTIVE="tailscaled firewalld"; run_check "$(mkwg wg0)"
expect "asterisk stopped" "+PROBLEM  AllStar \(Asterisk\) is not running" "+Cut and paste this to correct the issue in terminal:" "+^    sudo systemctl restart asterisk$"

# 11b. Clock
reset_env; good_all; run_check "$(mkwg wg0)"
expect "clock synchronized, helper missing is only a NOTE" "+OK       the clock is set from the internet" "+NOTE     cold-boot clock helper" "+0 PROBLEM"
export F_ACTIVE="$F_ACTIVE asl3-clock-sync systemd-timesyncd"; run_check "$(mkwg wg0)"
expect "clock helper installed" "+OK       cold-boot clock helper is installed" "-NOTE     cold-boot"
J="[   20.111000] node sh[812]: clock not synchronized yet (network just came up); restarting systemd-timesyncd\n[   30.222000] node sh[812]: clock not synchronized yet (still waiting); restarting systemd-timesyncd\n[   40.333000] node sh[812]: clock synchronized: Wed Dec 10 06:33:40 EST 2026\n"
export F_JOURNAL="$J"; run_check "$(mkwg wg0)"
expect "helper record: clock set N seconds after network" "+OK       on this start-up the clock was set 25 seconds after the network came up \(helper asked for the time 2 times\)" "+^    journalctl -b -u asl3-clock-sync --no-pager$" "+0 PROBLEM"
export F_JOURNAL="[   40.333000] node sh[812]: clock synchronized: Wed Dec 10 06:33:40 EST 2026\n"; run_check "$(mkwg wg0)"
expect "helper record: already right" "+OK       on this start-up the clock was already right" "+0 PROBLEM"
export F_JOURNAL="[   20.111000] node sh[812]: clock not synchronized yet (network just came up); restarting systemd-timesyncd\n"; run_check "$(mkwg wg0)"
expect "helper record: still waiting is a NOTE" "+NOTE     on this start-up the clock helper is still waiting for the time \(asked 1 time so far\)"
export F_JOURNAL="[   20.111000] node sh[812]: systemd-timesyncd not in use; nothing to do\n"; run_check "$(mkwg wg0)"
expect "helper record: nothing to do" "+NOTE     the clock helper had nothing to do"
# Real case from a node with no clock battery (2026-12-14): the clock jumped about 17 hours, so
# the dates in the log are useless. Only seconds since start-up count: 26 -> 48 = 22, plus 5.
export F_JOURNAL="[   10.001000] node systemd[1]: Started asl3-clock-sync.service - Nudge the clock\n[   26.040000] node sh[696]: clock not synchronized yet (network just came up); restarting systemd-timesyncd\n[   48.900000] node sh[696]: clock synchronized: Mon 14 Dec 07:06:50 EST 2026\n"; run_check "$(mkwg wg0)"
expect "helper record: clock jump of hours does not show as a delay" "+was set 27 seconds after the network came up" "-6[0-9][0-9][0-9][0-9] seconds"
# Clock was about 40 minutes behind (the node had been off 40 minutes). Clock dates: 10.0 s after start-up
# the clock said 1000000010, and at 48.9 s it was set to the real time, 2400 s later than it would have been.
export F_JOURNAL_U="1000000010.001 node systemd[1]: Started asl3-clock-sync.service\n1000000026.040 node sh[696]: clock not synchronized yet (network just came up); restarting systemd-timesyncd\n1000002448.900 node sh[696]: clock synchronized: Mon 14 Dec 08:32:36 EST 2026\n"; run_check "$(mkwg wg0)"
expect "clock was about 40 minutes behind: said once, in plain words" "+NOTE     when the node started, its clock was about 40 minutes behind" "+was set 27 seconds after the network came up" "+0 PROBLEM"
export F_JOURNAL_U="1000000010.001 node systemd[1]: Started asl3-clock-sync.service\n1000000026.040 node sh[696]: clock not synchronized yet (network just came up); restarting systemd-timesyncd\n1000000048.900 node sh[696]: clock synchronized: Mon 14 Dec 08:32:36 EST 2026\n"; run_check "$(mkwg wg0)"
expect "clock about right at start-up: says it was already right" "-its clock was about" "+its clock was already right" "+was set 27 seconds"
export F_JOURNAL_U="1000000010.001 node systemd[1]: Started asl3-clock-sync.service\n1000000026.040 node sh[696]: clock not synchronized yet (network just came up); restarting systemd-timesyncd\n1000062473.900 node sh[696]: clock synchronized: Mon 14 Dec 08:32:36 EST 2026\n"; run_check "$(mkwg wg0)"
expect "17 hours behind, shown in hours" "+its clock was about 17 hours 20 minutes 25 seconds behind" "+was set 27 seconds"
export F_JOURNAL_U="1000000010.001 node systemd[1]: Started asl3-clock-sync.service\n1000000026.040 node sh[696]: clock not synchronized yet (network just came up); restarting systemd-timesyncd\n1000093832.900 node sh[696]: clock synchronized: Mon 14 Dec 08:32:36 EST 2026\n"; run_check "$(mkwg wg0)"
expect "days, hours, minutes and seconds" "+its clock was about 1 day 2 hours 3 minutes 4 seconds behind"
# Set time over a minute: 26 -> 147 seconds since start-up, plus 5 = 2 minutes 6 seconds.
export F_JOURNAL_U=""
export F_JOURNAL="[   10.001000] node systemd[1]: Started asl3-clock-sync.service\n[   26.040000] node sh[696]: clock not synchronized yet (network just came up); restarting systemd-timesyncd\n[  147.900000] node sh[696]: clock synchronized: x\n"; run_check "$(mkwg wg0)"
expect "set time over a minute is in minutes and seconds" "+was set 2 minutes 6 seconds after the network came up"
# The two real logs from the car node 684974 (2026-12-14). Clock dates are what the node stamped
# (wrong until the clock was set); the bracketed numbers are seconds since start-up.
export F_JOURNAL_U="1797187548.000 node systemd[1]: Started asl3-clock-sync.service - Nudge the clock\n1797187564.000 node sh[695]: clock not synchronized yet (network just came up); restarting systemd-timesyncd\n1797250010.000 node sh[695]: clock synchronized: Mon 14 Dec 07:06:50 EST 2026\n"
export F_JOURNAL="[    8.100000] node systemd[1]: Started asl3-clock-sync.service - Nudge the clock\n[   24.200000] node sh[695]: clock not synchronized yet (network just came up); restarting systemd-timesyncd\n[   28.300000] node sh[695]: clock synchronized: Mon 14 Dec 07:06:50 EST 2026\n"; run_check "$(mkwg wg0)"
expect "real case 1: off overnight, clock 17 hours behind" "+its clock was about 17 hours 20 minutes 42 seconds behind" "+was set 9 seconds after the network came up" "-6[0-9][0-9][0-9][0-9] seconds"
export F_JOURNAL_U="1797252746.000 node systemd[1]: Started asl3-clock-sync.service - Nudge the clock\n1797252761.000 node sh[695]: clock not synchronized yet (network just came up); restarting systemd-timesyncd\n1797255156.000 node sh[695]: clock synchronized: Mon 14 Dec 08:32:36 EST 2026\n"
export F_JOURNAL="[    8.100000] node systemd[1]: Started asl3-clock-sync.service - Nudge the clock\n[   23.200000] node sh[695]: clock not synchronized yet (network just came up); restarting systemd-timesyncd\n[   38.300000] node sh[695]: clock synchronized: Mon 14 Dec 08:32:36 EST 2026\n"; run_check "$(mkwg wg0)"
expect "real case 2: off 40 minutes, clock 40 minutes behind" "+its clock was about 39 minutes 40 seconds behind" "+was set 20 seconds after the network came up"
# Always say how long the node has been running (the test run fakes 99999 seconds of uptime).
reset_env; good_all; run_check "$(mkwg wg0)"
expect "running time is always shown" "+NOTE     this node has been running for 1 day 3 hours 46 minutes 39 seconds \(started [0-9]{4}-[0-9]{2}-[0-9]{2} [0-9]{2}:[0-9]{2}\)"
export CHECK_NODE_UPTIME=1500; run_check "$(mkwg wg0)"; unset CHECK_NODE_UPTIME
expect "running time in minutes" "+has been running for 25 minutes"
export F_ACTIVE="$F_ACTIVE asl3-clock-sync systemd-timesyncd" F_JOURNAL_U="" F_JOURNAL="[   10.001000] node systemd[1]: Started x\n[   26.040000] node sh[696]: clock not synchronized yet (network just came up); restarting systemd-timesyncd\n[   48.900000] node sh[696]: clock synchronized: x\n"; run_check "$(mkwg wg0)"
expect "no way to read the clock dates: no 'behind' line, no wrong claim" "-its clock was" "+was set 27 seconds"
unset F_JOURNAL_U
export F_JOURNAL="-- No entries --\n"; run_check "$(mkwg wg0)"
expect "helper record: none yet" "+NOTE     no record from the clock helper" "-journalctl -b"
export F_JOURNAL="[   20.111000] node sh[812]: \$(rm -rf /) restarting systemd-timesyncd\n"; run_check "$(mkwg wg0)"
expect "odd record text is never run" "-rm -rf /\)$" "+0 PROBLEM"
unset F_JOURNAL
export F_SYNC=0 CHECK_NODE_UPTIME=60; run_check "$(mkwg wg0)"
expect "clock not set 1 minute after start-up: NOTE, not PROBLEM" "+NOTE     the clock is not set yet \(node started 60 seconds ago\)" "+0 PROBLEM"
unset CHECK_NODE_UPTIME
export F_SYNC=0; run_check "$(mkwg wg0)"
expect "clock not synchronized: PROBLEM with timesyncd restart" "+PROBLEM  the clock is not synchronized" "+^    sudo systemctl restart systemd-timesyncd$" "+1 PROBLEM"
export F_ACTIVE="asterisk tailscaled firewalld"; run_check "$(mkwg wg0)"
expect "other time program: look only" "+PROBLEM  the clock is not synchronized" "+^    timedatectl$" "-restart systemd-timesyncd"
reset_env; export F_UP="tailscale0" F_ACTIVE="asterisk tailscaled" F_REG=1 F_TSLOGIN=1; run_check "$T/empty"
expect "no 44Net: no helper note" "-cold-boot clock helper" "+0 PROBLEM"
reset_env; good_all; export F_NOCMD="timedatectl"; run_check "$(mkwg wg0)"
expect "no timedatectl: note only" "+NOTE     the 'timedatectl' command is missing" "+0 PROBLEM"

# 12. Options
run_check "$T/empty" --version; expect "--version" "+^[0-9]+\.[0-9]+\.[0-9]+$"
run_check "$T/empty" --bogus;   expect "unknown option" "+Unknown option"

# 12b. Newer version on GitHub: red line at the top, never counted as a PROBLEM
SV=$(sed -n 's/^SCRIPT_VERSION="\(.*\)"/\1/p' "$SCRIPT")
reset_env; good_all; run_check "$(mkwg wg0)"
expect "GitHub not reachable: no notice, still all OK" "-NEWER VERSION" "+0 PROBLEM"
export F_GHCN="$SV" F_GHVER=2.0.0; run_check "$(mkwg wg0)"
expect "same version on GitHub: no notice" "-NEWER VERSION"
export F_GHCN=9.9.9; run_check "$(mkwg wg0)"
expect "newer Check Node on GitHub" "+NEWER VERSION: Check Node 9\.9\.9 is on GitHub \(this one is $SV\)" "+curl -fLO https://raw\.githubusercontent\.com/k4jlb/asl3-check-node/main/check-node\.sh && sudo bash check-node\.sh" "+see the red NEWER VERSION line at the top" "+0 PROBLEM"
head -n 3 <<<"$OUT" | grep -q "NEWER VERSION" && pass "notice is at the top" || fail "notice is at the top"
export F_GHCN=1.0.0; run_check "$(mkwg wg0)"
expect "older Check Node on GitHub: no notice" "-NEWER VERSION"
SD="$T/setupcopy"; mkdir -p "$SD"; printf '#!/usr/bin/env bash\n# x\nSCRIPT_VERSION="1.2.1"   # keep in step\n' >"$SD/setup-44net-tailscale.sh"
# a node set up by hand (never ran the setup script) with a downloaded copy of it: no notice
reset_env; good_all; export F_GHCN="$SV" F_GHVER=2.0.0 F_SETUPDIR="$T/none $SD"; run_check "$(mkwg wg0)"
expect "hand-built node with a downloaded old copy: no setup notice" "-NEWER VERSION" "-setup script" "-To update, cut and paste" "+0 PROBLEM"
# an older setup really ran here (it left wg0.conf.before-setup): the saved copy tells the version
WB=$(mkwg wg0); cp "$WB/wg0.conf" "$WB/wg0.conf.before-setup"
run_check "$WB"
expect "older setup ran here: notice with its version" "+NEWER VERSION: the 44Net \+ Tailscale setup script 2\.0\.0 is on GitHub \(this node was set up with 1\.2\.1\)" "+https://github\.com/k4jlb/asl3-44net-tailscale#what-is-new-and-how-to-update" "+To update, cut and paste this in terminal" "+^    cd ~ && curl -fLO https://raw\.githubusercontent\.com/k4jlb/asl3-44net-tailscale/main/setup-44net-tailscale\.sh && sha256sum setup-44net-tailscale\.sh && sudo bash setup-44net-tailscale\.sh$" "+0 PROBLEM"
export F_SETUPDIR="$T/none"; run_check "$WB"
expect "older setup ran here, no copy: says older version" "+NEWER VERSION: the 44Net \+ Tailscale setup script 2\.0\.0 is on GitHub \(this node was set up with an older version\)"
WM=$(mkwg wg0); printf '# --- added by setup-44net-tailscale.sh (asl3-44net-tailscale-rules) ---\n' >>"$WM/wg0.conf"; run_check "$WM"
expect "rules block from an older setup counts as setup ran" "+set up with an older version"
# setup 2.2.0+ saves its version: that wins over everything else
mkdir -p "$T/state"; echo 2.0.0 >"$T/state/version"; export F_STATE="$T/state" F_SETUPDIR="$T/none $SD"; run_check "$WB"
expect "saved version equal to GitHub: no notice" "-NEWER VERSION"
echo 1.9.0 >"$T/state/version"; run_check "$(mkwg wg0)"
expect "saved version older than GitHub: notice" "+set up with 1\.9\.0\)"
reset_env; good_all; export F_GHCN="$SV" F_GHVER=2.0.0 F_SETUPDIR="$T/none $SD"
printf '#!/bin/sh\n# Written by setup-44net-tailscale.sh 2.0.0. Remove with: sudo bash setup-44net-tailscale.sh --undo\n' >"$T/dispatch"
export F_DISPATCH="$T/dispatch"; run_check "$(mkwg wg0)"
expect "installed helper is current (newest wins): no notice" "-NEWER VERSION"
reset_env; good_all; export F_GHVER=2.0.0; run_check "$(mkwg wg0)"
expect "no setup script on this node: no setup notice" "-setup script"
export F_GHVER='<html>9.9' F_GHCN='9.9.9; rm -rf /'; run_check "$(mkwg wg0)"
expect "odd answer from GitHub is ignored" "-NEWER VERSION" "-rm -rf"
reset_env; good_all; export F_GHCN=9.9.9 NO_UPDATE_CHECK=1; run_check "$(mkwg wg0)"; unset NO_UPDATE_CHECK
expect "NO_UPDATE_CHECK=1 skips it" "-NEWER VERSION"

# 13. Read-only: the script has no command that writes or changes anything
if sed 's/"[^"]*"//g' "$SCRIPT" | grep -nE '(^|[;&|[:space:]])(rm|mv|cp|tee|chattr|sed -i|ip (rule|route|link) (add|del|set)|firewall-cmd --(add|remove|set|reload|permanent)|nmcli (con|connection) (mod|up|down|add|delete)|systemctl (start|stop|restart|enable|disable)|tailscale (up|down|set|logout)|wg set|ufw (allow|deny|enable)|nft (add|delete|flush)|iptables -[ADIF])' | grep -v '^\s*[0-9]*:\s*#' | grep -vE '(more|run_|look_) "' ; then
  fail "read-only: found a command that changes something (above)"
else
  pass "read-only: no changing commands in the script"
fi

# 14. Colours: red PROBLEM + FIX line on a terminal; none when piped or with NO_COLOR
reset_env; good_all; export F_RULES=0 F_CLOCK=0
SCRIPT_CMD=$(command -v script); D=$(mkwg wg0); P="$T/ttypath"; mkdir -p "$P"
for f in "$STUBS"/*; do ln -sf "$f" "$P/"; done
for n in bash awk grep sed sort tail head tr date basename printf cat; do [[ -e "$P/$n" ]] || ln -s "$(command -v $n)" "$P/$n"; done
OUT=$(CHECK_NODE_UPTIME=99999 TERM=xterm PATH="$P" CHECK_NODE_WG_DIR="$D" "$SCRIPT_CMD" -qec "bash $SCRIPT" /dev/null 2>&1)
expect "terminal: PROBLEM red, FIX line, OK green" "+$(printf '\e')\\[1;31mPROBLEM" "+FIX:" "+$(printf '\e')\\[1;32mOK"
OUT=$(CHECK_NODE_UPTIME=99999 TERM=xterm NO_COLOR=1 PATH="$P" CHECK_NODE_WG_DIR="$D" "$SCRIPT_CMD" -qec "bash $SCRIPT" /dev/null 2>&1)
expect "NO_COLOR: no colour codes" "-$(printf '\e')\\[" "+PROBLEM"
run_check "$D"
expect "piped: no colour codes, FIX still shown" "-$(printf '\e')\\[" "+FIX:"
OUT=$(CHECK_NODE_UPTIME=99999 TERM=xterm PATH="$P" CHECK_NODE_WG_DIR="$D" "$SCRIPT_CMD" -qec "bash < $SCRIPT" /dev/null 2>&1)
expect "run as curl | sudo bash (script from stdin) works, coloured" "+$(printf '\e')\\[1;31mPROBLEM" "+Summary" "-bash: "

rm -rf "$T"
echo; echo "$PASS passed, $FAIL failed"
(( FAIL == 0 ))
