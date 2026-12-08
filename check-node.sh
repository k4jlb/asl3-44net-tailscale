#!/usr/bin/env bash
# ==============================================================================
# check-node.sh : is my AllStarLink node healthy?
# Part of k4jlb/asl3-44net-tailscale. Maintained by K4JLB.
#
# LOOKS ONLY. It changes nothing on your node: no files, no settings, no
# firewall, no restarts. Safe to run any time, as often as you like.
#
# It checks AllStar, 44Net (if you have it) and Tailscale (if you have it),
# and how they get along. Works on a node with:
#   - AllStar + 44Net + Tailscale
#   - AllStar + Tailscale only (no 44Net)
#   - AllStar + 44Net only (no Tailscale)
# Things you do not use are skipped, not counted as problems.
# 44Net tunnels found by themselves: made by hand (wg0, 44net, ...) or by the
# AllStarLink web page's 44Net Connect page (wg44net).
#
# Usage:
#   sudo bash check-node.sh                    check everything
#   sudo bash check-node.sh --interface NAME   pick the 44Net tunnel yourself
#   bash check-node.sh --version
#
# WAIT AT LEAST 3 MINUTES after the node starts up (after a reboot, a power-up
# or running the setup script) before you run this. The 44Net tunnel and
# AllStar registration need that long to settle; too soon gives false PROBLEMs.
#
# Each line starts with:
#   OK       good
#   NOTE     information only, nothing to fix
#   PROBLEM  something to look at; the FIX line under it says what to do, and a
#            "Cut and paste this" line gives the command to copy. This check only PRINTS those
#            commands; it never runs them.
# On a terminal: OK is green, NOTE yellow, PROBLEM red. Set NO_COLOR=1 for none.
# ==============================================================================

set -uo pipefail   # no -e: a check that fails must not stop the others
SCRIPT_VERSION="1.0.0"

# Where to look (can be pointed elsewhere for testing only).
WG_DIR="${CHECK_NODE_WG_DIR:-/etc/wireguard}"
RESOLV="${CHECK_NODE_RESOLV:-/etc/resolv.conf}"
NM_DISPATCH="/etc/NetworkManager/dispatcher.d/90-asl3-44net-tailscale"

N_OK=0; N_NOTE=0; N_PROB=0
ME="$0"; [[ -f "$ME" ]] || ME="check-node.sh"   # when piped in (curl ... | sudo bash)
# Colours only on a real terminal (not when saved to a file), and not if NO_COLOR is set.
if [[ -t 1 && -z "${NO_COLOR:-}" && "${TERM:-dumb}" != "dumb" ]]; then
  C_OK=$'\e[1;32m'; C_NOTE=$'\e[1;33m'; C_PROB=$'\e[1;31m'; C_HEAD=$'\e[1m'; C_RUN=$'\e[1;36m'; C_END=$'\e[0m'
else
  C_OK=""; C_NOTE=""; C_PROB=""; C_HEAD=""; C_RUN=""; C_END=""
fi
LAST=""   # "prob" right after a PROBLEM line, so the hint under it is labelled FIX
say()  { echo "$*"; }
head_() { echo; echo "${C_HEAD}=== $* ===${C_END}"; }
ok()   { echo "  ${C_OK}OK       $*${C_END}"; N_OK=$((N_OK+1)); LAST=""; }
note() { echo "  ${C_NOTE}NOTE${C_END}     $*"; N_NOTE=$((N_NOTE+1)); LAST=""; }
prob() { echo "  ${C_PROB}PROBLEM  $*${C_END}"; N_PROB=$((N_PROB+1)); LAST="prob"; }
more() {                                         # a second line for the one above
  if [[ "$LAST" == prob ]]; then echo "  ${C_PROB}  FIX:${C_END}  $*"; else echo "           $*"; fi
}
# A command that fixes the PROBLEM above. Only PRINTED for you to copy; this check never runs it.
# Usage: run_ "command"  or  look_ "command" (a command that only shows something).
run_()  { echo "  ${C_PROB}  Cut and paste this to correct the issue in terminal:${C_END}"; echo "    ${C_RUN}$*${C_END}"; }
look_() { echo "  ${C_PROB}  Cut and paste this to see more:${C_END}"; echo "    ${C_RUN}$*${C_END}"; }
REPO_RAW="https://raw.githubusercontent.com/k4jlb/asl3-44net-tailscale/main"
SETUP_LINE="cd ~ && curl -fLO ${REPO_RAW}/setup-44net-tailscale.sh && sudo bash setup-44net-tailscale.sh"
FW_LINE="cd ~ && curl -fLO ${REPO_RAW}/firewall-44net.sh && sudo bash firewall-44net.sh --dry-run"
have() { command -v "$1" >/dev/null 2>&1; }

# ------------------------------------------------------------------------------
# Finding the 44Net tunnel (same rules as setup-44net-tailscale.sh)
# ------------------------------------------------------------------------------
valid_ifname() { [[ "$1" =~ ^[A-Za-z0-9_=+.-]{1,15}$ ]]; }
if_up()        { ip link show dev "$1" >/dev/null 2>&1; }
nm_active()    { have nmcli && systemctl is-active --quiet NetworkManager 2>/dev/null; }

# Hand-made: /etc/wireguard/NAME.conf with a 44.x Address. Prints "NAME wgquick".
wgquick_tunnels() {
  local f n
  for f in "$WG_DIR"/*.conf; do
    [[ -f "$f" ]] || continue
    n=$(basename "$f" .conf)
    valid_ifname "$n" || continue
    grep -qiE '^[[:space:]]*Address[[:space:]]*=[[:space:]]*([^#]*[,[:space:]])?44\.' "$f" 2>/dev/null || continue
    echo "$n wgquick"
  done
}

# Web page / NetworkManager: saved WireGuard connection with a 44.x address. Prints "NAME nm".
nm_tunnels() {
  nm_active || return 0
  local uuid type file ifn addr
  while IFS=: read -r uuid type file; do
    [[ "$type" == "wireguard" ]] || continue
    file="${file//\\:/:}"
    [[ "$file" == /etc/NetworkManager/* ]] || continue
    ifn=$(nmcli -g connection.interface-name connection show "$uuid" 2>/dev/null || true)
    addr=$(nmcli -g ipv4.addresses connection show "$uuid" 2>/dev/null || true)
    valid_ifname "$ifn" || continue
    [[ " ${addr//,/ } " =~ [[:space:]]44\. ]] || continue
    echo "$ifn nm"
  done < <(nmcli -t -f UUID,TYPE,FILENAME connection show 2>/dev/null || true)
}

# Anything that is up right now with a 44.x address (catches other setups). Prints "NAME live".
live_tunnels() {
  ip -4 -o addr show 2>/dev/null | awk '$4 ~ /^44\./ {print $2" live"}' | sort -u
}

WG_IF=""; WG_KIND=""; WANT_IF=""; PICK_MSG=""
pick_tunnel() {
  local -a names=() kinds=() upi=()
  local n k i seen list=""
  while read -r n k; do
    [[ -n "$n" ]] || continue
    seen=0
    for i in "${!names[@]}"; do
      if [[ "${names[$i]}" == "$n" ]]; then
        seen=1
        [[ "${kinds[$i]}" == "live" ]] && kinds[i]="$k"
      fi
    done
    (( seen )) || { names+=("$n"); kinds+=("$k"); }
  done < <(wgquick_tunnels; nm_tunnels; live_tunnels)
  for i in "${!names[@]}"; do list+="${names[$i]} "; done
  list="${list% }"

  if [[ -n "$WANT_IF" ]]; then
    for i in "${!names[@]}"; do
      [[ "${names[$i]}" == "$WANT_IF" ]] && { WG_IF="$WANT_IF"; WG_KIND="${kinds[$i]}"; return 0; }
    done
    if [[ -f "${WG_DIR}/${WANT_IF}.conf" ]] || if_up "$WANT_IF"; then
      WG_IF="$WANT_IF"; WG_KIND="wgquick"; return 0
    fi
    PICK_MSG="no 44Net tunnel named '${WANT_IF}' was found (found: ${list:-none})"
    return 2
  fi
  case "${#names[@]}" in
    0) return 1 ;;                                   # no 44Net on this node
    1) WG_IF="${names[0]}"; WG_KIND="${kinds[0]}"; return 0 ;;
  esac
  for i in "${!names[@]}"; do if_up "${names[$i]}" && upi+=("$i"); done
  if (( ${#upi[@]} == 1 )); then
    WG_IF="${names[${upi[0]}]}"; WG_KIND="${kinds[${upi[0]}]}"; return 0
  elif (( ${#upi[@]} > 1 )); then
    PICK_MSG="more than one 44Net tunnel is running (${list}). Two tunnels for one node fight each other: stop the one you do not use."
  else
    PICK_MSG="found more than one 44Net tunnel (${list}) and none is running."
  fi
  return 2
}

# ------------------------------------------------------------------------------
# The checks
# ------------------------------------------------------------------------------
HAS_44=0; HAS_TS=0; TS_IP=""

check_allstar() {
  head_ "1. AllStar"
  if ! have asterisk; then
    prob "AllStar (Asterisk) is not installed here"
    more "Run this check on your AllStarLink node. Nothing to fix here."
    return
  fi
  if systemctl is-active --quiet asterisk 2>/dev/null; then
    ok "AllStar (Asterisk) is running"
  else
    prob "AllStar (Asterisk) is not running"
    more "Start AllStar again with the command below, wait 3 minutes, then run this check again."
    run_ "sudo systemctl restart asterisk"
    return
  fi
  local reg http_reg nodes
  reg=$(asterisk -rx "iax2 show registry" 2>/dev/null)
  http_reg=$(asterisk -rx "rpt show registrations" 2>/dev/null)
  [[ "$http_reg" == *"No such command"* ]] && http_reg=""
  if printf '%s\n%s\n' "$reg" "$http_reg" | grep -qw "Registered"; then
    ok "node is registered with AllStarLink"
  elif [[ -z "$reg$http_reg" ]]; then
    prob "could not ask AllStar about registration"
    more "Wait at least 3 minutes after start-up and run this check again. If it stays, restart AllStar:"
    run_ "sudo systemctl restart asterisk"
  else
    prob "node is not registered with AllStarLink yet"
    more "Normal right after a reboot: wait at least 3 minutes after start-up and run this check again."
    more "Still not registered after that? Restart AllStar, wait 3 minutes, check again:"
    run_ "sudo systemctl restart asterisk"
  fi
  nodes=$(asterisk -rx "rpt localnodes" 2>/dev/null | grep -oE '^[[:space:]]*[0-9]{4,7}[[:space:]]*$' | tr -d ' ' | tr '\n' ' ')
  [[ -n "${nodes// /}" ]] && note "node number(s) on this computer: ${nodes% }"
}

check_44net() {
  head_ "2. 44Net tunnel"
  pick_tunnel; local r=$?
  if (( r == 1 )); then
    note "no 44Net tunnel on this node. Fine if you do not use 44Net; 44Net checks skipped."
    return
  elif (( r == 2 )); then
    HAS_44=1; WG_IF=""
    prob "$PICK_MSG"
    more "Stop the tunnel you do not use, or tell this check which one to look at (put its name in place of NAME):"
    run_ "sudo bash ${ME} --interface NAME"
    return
  fi
  HAS_44=1
  local how="made by hand"
  [[ "$WG_KIND" == "nm" ]] && how="made by the AllStarLink web page"
  [[ "$WG_KIND" == "live" ]] && how="found running"
  note "44Net tunnel: ${WG_IF} (${how})"

  if ! if_up "$WG_IF"; then
    prob "${WG_IF} is not running"
    if [[ "$WG_KIND" == "nm" ]]; then
      more "Start it on the AllStarLink web page (44Net Connect page), then run this check again."
    else
      more "Start it with the command below (best done at the node or on your home network):"
      run_ "sudo systemctl start wg-quick@${WG_IF}"
      more "If it will not start:"
      look_ "sudo systemctl status wg-quick@${WG_IF}"
    fi
    return
  fi
  local addr hs age now ip
  addr=$(ip -4 -o addr show dev "$WG_IF" 2>/dev/null | awk '{print $4}' | head -1)
  ok "${WG_IF} is running, 44Net address ${addr:-unknown}"
  if have wg; then
    hs=$(wg show "$WG_IF" latest-handshakes 2>/dev/null | awk '{print $2}' | sort -n | tail -1)
    now=$(date +%s)
    if [[ -n "${hs:-}" && "$hs" != "0" ]]; then
      age=$(( now - hs ))
      if (( age < 180 )); then
        ok "talking to the 44Net server (last handshake ${age} seconds ago)"
      else
        prob "no recent contact with the 44Net server (last handshake ${age} seconds ago, should be under 180)"
        more "Check the node has internet. Right after a reboot, wait at least 3 minutes and run this check again."
        more "If it stays, a restart usually fixes it (you will need to log back in afterwards):"
        run_ "sudo reboot"
      fi
    else
      prob "the 44Net server has not answered yet (no handshake)"
      more "Right after a reboot, wait at least 3 minutes and run this check again."
      more "If it stays, the node's clock or internet may be off. This shows the clock (look for 'synchronized: yes'):"
      look_ "timedatectl"
    fi
  else
    note "the 'wg' command is missing, so the handshake was not checked"
  fi
  if have curl; then
    ip=$(curl -4 -s --max-time 10 https://ifconfig.me 2>/dev/null || true)
    if [[ "$ip" == 44.* ]]; then
      ok "the internet sees this node as ${ip} (through 44Net)"
    elif [[ -n "$ip" ]]; then
      # Split tunnel (web page option): only AllStar traffic goes through 44Net.
      note "the internet sees this node as ${ip}, not a 44.x address. Fine if your 44Net is set to split tunnel; with a full tunnel it should be 44.x."
    else
      note "could not ask the internet which address it sees (no answer from ifconfig.me)"
    fi
  fi
}

check_tailscale() {
  head_ "3. Tailscale"
  if ! have tailscale; then
    note "Tailscale is not installed. Fine if you do not use it; Tailscale checks skipped."
    return
  fi
  HAS_TS=1
  if ! systemctl is-active --quiet tailscaled 2>/dev/null; then
    prob "Tailscale is installed but not running"
    more "Start it with:"
    run_ "sudo systemctl enable --now tailscaled"
    return
  fi
  TS_IP=$(tailscale ip -4 2>/dev/null | head -1)
  if tailscale status >/dev/null 2>&1 && [[ -n "$TS_IP" ]]; then
    ok "Tailscale is up and logged in: ${TS_IP}"
  else
    prob "Tailscale is running but not logged in"
    more "Log in with the command below. It prints a web link: open it and sign in."
    run_ "sudo tailscale up --accept-dns=false"
  fi
}

# Only when 44Net and Tailscale are both here: the rules from setup-44net-tailscale.sh.
check_together() {
  head_ "4. 44Net and Tailscale together"
  if (( ! HAS_44 || ! HAS_TS )); then
    note "only needed when a node has both 44Net and Tailscale; skipped"
    return
  fi
  local -a must=("4900|fwmark 0x80000/0xff0000 lookup main" "5000|to 100.64.0.0/10 lookup 52")
  local -a clock=("5001|ipproto udp dport 123 lookup main" "5002|ipproto udp dport 53 lookup main" "5003|ipproto tcp dport 53 lookup main")
  local entry prio sel rules miss=0 cmiss=0
  rules=$(ip rule show 2>/dev/null)
  for entry in "${must[@]}"; do
    prio="${entry%%|*}"; sel="${entry#*|}"
    # Match the number too: Tailscale has its own look-alike rule at 5210.
    if grep "^${prio}:" <<<"$rules" | grep -qF "$sel"; then :; else miss=1; fi
  done
  for entry in "${clock[@]}"; do
    prio="${entry%%|*}"; sel="${entry#*|}"
    if grep "^${prio}:" <<<"$rules" | grep -qF "$sel"; then :; else cmiss=1; fi
  done
  if (( miss )); then
    prob "the rules that keep Tailscale out of the 44Net tunnel are missing (4900, 5000)"
    more "Tailscale may stop working after a reboot. Run the setup script (README step 3); it asks before changing anything:"
    run_ "$SETUP_LINE"
  else
    ok "Tailscale is kept out of the 44Net tunnel (rules 4900 and 5000)"
  fi
  if (( cmiss )); then
    note "power-cut clock fix (rules 5001-5003) is not in place. Running the latest setup-44net-tailscale.sh adds it."
  else
    ok "power-cut clock fix is in place (rules 5001-5003)"
  fi
  if [[ "$WG_KIND" == "nm" ]]; then
    if [[ -f "$NM_DISPATCH" ]] && grep -q 'setup-44net-tailscale' "$NM_DISPATCH" 2>/dev/null; then
      ok "rules helper for the web page tunnel is installed"
    else
      prob "rules helper for the web page tunnel is missing; the rules will not come back after a reboot"
      more "Run the setup script again (README step 3); it asks before changing anything:"
      run_ "$SETUP_LINE"
    fi
  fi
}

check_firewall() {
  head_ "5. Firewall (looked at only)"
  local zone open_list extra
  if have firewall-cmd && systemctl is-active --quiet firewalld 2>/dev/null; then
    ok "firewall is running (firewalld)"
    if (( HAS_44 )) && [[ -n "$WG_IF" ]] && if_up "$WG_IF"; then
      zone=$(firewall-cmd --get-zone-of-interface="$WG_IF" 2>/dev/null)
      [[ -z "$zone" || "$zone" == "no zone" ]] && zone=$(firewall-cmd --get-default-zone 2>/dev/null)
      open_list="$(firewall-cmd --zone="$zone" --list-services 2>/dev/null) $(firewall-cmd --zone="$zone" --list-ports 2>/dev/null)"
      # shellcheck disable=SC2086  # one service or port per line
      extra=$(printf '%s\n' $open_list | grep -vxE 'iax2|echolink|rtcm|voter|4569/udp|5198-5199/udp|5198/udp|5199/udp|1667/udp' | tr '\n' ' ')
      if [[ -z "${extra// /}" ]]; then
        ok "your public 44Net address only lets in AllStar (and EchoLink/VOTER if set): zone ${zone}"
      else
        prob "your public 44Net address (zone ${zone}) is also open to the whole internet for: ${extra% }"
        more "Close what you do not need there. The firewall helper (README step 4) shows what it would close; this first command changes nothing:"
        run_ "$FW_LINE"
      fi
    fi
    if (( HAS_TS )); then
      zone=$(firewall-cmd --get-zone-of-interface=tailscale0 2>/dev/null)
      [[ -z "$zone" || "$zone" == "no zone" ]] && zone="$(firewall-cmd --get-default-zone 2>/dev/null) (the default)"
      note "Tailscale uses firewall zone ${zone}; only your own devices can reach it"
    fi
    return
  fi
  if have ufw && ufw status 2>/dev/null | grep -q '^Status: active'; then
    ok "firewall is running (ufw)"
    (( HAS_44 )) && note "this check does not read ufw rules. See them with:  sudo ufw status verbose"
    return
  fi
  if have nft && nft list table inet asl3_44net_fw >/dev/null 2>&1; then
    ok "firewall rules from firewall-44net.sh are in place (nftables)"; return
  fi
  if have iptables && iptables -S ASL3_44NET >/dev/null 2>&1; then
    ok "firewall rules from firewall-44net.sh are in place (iptables)"; return
  fi
  if (( HAS_44 )); then
    if have nft && [[ -n "$(nft list ruleset 2>/dev/null)" ]]; then
      note "nftables rules found; this check can not tell what they allow on 44Net"
    else
      prob "no firewall found, and your 44Net address is public (anyone on the internet can reach it)"
      more "Set one up. The firewall helper (README step 4) shows what it would do; this first command changes nothing:"
      run_ "$FW_LINE"
    fi
  else
    note "no firewall running. Fine for a node at home behind a router; a node with its own public address should have one."
  fi
}

check_ipv6() {
  head_ "6. IPv6"
  local v6
  v6=$(ip -6 -o addr show scope global 2>/dev/null | awk '{print $2" "$4}')
  if [[ -z "$v6" ]]; then
    ok "IPv6 is off (no public IPv6 addresses)"
  elif (( HAS_44 )); then
    prob "IPv6 is on. With 44Net, IPv6 traffic can go around the tunnel (common on phone hotspots):"
    while read -r line; do echo "           $line"; done <<<"$v6"
    more "The setup script turns it off (README step 3); it asks before changing anything:"
    run_ "$SETUP_LINE"
  else
    note "IPv6 is on. Fine without 44Net."
  fi
}

check_dns() {
  head_ "7. Name lookups (DNS)"
  if getent ahostsv4 register.allstarlink.org >/dev/null 2>&1; then
    ok "name lookups work (register.allstarlink.org found)"
  else
    prob "name lookups do not work, so the node can not find AllStarLink servers"
    more "First check the node has internet (Wi-Fi or hotspot connected). This shows the DNS servers it uses:"
    look_ "cat ${RESOLV}"
    more "Fine to have 1.1.1.1 and 8.8.8.8 there. A restart often fixes it:"
    run_ "sudo reboot"
  fi
}

summary() {
  echo
  echo "${C_HEAD}=== Summary ===${C_END}"
  echo "  ${C_OK}${N_OK} OK${C_END}, ${C_NOTE}${N_NOTE} NOTE${C_END}, ${C_PROB}${N_PROB} PROBLEM${C_END}"
  if (( N_PROB == 0 )); then
    echo "  ${C_OK}Your node looks healthy.${C_END}"
  else
    echo "  ${C_PROB}Something needs a look: read the red PROBLEM lines. Under each: what to do, and a command to cut and paste.${C_END}"
    echo "  Just rebooted? Wait at least 3 minutes after start-up and run this check again first."
  fi
  echo "  This check changed nothing on your node."
}

# ------------------------------------------------------------------------------
while (( $# )); do
  case "$1" in
    --version)     echo "$SCRIPT_VERSION"; exit 0 ;;
    -h|--help)     sed -n '2,32p' "$0" 2>/dev/null || echo "See https://github.com/k4jlb/asl3-44net-tailscale"; exit 0 ;;
    --interface)   shift; WANT_IF="${1:-}" ;;
    --interface=*) WANT_IF="${1#*=}" ;;
    *) echo "Unknown option '$1' (use --interface NAME, --version or --help)" >&2; exit 2 ;;
  esac
  shift
done
if [[ -n "$WANT_IF" ]] && ! valid_ifname "$WANT_IF"; then
  echo "'${WANT_IF}' is not a valid tunnel name" >&2; exit 2
fi
if [[ $EUID -ne 0 ]]; then
  echo "Please run it with sudo:  sudo bash ${ME}" >&2
  echo "(It only looks. It needs sudo to read the tunnel and AllStar status.)" >&2
  exit 2
fi
have ip || { echo "The 'ip' command is missing; this does not look like a Linux node." >&2; exit 2; }

say "Node check ${SCRIPT_VERSION} (looks only, changes nothing)   $(date '+%Y-%m-%d %H:%M')"
say "Wait at least 3 minutes after the node starts up before trusting these results."
up=$(awk '{print int($1)}' /proc/uptime 2>/dev/null)
if [[ -n "${up:-}" ]] && (( up < 180 )); then
  say "*** The node started only ${up} seconds ago. Some lines may say PROBLEM just because it is too soon."
  say "*** Wait $(( 180 - up )) more seconds and run this check again."
fi
check_allstar
check_44net
check_tailscale
check_together
check_firewall
check_ipv6
check_dns
summary
(( N_PROB == 0 ))
