#!/usr/bin/env bash
# Tests for firewall-44net.sh. Run as root on a throw-away Linux box or container
# (NOT on a node). Uses network namespaces and the real kernel firewall:
#   node  ns: wg0 = 44.0.0.2 (stand-in for the 44Net tunnel), lan0 = 192.168.5.2
#   peer  ns: the "internet" (44.0.0.1) and the "home network" (192.168.5.1)
# For each firewall it sets up the rules, then checks for real which packets get in.
# systemctl and tailscale are replaced by small stand-ins (no systemd needed).
set -uo pipefail
HERE=$(cd "$(dirname "$0")" && pwd)
SCRIPT="$HERE/../firewall-44net.sh"
STUBS=$(mktemp -d); FAKESD=$(mktemp -d)
PASS=0; FAIL=0
pass() { echo "PASS  $*"; PASS=$((PASS+1)); }
fail() { echo "FAIL  $*"; FAIL=$((FAIL+1)); }

cat >"$STUBS/systemctl" <<STUB
#!/bin/bash
D=$FAKESD
unit() { for a in "\$@"; do case "\$a" in -*|is-active|is-enabled|enable|disable|daemon-reload) ;; *) echo "\$a";; esac; done | head -1; }
u=\$(unit "\$@")
case "\$1" in
  is-active|is-enabled) [[ -e "\$D/\$u" ]] ;;
  daemon-reload) exit 0 ;;
  enable)  [[ -e "/etc/systemd/system/\$u" ]] || exit 1; \$(sed -n 's/^ExecStart=//p' "/etc/systemd/system/\$u") && touch "\$D/\$u" ;;
  disable) [[ -e "/etc/systemd/system/\$u" ]] && \$(sed -n 's/^ExecStop=//p' "/etc/systemd/system/\$u"); rm -f "\$D/\$u" ;;
  *) exit 0 ;;
esac
STUB
printf '#!/bin/sh\n[ "$1" = ip ] && echo 100.64.0.9\nexit 0\n' >"$STUBS/tailscale"
chmod +x "$STUBS"/*

setup_ns() {
  ip netns del node 2>/dev/null; ip netns del peer 2>/dev/null
  ip netns add node; ip netns add peer
  ip link add wg0 netns node type veth peer name p44 netns peer
  ip link add lan0 netns node type veth peer name plan netns peer
  ip -n node addr add 44.0.0.2/24 dev wg0;   ip -n node link set wg0 up
  ip -n node addr add 192.168.5.2/24 dev lan0; ip -n node link set lan0 up
  ip -n peer addr add 44.0.0.1/24 dev p44;   ip -n peer link set p44 up
  ip -n peer addr add 192.168.5.1/24 dev plan; ip -n peer link set plan up
  ip -n node link set lo up; ip -n peer link set lo up
  # Listeners on the node: AllStar 4569/udp, EchoLink 5198/udp, VOTER 1667/udp, SSH 22/tcp, AMI 5038/tcp
  for p in 4569 5198 1667; do ip netns exec node socat -T1 UDP-RECVFROM:$p,fork EXEC:'echo pong' & done
  for p in 22 5038; do ip netns exec node socat TCP-LISTEN:$p,fork,reuseaddr EXEC:'echo pong' & done
  # A server on the "internet" for the node to call out to (tests that replies get back in)
  ip netns exec peer socat TCP-LISTEN:7000,fork,reuseaddr EXEC:'echo pong' &
  sleep 0.5
}
stop_ns() { kill $(jobs -p) 2>/dev/null; wait 2>/dev/null; ip netns del node 2>/dev/null; ip netns del peer 2>/dev/null; }

udp()  { ip netns exec peer timeout 2 socat -T1 - UDP:"$1":"$2" <<<"ping" 2>/dev/null | grep -q pong; }
tcp()  { ip netns exec peer timeout 2 socat -T1 - TCP:"$1":"$2",connect-timeout=1 </dev/null 2>/dev/null | grep -q pong; }
out()  { ip netns exec node timeout 2 socat -T1 - TCP:44.0.0.1:7000,connect-timeout=1 </dev/null 2>/dev/null | grep -q pong; }
expect() { # $1 open|closed, $2 label, rest = probe
  local want=$1 label=$2; shift 2
  if "$@"; then got=open; else got=closed; fi
  [[ "$got" == "$want" ]] && pass "$label is $want" || fail "$label: wanted $want, got $got"
}
run() { # answers on stdin; stdout+stderr
  ip netns exec node env PATH="$STUBS:$PATH" bash "$SCRIPT" "$@" 2>&1
}

check_tunnel_filtered() { # $1 name; $2 echolink open? (open|closed)
  expect open   "$1: AllStar 4569/udp over 44Net"      udp 44.0.0.2 4569
  expect "$2"   "$1: EchoLink 5198/udp over 44Net"     udp 44.0.0.2 5198
  expect closed "$1: VOTER 1667/udp over 44Net"        udp 44.0.0.2 1667
  expect closed "$1: SSH 22/tcp over 44Net"            tcp 44.0.0.2 22
  expect closed "$1: Node Control 5038/tcp over 44Net" tcp 44.0.0.2 5038
  expect open   "$1: SSH 22/tcp over home network"     tcp 192.168.5.2 22
  expect open   "$1: Node Control 5038 over home network" tcp 192.168.5.2 5038
  expect open   "$1: node calls out over 44Net and gets the reply" out
}
check_all_open() {
  expect open "$1: SSH 22/tcp over 44Net"  tcp 44.0.0.2 22
  expect open "$1: 5038/tcp over 44Net"    tcp 44.0.0.2 5038
  expect open "$1: AllStar over 44Net"     udp 44.0.0.2 4569
}

mkdir -p /etc/wireguard
[[ -e /etc/wireguard/wg0.conf ]] || printf '[Interface]\nAddress = 44.0.0.2/24\n' >/etc/wireguard/wg0.conf
rm -rf /var/lib/asl3-44net-firewall

# ---------- syntax ----------
bash -n "$SCRIPT" && pass "bash -n" || fail "bash -n"
if command -v shellcheck >/dev/null; then shellcheck -e SC2337 "$SCRIPT" &&   # SC2337: only matters for output over 4 KB; these lists are short
  pass "shellcheck" || fail "shellcheck"; fi

# ---------- nftables ----------
setup_ns
check_all_open "before"
o=$(printf '3\ny\nn\n' | run --dry-run)
grep -q "DRY RUN finished" <<<"$o" && pass "nftables dry run finishes" || fail "nftables dry run: $o"
ip netns exec node nft list tables | grep -q asl3 && fail "dry run changed something" || pass "dry run changed nothing"
o=$(printf '3\nno\n' | run)
grep -q "you chose to stop" <<<"$o" && pass "no firewall running: must type yes" || fail "typed-yes guard: $o"
# choice 3 nftables, type yes, EchoLink y, VOTER n, then y to each step
o=$(printf '3\nyes\ny\nn\ny\ny\ny\n' | run); echo "$o" | tail -3
check_tunnel_filtered nftables open
[[ -s /var/lib/asl3-44net-firewall/undo-commands ]] && pass "nftables: undo list written" || fail "no undo list"
o=$(printf '3\n' | run)
grep -q "already set up" <<<"$o" && pass "nftables: second run refuses to stack rules" || fail "second run: $o"
o=$(printf 'y\n' | run --undo); echo "$o" | tail -2
ip netns exec node nft list tables | grep -q asl3 && fail "nftables undo left table" || pass "nftables undo removed table"
[[ -e /etc/systemd/system/asl3-44net-firewall.service ]] && fail "undo left unit" || pass "undo removed unit and helper"
check_all_open "after nftables undo"
stop_ns

# ---------- iptables (with a user rule that must survive) ----------
setup_ns
ip netns exec node iptables -A INPUT -p tcp --dport 9999 -j ACCEPT    # the user's own rule
o=$(printf 'y\nn\nn\ny\n' | run); echo "$o" | tail -3
grep -q "What this will change" <<<"$o" && grep -q "Make all of these changes now?" <<<"$o" && pass "iptables: shows the list and asks once" || fail "no list / one question: $o"
[[ $(grep -c "Do this?" <<<"$o") == 0 ]] && pass "iptables: no question per change after y" || fail "still asks per change"

check_tunnel_filtered iptables closed
ip netns exec node iptables -C INPUT -p tcp --dport 9999 -j ACCEPT && pass "iptables: user's own rule kept" || fail "user rule lost"
[[ "$(ip netns exec node iptables -S INPUT | sed -n 2p)" == "-A INPUT -i wg0 -j ASL3_44NET" ]] && pass "iptables: jump is first in INPUT" || fail "jump not first"
printf 'y\n' | run --undo >/dev/null
ip netns exec node iptables -S | grep -q ASL3 && fail "iptables undo left rules" || pass "iptables undo removed chain and jump"
ip netns exec node iptables -C INPUT -p tcp --dport 9999 -j ACCEPT && pass "iptables: user's rule still there after undo" || fail "user rule lost by undo"
check_all_open "after iptables undo"
stop_ns

# ---------- the node's own strict nftables rules: say that they still count ----------
setup_ns
ip netns exec node nft add table inet mine
ip netns exec node nft 'add chain inet mine input { type filter hook input priority 0; policy drop; }'
before=$(ip netns exec node nft list table inet mine)
o=$(printf 'y\nn\nn\ny\n' | run)
grep -q "Your own nftables rules still count" <<<"$o" && grep -q "UDP 4569 on wg0" <<<"$o" && pass "own nftables rules: says they can still block AllStar" || fail "own nftables: $o"
[[ "$(ip netns exec node nft list table inet mine)" == "$before" ]] && pass "own nftables rules: not changed" || fail "own nftables rules changed"
printf 'y\n' | run --undo >/dev/null
stop_ns

# ---------- mismatch and none ----------
setup_ns
ip netns exec node iptables -A INPUT -p tcp --dport 9999 -j ACCEPT
o=$(printf 'n\n3\n' | run)
grep -q "Two firewalls fight" <<<"$o" && pass "chose nftables while iptables runs: stops" || fail "mismatch: $o"
o=$(printf 'n\n5\n' | run)
grep -q "Nothing changed" <<<"$o" && pass "none/unsure changes nothing" || fail "none: $o"
o=$(printf 'n\n2\n' | run)
grep -qE "Two firewalls|not running" <<<"$o" && pass "chose ufw while ufw is off: stops (never turns ufw on)" || fail "ufw off: $o"
# It finds the firewall itself: just pressing Enter uses the one that is running.
o=$( { echo; echo n; echo n; yes y; } | run --dry-run)
grep -q "This is your firewall: iptables" <<<"$o" && pass "detected firewall offered as the Enter choice" || fail "no Enter offer: $o"
grep -q "Firewall: iptables\|=== Firewall\|DRY RUN finished" <<<"$o" && ! grep -q "Nothing changed. This node" <<<"$o" && pass "Enter uses the detected firewall (iptables)" || fail "Enter did not use iptables: $o"
grep -q "DRY RUN finished" <<<"$o" && pass "Enter + dry run finishes, changes nothing" || fail "Enter dry run: $o"
stop_ns
setup_ns
o=$(printf '\n' | run)
grep -q "No firewall is running on this node" <<<"$o" && grep -q "Nothing changed" <<<"$o" && pass "no firewall: Enter changes nothing" || fail "no firewall Enter: $o"
stop_ns

# ---------- one question: Enter stops, s goes step by step ----------
setup_ns
ip netns exec node iptables -A INPUT -p tcp --dport 9999 -j ACCEPT
o=$(printf 'y\nn\nn\n\n' | run)
grep -q "Stopped. Nothing changed." <<<"$o" && ! ip netns exec node iptables -S | grep -q ASL3 && pass "Enter at the one question changes nothing" || fail "Enter at one question: $o"
o=$(printf 'y\nn\nn\ns\ny\ny\ny\n' | run)
[[ $(grep -c "Do this?" <<<"$o") == 3 ]] && pass "s = step by step: asks about each of the 3 changes" || fail "step by step: $o"
check_tunnel_filtered "iptables step by step" closed
printf 'y\n' | run --undo >/dev/null
stop_ns

# ---------- lockout guard: someone connected over the 44Net address ----------
setup_ns
# an SSH-like session that stays open: listener on the node, client on the "internet"
ip netns exec node python3 -c "import socket,time;s=socket.socket();s.setsockopt(1,2,1);s.bind(('0.0.0.0',2200));s.listen();c,_=s.accept();time.sleep(8)" &
sleep 0.5
ip netns exec peer python3 -c "import socket,time;c=socket.create_connection(('44.0.0.2',2200));time.sleep(8)" &
sleep 0.5
o=$(printf '3\nyes\n' | run)
grep -q "lock you out" <<<"$o" && pass "lockout guard stops when connected over 44Net" || fail "lockout guard: $o"
ip netns exec node nft list tables | grep -q asl3 && fail "lockout guard changed something" || pass "lockout guard changed nothing"
stop_ns

# ---------- ufw ----------
if command -v ufw >/dev/null; then
  setup_ns
  cp -a /etc/ufw /tmp/ufw-saved
  ip netns exec node ufw --force reset >/dev/null 2>&1
  ip netns exec node ufw default allow incoming >/dev/null    # a wide-open ufw (worst case)
  ip netns exec node ufw allow 22/tcp >/dev/null              # the user's own rule
  ip netns exec node ufw --force enable >/dev/null
  check_all_open "ufw before"
  o=$(printf 'y\ny\nn\ny\n' | run); echo "$o" | tail -12
  check_tunnel_filtered ufw open
  ip netns exec node ufw status | grep -q "^22/tcp" && pass "ufw: user's own rule kept" || fail "ufw user rule lost"
  o=$(printf 'y\n' | run)
  grep -q "not mixing" <<<"$o" && pass "ufw: second run refuses to stack rules" || fail "ufw second run: $o"
  printf 'y\n' | run --undo | tail -3
  ip netns exec node ufw show added | grep -q "on wg0" && fail "ufw undo left rules" || pass "ufw undo removed its rules"
  ip netns exec node ufw status | grep -q "^22/tcp" && pass "ufw: user's rule still there after undo" || fail "ufw undo removed user rule"
  check_all_open "after ufw undo"
  # empty ufw list (only default deny): rules must be appended in order
  ip netns exec node ufw --force reset >/dev/null 2>&1
  ip netns exec node ufw default deny incoming >/dev/null; ip netns exec node ufw --force enable >/dev/null
  o=$(printf 'y\nn\nn\ny\n' | run)
  expect open "ufw (empty list): AllStar over 44Net" udp 44.0.0.2 4569
  expect closed "ufw (empty list): SSH over 44Net" tcp 44.0.0.2 22
  printf 'y\n' | run --undo >/dev/null
  ip netns exec node ufw --force disable >/dev/null 2>&1
  rm -rf /etc/ufw; mv /tmp/ufw-saved /etc/ufw
  stop_ns
fi

# ---------- other tunnel names: "44net" (hand-made) and "wg44net" (AllStarLink web page) ----------
mv /etc/wireguard/wg0.conf /tmp/wg0.conf.saved
printf '[Interface]\nAddress = 44.0.0.2/24\n' >/etc/wireguard/44net.conf
setup_ns
ip -n node link set wg0 down; ip -n node link set wg0 name 44net; ip -n node link set 44net up
o=$(printf '3\nyes\nn\nn\ny\ny\ny\n' | run)
grep -q "tunnel found: 44net" <<<"$o" && pass "finds a hand-made tunnel named 44net" || fail "44net not found: $o"
expect open   "44net: AllStar over 44Net" udp 44.0.0.2 4569
expect closed "44net: SSH over 44Net"     tcp 44.0.0.2 22
expect open   "44net: SSH over home network" tcp 192.168.5.2 22
printf 'y\n' | run --undo >/dev/null
stop_ns
rm -f /etc/wireguard/44net.conf
# Web page tunnel: NetworkManager connection "44Net Connect", interface wg44net (nmcli stand-in)
touch "$FAKESD/NetworkManager"
cat >"$STUBS/nmcli" <<'NM'
#!/bin/bash
case "$*" in
  "-t -f UUID,TYPE,FILENAME connection show") echo 'abc-123:wireguard:/etc/NetworkManager/system-connections/44Net Connect.nmconnection' ;;
  "-g connection.interface-name connection show abc-123") echo wg44net ;;
  "-g ipv4.addresses connection show abc-123") echo 44.0.0.2/24 ;;
  *) exit 0 ;;
esac
NM
chmod +x "$STUBS/nmcli"
setup_ns
ip -n node link set wg0 down; ip -n node link set wg0 name wg44net; ip -n node link set wg44net up
o=$(printf '3\nyes\nn\nn\ny\ny\ny\n' | run)
grep -q "tunnel found: wg44net (made by the AllStarLink web page)" <<<"$o" && pass "finds the web page tunnel wg44net" || fail "wg44net not found: $o"
expect open   "wg44net: AllStar over 44Net" udp 44.0.0.2 4569
expect closed "wg44net: SSH over 44Net"     tcp 44.0.0.2 22
printf 'y\n' | run --undo >/dev/null
stop_ns
rm -f "$STUBS/nmcli" "$FAKESD/NetworkManager"
mv /tmp/wg0.conf.saved /etc/wireguard/wg0.conf

# ---------- firewalld (needs firewalld installed and a system D-Bus running) ----------
if command -v firewalld >/dev/null && [[ -S /run/dbus/system_bus_socket ]]; then
  cp -a /etc/firewalld /tmp/firewalld-saved
  # This node "uses" EchoLink (so the script offers it); VOTER is not used.
  MODS_MADE=0; [[ -e /etc/asterisk/modules.conf ]] || { mkdir -p /etc/asterisk; echo 'load => chan_echolink.so' >/etc/asterisk/modules.conf; MODS_MADE=1; }
  fwc() { ip netns exec node firewall-cmd "$@"; }
  start_fwd() {
    ip netns exec node firewalld --nofork --nopid >/dev/null 2>&1 &
    for _ in $(seq 30); do fwc --state >/dev/null 2>&1 && break; sleep 0.5; done
    touch "$FAKESD/firewalld"
  }
  stop_fwd() { pkill -f "firewalld --nofork" ; sleep 1; rm -f "$FAKESD/firewalld"; }
  asl3_like() {  # like ASL3: default zone allstarlink with SSH, Cockpit, 5038; services iax2/echolink/rtcm exist
    rm -rf /etc/firewalld/zones/*.xml
    if [[ "${1:-}" == svc ]]; then
      for x in "iax2 4569" "echolink 5198-5199" "rtcm 1667"; do set -- $x
        printf '<?xml version="1.0" encoding="utf-8"?>\n<service><short>%s</short><port protocol="udp" port="%s"/></service>\n' "$1" "$2" >/etc/firewalld/services/$1.xml
      done
    else rm -f /etc/firewalld/services/{iax2,echolink,rtcm}.xml; fi
    printf '<?xml version="1.0" encoding="utf-8"?>\n<zone><short>allstarlink</short><service name="ssh"/><port protocol="tcp" port="5038"/><port protocol="udp" port="4569"/><interface name="lan0"/>%s</zone>\n' "$2" >/etc/firewalld/zones/allstarlink.xml
    sed -i 's/^DefaultZone=.*/DefaultZone=allstarlink/' /etc/firewalld/firewalld.conf
  }

  # A: no ASL3 service files (ports used), tunnel sits in the shared allstarlink zone
  setup_ns; asl3_like nosvc '<interface name="wg0"/>'; start_fwd
  check_all_open "firewalld A before"
  o=$( { echo y; yes y; } | run --dry-run)
  grep -q "DRY RUN finished" <<<"$o" && pass "firewalld dry run finishes" || fail "firewalld dry run: $o"
  fwc --permanent --get-zones | grep -q 44NetConnect && fail "firewalld dry run changed something" || pass "firewalld dry run changed nothing"
  o=$( { echo y; yes y; } | run); echo "$o" | sed -n '/=== Firewall: firewalld/,$p' | head -60
  check_tunnel_filtered "firewalld A" open
  [[ "$(fwc --get-zone-of-interface=lan0)" == allstarlink ]] && pass "firewalld A: home network still in allstarlink" || fail "lan0 moved"
  fwc --permanent --zone=allstarlink --list-services | grep -qw ssh && pass "firewalld A: allstarlink zone not changed" || fail "allstarlink changed"
  o=$(printf '1\n' | run --dry-run </dev/null)
  printf 'y\n' | run --undo | tail -4
  [[ "$(fwc --get-zone-of-interface=wg0)" == allstarlink ]] && pass "firewalld A undo: wg0 back in allstarlink" || fail "A undo: wg0 in $(fwc --get-zone-of-interface=wg0)"
  fwc --permanent --get-zones | grep -q 44NetConnect && fail "A undo left zone" || pass "firewalld A undo: zone 44NetConnect removed"
  check_all_open "after firewalld A undo"
  stop_fwd; stop_ns

  # B: like the car node: wg0 already in its own 44NetConnect zone, but Cockpit-ish extras open there
  setup_ns; asl3_like svc ''
  printf '<?xml version="1.0" encoding="utf-8"?>\n<zone><short>44NetConnect</short><service name="iax2"/><service name="echolink"/><service name="ssh"/><port protocol="tcp" port="5038"/><interface name="wg0"/></zone>\n' >/etc/firewalld/zones/44NetConnect.xml
  start_fwd
  expect open "firewalld B before: SSH over 44Net" tcp 44.0.0.2 22
  o=$( { echo y; yes y; } | run); echo "$o" | sed -n '/=== Firewall: firewalld/,$p' | head -40; grep -q 'What this will change' <<<"$o" && [[ $(grep -c 'Do this?' <<<"$o") == 0 ]] && pass 'firewalld B: one list, one question' || fail 'firewalld B: one question'
  check_tunnel_filtered "firewalld B" open
  fwc --permanent --zone=44NetConnect --list-services | grep -qw iax2 && pass "firewalld B: uses ASL3 service name iax2" || fail "B: iax2 service missing"
  printf 'y\n' | run --undo | tail -3
  fwc --permanent --zone=44NetConnect --list-services | grep -qw ssh && pass "firewalld B undo: ssh put back" || fail "B undo ssh"
  fwc --permanent --zone=44NetConnect --list-ports | grep -q 5038 && pass "firewalld B undo: 5038 put back" || fail "B undo 5038"
  stop_fwd; stop_ns

  # C: only skipping (Enter to every step) must change nothing
  setup_ns; asl3_like svc '<interface name="wg0"/>'; start_fwd
  before=$(fwc --permanent --list-all-zones | md5sum)
  { echo y; yes n; } | run >/dev/null
  [[ "$(fwc --permanent --list-all-zones | md5sum)" == "$before" ]] && pass "firewalld C: answering no to every step changes nothing" || fail "C changed things"
  stop_fwd; stop_ns

  rm -rf /etc/firewalld; mv /tmp/firewalld-saved /etc/firewalld
  (( MODS_MADE )) && rm -f /etc/asterisk/modules.conf
fi

rm -rf "$STUBS" "$FAKESD"
echo; echo "passed: $PASS   failed: $FAIL"
(( FAIL == 0 ))
