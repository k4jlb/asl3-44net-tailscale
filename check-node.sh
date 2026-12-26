#!/usr/bin/env bash
# ==============================================================================
# check-node.sh : is my AllStarLink node healthy?
# https://github.com/k4jlb/asl3-check-node  Maintained by K4JLB.
# (It started in k4jlb/asl3-44net-tailscale and now has its own page.)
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
#   PROBLEM  something to look at; the FIX line under it says what to do.
#            Only for simple things (start AllStar, start the tunnel, log in to
#            Tailscale, restart) it also shows a command to cut and paste; those
#            change no files. Firewall and setup problems are reported only, with
#            the README step that fixes them. This check never runs any fix itself.
# On a terminal: OK is green, NOTE yellow, PROBLEM red. Set NO_COLOR=1 for none.
# At the top, a red NEWER VERSION line shows when GitHub has a newer Check Node,
# or a newer 44Net + Tailscale setup script than the one that set up this node
# (NO_UPDATE_CHECK=1 to skip).
# ==============================================================================

set -uo pipefail   # no -e: a check that fails must not stop the others
SCRIPT_VERSION="1.8.0"

# Where to look (can be pointed elsewhere for testing only).
WG_DIR="${CHECK_NODE_WG_DIR:-/etc/wireguard}"
RESOLV="${CHECK_NODE_RESOLV:-/etc/resolv.conf}"
NM_DISPATCH="/etc/NetworkManager/dispatcher.d/90-asl3-44net-tailscale"
AST_DIR="${CHECK_NODE_AST_DIR:-/etc/asterisk}"
SETUP_STATE="${CHECK_NODE_STATE_DIR:-/var/lib/asl3-44net-tailscale}"   # setup 2.2.0+ saves its version here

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
  if [[ "$LAST" == prob ]]; then echo "  ${C_PROB}  FIX:${C_END}  $*"; LAST=""; else echo "           $*"; fi
}
why_() { echo "           $*"; }                  # explains the PROBLEM above; the FIX line still follows
# A command that fixes the PROBLEM above. Only PRINTED for you to copy; this check never runs it.
# Usage: run_ "command"  or  look_ "command" (a command that only shows something).
run_()  { echo "  ${C_PROB}  Cut and paste this to correct the issue in terminal:${C_END}"; echo "    ${C_RUN}$*${C_END}"; }
look_() { echo "  ${C_PROB}  Cut and paste this to see more (changes nothing):${C_END}"; echo "    ${C_RUN}$*${C_END}"; }
safe_() { echo "  ${C_OK}  Safe:${C_END} $*"; }
undo_() { echo "  ${C_NOTE}  To go back to where you were (only if needed):${C_END}"; echo "    ${C_RUN}$*${C_END}"; }
# Bigger fixes are never printed as commands: the check only says what is wrong and
# which README step fixes it, so a working node is never changed by a pasted line.
fix_setup() {
  more "Run the 44Net + Tailscale setup script, Step 3 on its GitHub page:"
  echo "           https://github.com/k4jlb/asl3-44net-tailscale"
  echo "           It shows what it will change and asks first, keeps a backup, and has --undo."
}
fix_firewall() {
  more "Your choice how to fix it. The optional firewall helper, Step 4 on the 44Net + Tailscale GitHub page:"
  echo "           https://github.com/k4jlb/asl3-44net-tailscale"
  echo "           It first shows what it would change without changing anything, makes a backup,"
  echo "           asks once before it changes anything, and has a remove option. Or close them yourself."
}
have() { command -v "$1" >/dev/null 2>&1; }
# Ask a program something, but wait 10 seconds at most, so a stuck program cannot hang this check.
ask_() {
  if have timeout; then timeout --foreground -k 2 10 "$@" </dev/null; else "$@" </dev/null; fi
}

# ------------------------------------------------------------------------------
# Is a newer version on GitHub? Reads two tiny version numbers from GitHub (the
# top of check-node.sh on this tool's page, and the 44Net + Tailscale setup
# script's VERSION file, which only matters if that script set up this node). Downloads nothing else, installs
# nothing, saves nothing, sends nothing about this node. Gives up after 5 seconds
# and says nothing at all when GitHub cannot be reached. NO_UPDATE_CHECK=1 skips it.
# ------------------------------------------------------------------------------
GH_RAW="${CHECK_NODE_GH_RAW:-https://raw.githubusercontent.com/k4jlb/asl3-check-node/main}"   # Check Node itself
SETUP_RAW="${CHECK_NODE_SETUP_RAW:-https://raw.githubusercontent.com/k4jlb/asl3-44net-tailscale/main}"   # the setup script
SETUP_PAGE="https://github.com/k4jlb/asl3-44net-tailscale"
NEWER=0
ver_ok() { [[ "$1" =~ ^[0-9]+(\.[0-9]+){1,3}$ ]]; }
ver_gt() { [[ "$1" != "$2" && "$(printf '%s\n%s\n' "$1" "$2" | sort -V | tail -n 1)" == "$1" ]]; }
gh_get() { curl -fsS --max-time 5 --connect-timeout 3 --max-filesize 65536 -A asl3-check-node "$@" 2>/dev/null; }
# The setup script version that set this node up. Prints nothing when the setup
# script never ran here (a node set up by hand): then there is nothing to update,
# even if a copy of the script was downloaded (for example to run --check).
# Prints "older" when it ran but an old version that did not save its number.
setup_version_here() {
  local d f v best="" ran=0 dirs="${CHECK_NODE_SETUP_DIRS:-}"
  # 1. Setup 2.2.0 and later save their version.
  f="$SETUP_STATE/version"
  if [[ -f "$f" && -r "$f" ]]; then
    v=$(head -c 32 "$f" 2>/dev/null | head -n 1 | tr -d '\r[:space:]')
    if ver_ok "$v"; then echo "$v"; return 0; fi
  fi
  # 2. Older versions: signs that the setup script really ran here.
  for f in "$WG_DIR"/*.conf.before-setup; do [[ -f "$f" ]] && ran=1; done
  for f in "$WG_DIR"/*.conf; do [[ -f "$f" ]] && grep -q 'asl3-44net-tailscale-rules' "$f" 2>/dev/null && ran=1; done
  if [[ -z "$dirs" ]]; then
    dirs="/root $PWD"
    if [[ -n "${SUDO_USER:-}" && "$SUDO_USER" =~ ^[A-Za-z0-9._-]+$ && -d "/home/$SUDO_USER" ]]; then dirs="/home/$SUDO_USER $dirs"; fi
  fi
  for d in $dirs; do
    f="$d/setup-44net-tailscale.sh"; [[ -f "$f" && -r "$f" ]] || continue
    v=$(head -n 60 "$f" 2>/dev/null | sed -n 's/^SCRIPT_VERSION="\([0-9.]*\)".*/\1/p' | head -n 1)
    if ver_ok "$v" && { [[ -z "$best" ]] || ver_gt "$v" "$best"; }; then best="$v"; fi
  done
  f="${CHECK_NODE_NM_DISPATCH:-$NM_DISPATCH}"
  if [[ -f "$f" && -r "$f" ]]; then
    v=$(head -n 3 "$f" 2>/dev/null | sed -n 's/^# Written by setup-44net-tailscale\.sh \([0-9][0-9.]*[0-9]\)\..*/\1/p' | head -n 1)
    if ver_ok "$v"; then
      ran=1
      { [[ -z "$best" ]] || ver_gt "$v" "$best"; } && best="$v"
    fi
  fi
  (( ran )) || return 0              # set up by hand: no setup version to compare
  echo "${best:-older}"
}
check_updates() {
  [[ -n "${NO_UPDATE_CHECK:-}" ]] && return 0
  have curl || return 0
  local out gv="" gc="" mine k v
  # both questions at the same time, so the longest wait is about 5 seconds
  out=$( { ( printf 'V %s\n' "$(gh_get "$SETUP_RAW/VERSION" | head -c 64 | head -n 1 | tr -d '\r[:space:]')" ) &
           ( printf 'C %s\n' "$(gh_get -r 0-4095 "$GH_RAW/check-node.sh" | sed -n 's/^SCRIPT_VERSION="\([0-9.]*\)".*/\1/p' | head -n 1)" ) &
           wait; } 2>/dev/null )
  while read -r k v; do
    case "$k" in V) gv="$v" ;; C) gc="$v" ;; esac
  done <<<"$out"
  if ver_ok "$gc" && ver_gt "$gc" "$SCRIPT_VERSION"; then
    NEWER=1
    echo "${C_PROB}NEWER VERSION: Check Node ${gc} is on GitHub (this one is ${SCRIPT_VERSION}).${C_END}"
    echo "  To get it and run it, cut and paste this in terminal:"
    echo "    cd ~ && curl -fLO ${GH_RAW}/check-node.sh && sudo bash check-node.sh"
  fi
  mine=$(setup_version_here)
  if ver_ok "$gv" && { [[ "$mine" == older ]] || { ver_ok "$mine" && ver_gt "$gv" "$mine"; }; }; then
    NEWER=1
    if [[ "$mine" == older ]]; then
      echo "${C_PROB}NEWER VERSION: the 44Net + Tailscale setup script ${gv} is on GitHub (this node was set up with an older version).${C_END}"
    else
      echo "${C_PROB}NEWER VERSION: the 44Net + Tailscale setup script ${gv} is on GitHub (this node was set up with ${mine}).${C_END}"
    fi
    echo "  What is new and how to update: ${SETUP_PAGE}#what-is-new-and-how-to-update"
    echo "  To update, cut and paste this in terminal (it shows its changes and asks before changing anything):"
    echo "    ${C_RUN}cd ~ && curl -fLO https://raw.githubusercontent.com/k4jlb/asl3-44net-tailscale/main/setup-44net-tailscale.sh && sha256sum setup-44net-tailscale.sh && sudo bash setup-44net-tailscale.sh${C_END}"
  fi
  return 0
}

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
HAS_44=0; HAS_TS=0; TS_IP=""; FW_STATE=""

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
    safe_ "changes no files or settings. AllStar links drop for a few seconds."
    return
  fi
  local reg http_reg nodes n unreg=""
  reg=$(ask_ asterisk -rx "iax2 show registry" 2>/dev/null)
  http_reg=$(ask_ asterisk -rx "rpt show registrations" 2>/dev/null)
  [[ "$http_reg" == *"No such command"* ]] && http_reg=""
  nodes=$(ask_ asterisk -rx "rpt localnodes" 2>/dev/null | grep -oE '^[[:space:]]*[0-9]{4,7}[[:space:]]*$' | tr -d ' ' | tr '\n' ' ')
  nodes="${nodes% }"
  if grep -qw "Registered" <<<"${reg}"$'\n'"${http_reg}"; then
    # More than one node here: is one of them trying to register without success?
    for n in $nodes; do
      grep -w -- "$n" <<<"${reg}"$'\n'"${http_reg}" | awk '/(^|[^A-Za-z])Registered([^A-Za-z]|$)/ {good=1} END {exit !(NR && !good)}' && unreg+="${n} "
    done
    if [[ -z "$unreg" ]]; then
      ok "node is registered with AllStarLink"
    else
      prob "not registered with AllStarLink: node ${unreg% } (another node on this computer is registered)"
      more "Right after a reboot, wait at least 3 minutes and run this check again. If it stays, check that node's number and password in its AllStarLink settings."
    fi
  elif [[ -z "$reg$http_reg" ]]; then
    prob "could not ask AllStar about registration"
    more "Wait at least 3 minutes after start-up and run this check again. If it stays, restart AllStar:"
    run_ "sudo systemctl restart asterisk"
    safe_ "changes no files or settings. AllStar links drop for a few seconds."
  else
    prob "node is not registered with AllStarLink yet"
    more "Normal right after a reboot: wait at least 3 minutes after start-up and run this check again."
    more "Still not registered after that? Restart AllStar, wait 3 minutes, check again:"
    run_ "sudo systemctl restart asterisk"
    safe_ "changes no files or settings. AllStar links drop for a few seconds."
  fi
  if [[ "$nodes" == *" "* ]]; then note "AllStar node numbers on this computer: ${nodes}"
  elif [[ -n "$nodes" ]]; then note "AllStar node number on this computer: ${nodes}"; fi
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
    look_ "sudo bash ${ME} --interface NAME"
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
      # restart, not start: after "wg-quick down" by hand the service still counts as started
      run_ "sudo systemctl restart wg-quick@${WG_IF}"
      safe_ "changes no files or settings; it only starts the tunnel. To stop it again: sudo systemctl stop wg-quick@${WG_IF}"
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
      age=$(( now - hs )); (( age < 0 )) && age=0
      if (( age < 180 )); then
        ok "talking to the 44Net server (last handshake $(fmt_dur "$age") ago)"
      else
        prob "no recent contact with the 44Net server (last handshake $(fmt_dur "$age") ago, should be under 3 minutes)"
        more "Check the node has internet. Right after a reboot, wait at least 3 minutes and run this check again."
        more "If it stays, a restart usually fixes it (you will need to log back in afterwards):"
        run_ "sudo reboot"
        safe_ "a restart changes no files or settings."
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
    [[ "$ip" =~ ^[0-9]{1,3}(\.[0-9]{1,3}){3}$ ]] || ip=""   # not an address (an error page): no answer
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
    safe_ "changes no files; it starts Tailscale now and at every boot."
    undo_ "sudo systemctl disable --now tailscaled"
    return
  fi
  local st rc
  TS_IP=$(ask_ tailscale ip -4 2>/dev/null | head -1)
  st=$(ask_ tailscale status 2>&1); rc=$?
  if (( rc == 0 )) && [[ -n "$TS_IP" ]]; then
    ok "Tailscale is up and logged in: ${TS_IP}"
  elif (( rc == 124 || rc == 137 )); then
    prob "Tailscale did not answer within 10 seconds"
    more "Wait a minute and run this check again. If it stays:"
    look_ "sudo systemctl status tailscaled --no-pager"
  elif [[ "$st" == *"Tailscale is stopped"* ]]; then
    prob "Tailscale is switched off on this node"
    more "Switch it back on with:"
    run_ "sudo tailscale up"
    safe_ "it comes back with the login and settings it had."
    undo_ "sudo tailscale down"
  else
    prob "Tailscale is running but not logged in"
    more "Log in with the command below. It prints a web link: open it and sign in."
    run_ "sudo tailscale up --accept-dns=false"
    safe_ "logs this node in to your Tailscale account. Tailscale will not handle this node's name lookups (DNS)."
    echo "           If it shows an error about other settings, it changed nothing; use the command it shows."
  fi
}

# Only when 44Net and Tailscale are both here: the rules from setup-44net-tailscale.sh.
check_together() {
  head_ "4. 44Net and Tailscale together"
  if (( ! HAS_44 || ! HAS_TS )); then
    note "only needed when a node has both 44Net and Tailscale; skipped"
    return
  fi
  if [[ -n "$WG_IF" ]] && ! if_up "$WG_IF"; then
    note "${WG_IF} is not running, so this was not checked. Start the tunnel first (see part 2), then run this check again."
    return
  fi
  local -a must=("4900|fwmark 0x80000/0xff0000 lookup main" "5000|to 100.64.0.0/10 lookup 52")
  local -a clock=("5001|ipproto udp dport 123 lookup main" "5002|ipproto udp dport 53 lookup main" "5003|ipproto tcp dport 53 lookup main")
  local entry prio sel rules ahead miss=0 cmiss=0
  rules=$(ip rule show 2>/dev/null)
  for entry in "${must[@]}"; do
    prio="${entry%%|*}"; sel="${entry#*|}"
    # Match the number too: Tailscale has its own look-alike rule at 5210.
    if grep -qF -- "$sel" <<<"$(grep "^${prio}:" <<<"$rules")"; then :; else miss=1; fi
  done
  for entry in "${clock[@]}"; do
    prio="${entry%%|*}"; sel="${entry#*|}"
    if grep -qF -- "$sel" <<<"$(grep "^${prio}:" <<<"$rules")"; then :; else cmiss=1; fi
  done
  # The tunnel's own "everything goes in the tunnel" rule must come after 5000. It can land ahead
  # of it when the tunnel was stopped and started by hand (setup 2.3.0 and older).
  ahead=$(awk -F: '$1 + 0 < 5000 && /not from all fwmark/ {print $1; exit}' <<<"$rules")
  if (( ! miss )) && [[ -n "$ahead" ]]; then
    prob "the 44Net tunnel's own rule (${ahead}) is ahead of rule 5000, so Tailscale traffic goes into the 44Net tunnel"
    more "This happens when the tunnel was stopped and started by hand. A restart puts the rules back in order (you will need to log back in afterwards):"
    run_ "sudo reboot"
    safe_ "a restart changes no files or settings."
  elif (( miss )); then
    prob "the rules that keep Tailscale out of the 44Net tunnel are missing (4900, 5000). Tailscale may stop working after a reboot."
    fix_setup
  else
    ok "Tailscale is kept out of the 44Net tunnel (rules 4900 and 5000)"
  fi
  if (( cmiss )); then
    note "power-cut clock fix (rules 5001-5003) is not in place. Normal after the 44Net tunnel was restarted by hand: it comes back when the node restarts."
    more "Still missing after a restart? The latest setup-44net-tailscale.sh adds it (Step 3 on https://github.com/k4jlb/asl3-44net-tailscale)."
  else
    ok "power-cut clock fix is in place (rules 5001-5003)"
  fi
  if [[ "$WG_KIND" == "nm" ]]; then
    if [[ -f "$NM_DISPATCH" ]] && grep -q 'setup-44net-tailscale' "$NM_DISPATCH" 2>/dev/null; then
      ok "rules helper for the web page tunnel is installed"
    else
      prob "rules helper for the web page tunnel is missing; the rules will not come back after a reboot"
      fix_setup
    fi
  fi
}

# What a service or port is, in plain words, and why it is risky open to the internet.
what_is() {
  [[ "$1" =~ ^[0-9]+$ ]] && set -- "$1/tcp"          # ufw shows a port open for both tcp and udp as just the number
  case "$1" in
    Anywhere)              echo "every program on your node" ;;
    ssh|22/tcp)            echo "SSH: anyone could try to log in to your node" ;;
    cockpit|9090/tcp)      echo "Cockpit: the node's admin web page (full control of the node)" ;;
    custom--5038|5038/tcp|ami|asterisk-ami) echo "Node Control / AMI (5038): could be used to control your AllStar node" ;;
    http|80/tcp)           echo "web pages (Allmon, Supermon, AllScan, ...)" ;;
    https|443/tcp)         echo "secure web pages (Allmon, Supermon, AllScan, ...)" ;;
    8088/tcp|8089/tcp)     echo "Asterisk web interface" ;;
    mdns|5353/udp)         echo "mDNS: announces this node's name and services" ;;
    dhcpv6-client|546/udp) echo "DHCPv6 client (not needed on 44Net)" ;;
    samba|samba-client|139/tcp|445/tcp) echo "Windows file sharing" ;;
    vnc-server|5900/tcp)   echo "VNC remote desktop" ;;
    rdp|3389/tcp)          echo "remote desktop" ;;
    mysql|3306/tcp)        echo "database" ;;
    *)  if [[ "$1" =~ ^[0-9]+/(tcp|udp)$ ]]; then local l; l=$(listener_label "$1" ""); echo "${l#*|}"
        else echo "not known to this check"; fi ;;
  esac
}
# AllStar and VOTER ports really in use on this node (the same way firewall-44net.sh finds them).
IAX_PORT=4569; VOTER_PORT=1667
read_ports() {
  local p
  p=$(grep -hiE '^[[:space:]]*bindport[[:space:]]*=' "$AST_DIR/iax.conf" 2>/dev/null | head -1 | sed -E 's/[^=]*=[[:space:]]*([0-9]*).*/\1/')
  [[ "$p" =~ ^[1-9][0-9]{0,4}$ ]] && IAX_PORT=$p
  p=$(grep -hiE '^[[:space:]]*port[[:space:]]*=' "$AST_DIR/voter.conf" 2>/dev/null | head -1 | sed -E 's/[^=]*=[[:space:]]*([0-9]*).*/\1/')
  [[ "$p" =~ ^[1-9][0-9]{0,4}$ ]] && VOTER_PORT=$p
  return 0
}
is_allstar_ok() {
  [[ "$1" == "${IAX_PORT}/udp" || "$1" == "${VOTER_PORT}/udp" ]] && return 0
  [[ "$1" =~ ^(iax2|echolink|rtcm|voter|4569/udp|5198-5199/udp|5198/udp|5199/udp|1667/udp)$ ]]
}

# Rules in nftables that keep something out of this node. Not counted, because they are not a
# firewall: the entries Tailscale (ts-...), the 44Net tunnel (wg-quick-...), fail2ban (f2b-...)
# and Docker make for themselves, and rules for traffic that only passes through or goes out.
nft_blocks_something() {
  have nft || return 1
  nft list ruleset 2>/dev/null | awk '
    $1 == "table" { t = $3; next }
    $1 == "chain" { c = $2; skip = (t ~ /^(wg-quick-|f2b-)/ || c ~ /^(ts-|f2b-|DOCKER)/ || c ~ /^(FORWARD|OUTPUT|POSTROUTING)$/); next }
    c == "" { next }
    $1 == "}" { c = ""; next }
    / hook (forward|output|postrouting) / { skip = 1 }
    !skip && tolower($0) ~ /(^|[^a-z])(drop|reject)([^a-z]|$)/ { found = 1 }
    END { exit !found }'
}

# What ufw lets in on the 44Net tunnel ($1) from the internet, one per line, in ufw's own order.
ufw_open_items() {
  ufw status 2>/dev/null | awk -v w="$1" '
    !match($0, / (ALLOW|LIMIT|DENY|REJECT)( IN| OUT| FWD)? /) { next }
    { to = substr($0, 1, RSTART - 1); act = substr($0, RSTART, RLENGTH); from = substr($0, RSTART + RLENGTH)
      gsub(/^ +| +$/, "", to); sub(/^ +/, "", from); split(from, f, " "); from = f[1]
      if (act ~ /OUT|FWD/ || to ~ /\(v6\)/) next
      if (match(to, / on [^ ]+$/)) {                       # only for one network connection
        if (substr(to, RSTART + 4) != w) next
        to = substr(to, 1, RSTART - 1)
      }
      if (act ~ /DENY|REJECT/) {                           # "everything else is blocked": the rules below do not count
        if (to == "Anywhere" && from == "Anywhere") exit
        next
      }
      # Only from home networks or Tailscale: not open to the internet.
      if (from ~ /^(10|127)\./ || from ~ /^192\.168\./ || from ~ /^172\.(1[6-9]|2[0-9]|3[01])\./ ||
          from ~ /^100\.(6[4-9]|[7-9][0-9]|1[01][0-9]|12[0-7])\./) next
      print to }' | sort -u
}

# Programs listening for connections from other computers (not only this one or Tailscale).
# Prints "port/proto program" lines, AllStar ports left out.
public_listeners() {
  have ss || return 0
  ss -H -tuln -p 2>/dev/null | awk -v iax="$IAX_PORT" -v voter="$VOTER_PORT" '
    { proto=$1; local=$5; prog=$7
      n=split(local, a, ":"); port=a[n]; addr=substr(local, 1, length(local)-length(port)-1)
      gsub(/[\[\]]/, "", addr); sub(/%.*/, "", addr)
      if (addr ~ /^(127\.|::1$|100\.|fd7a:)/) next          # this computer only, or Tailscale only
      if (addr !~ /^(0\.0\.0\.0|\*|::|44\.)/ && addr != "") next # one other network only (LAN, Wi-Fi)
      p = (proto ~ /^udp/) ? "udp" : "tcp"
      if ((p=="udp" && (port==4569 || port==5198 || port==5199 || port==1667 || port==iax || port==voter)) ) next
      if (p=="udp" && (port==68 || port==546 || port==41641 || port==123)) next  # DHCP, Tailscale, time
      if (match(prog, /"[^"]+"/)) prog=substr(prog, RSTART+1, RLENGTH-2); else prog="?"
      print port "/" p " " prog }' | sort -u -t' ' -k1,1
}

# One line for a program listening on a port: plain words for what it is, and how to sort it
# (the ones that matter most first). Prints "RANK|LABEL". $1 = port/proto, $2 = program.
listener_label() {
  local pp="$1" prog="$2" port="${1%/*}" proto="${1#*/}"
  case "$pp" in
    22/tcp)    echo "10|SSH, remote log-in to the node" ;;
    5038/tcp)  echo "11|Node Control / AMI, can control your AllStar node" ;;
    9090/tcp)  echo "12|Cockpit, the node's admin web page" ;;
    80/tcp)    echo "13|web pages (Allmon, Supermon, AllScan, ...)" ;;
    443/tcp)   echo "14|secure web pages (Allmon, Supermon, AllScan, ...)" ;;
    8088/tcp|8089/tcp) echo "15|Asterisk web interface" ;;
    16080/tcp) echo "16|Allmon3 web page" ;;
    5900/tcp)  echo "20|VNC remote desktop" ;;
    3389/tcp)  echo "20|remote desktop" ;;
    139/tcp|445/tcp) echo "20|Windows file sharing" ;;
    3306/tcp)  echo "20|database" ;;
    25/tcp)    echo "20|mail server" ;;
    111/tcp|111/udp) echo "40|rpcbind, old file-sharing helper (not needed on a node)" ;;
    631/tcp|631/udp) echo "40|printer sharing" ;;
    53/tcp|53/udp)   echo "40|DNS name server" ;;
    5353/udp)  echo "50|mDNS, announces this node's name on your local network (normal)" ;;
    *)
      if [[ "$proto" == tcp && ( "$prog" == allmon3 || -z "$prog" ) && "$port" =~ ^167[0-9][0-9]$ ]]; then
        echo "17|Allmon3 live status feed for one node (normal)"
      elif [[ "$proto" == udp ]] && (( port >= 32768 )); then
        echo "90|random port, normal"
      elif [[ "$proto" == tcp ]]; then
        echo "30|not known to this check"
      else
        echo "60|not known to this check"
      fi ;;
  esac
}

# The "port/proto program" lines from public_listeners, as a sorted list in plain words.
# Random UDP ports are put together on one line per program.
print_listeners() {
  local line pp prog lab rank text
  while read -r pp prog; do
    [[ -n "$pp" ]] || continue
    lab=$(listener_label "$pp" "$prog")
    rank="${lab%%|*}"; text="${lab#*|}"
    printf '%s|%06d|%s|%s|%s\n' "$rank" "${pp%/*}" "$pp" "$prog" "$text"
  done <<<"$1" | sort -t'|' -k1,1n -k2,2n | awk -F'|' '
    $1 == 90 { r[$4] = (r[$4] == "" ? $3 : r[$4] ", " $3); if (!($4 in seen)) { seen[$4]=1; order[++n]=$4 }; next }
    { prog = ($4 == "?" ? "[program unknown]" : "[program: " $4 "]")
      shown = ($4 != "?" && index(tolower($5), tolower($4)) > 0) ? "" : "   " prog
      printf "           - %-10s %s%s\n", $3, $5, shown }
    END { for (i=1; i<=n; i++) { p=order[i]; prog=(p == "?" ? "[program unknown]" : "[program: " p "]")
            k = split(r[p], a, ", ")
            printf "           - %-10s %s   %s\n", r[p], (k > 1 ? "random ports, normal" : "random port, normal"), prog } }'
}

check_firewall() {
  head_ "5. Firewall and open doors on your public 44Net address (looked at only)"
  local zone open_list svcs ports rich item extra=() target listeners line plain
  read_ports
  if have firewall-cmd && systemctl is-active --quiet firewalld 2>/dev/null; then
    ok "firewall is running (firewalld)"
    if (( HAS_44 )) && [[ -n "$WG_IF" ]] && if_up "$WG_IF"; then
      zone=$(firewall-cmd --get-zone-of-interface="$WG_IF" 2>/dev/null)
      [[ -z "$zone" || "$zone" == "no zone" ]] && zone=$(firewall-cmd --get-default-zone 2>/dev/null)
      target=$(firewall-cmd --permanent --zone="$zone" --get-target 2>/dev/null)
      if [[ -n "$zone" ]] && svcs=$(firewall-cmd --zone="$zone" --list-services 2>/dev/null) &&
         ports=$(firewall-cmd --zone="$zone" --list-ports 2>/dev/null); then open_list="$svcs $ports"; else zone=""; fi
      # Special rules ("rich rules") that let something in.
      [[ -n "$zone" ]] && rich=$(firewall-cmd --zone="$zone" --list-rich-rules 2>/dev/null | grep -w accept)
      for item in ${open_list:-}; do is_allstar_ok "$item" || extra+=("$item"); done
      if [[ -z "$zone" ]]; then
        note "the firewall did not answer, so what it lets in on your 44Net address was NOT checked. Run this check again in a minute."
      elif [[ "$target" == "ACCEPT" ]]; then
        prob "your 44Net address (zone ${zone}) lets EVERYTHING in from the whole internet (zone set to accept all)"
        why_ "Anyone on the internet can reach every program on your node."
        fix_firewall
      elif (( ${#extra[@]} == 0 )) && [[ -n "${rich:-}" ]]; then
        : # told in the NOTE below
      elif (( ${#extra[@]} == 0 )); then
        ok "your 44Net address only lets in AllStar (and EchoLink/VOTER if set): zone ${zone}"
      else
        prob "your 44Net address (zone ${zone}) is open to the WHOLE INTERNET for:"
        for item in "${extra[@]}"; do echo "           - ${item}: $(what_is "$item")"; done
        why_ "Anyone on the internet can reach these. Only AllStar needs to be open there; use Tailscale for the rest."
        fix_firewall
      fi
      if [[ -n "$zone" && "$target" != "ACCEPT" && -n "${rich:-}" ]]; then
        note "your 44Net address (zone ${zone}) also has special firewall rules that let something in. This check cannot judge them:"
        while IFS= read -r line; do echo "           - ${line}"; done <<<"$rich"
      fi
    fi
    if (( HAS_TS )); then
      zone=$(firewall-cmd --get-zone-of-interface=tailscale0 2>/dev/null)
      [[ -z "$zone" || "$zone" == "no zone" ]] && zone="$(firewall-cmd --get-default-zone 2>/dev/null) (the default)"
      [[ "$zone" == " (the default)" ]] || note "Tailscale uses firewall zone ${zone}; only your own devices can reach it"
    fi
    FW_STATE="checked"
  elif have ufw && grep -q '^Status: active' <<<"$(ufw status 2>/dev/null)"; then
    ok "firewall is running (ufw)"
    if (( HAS_44 )) && [[ -n "$WG_IF" ]]; then
      if grep -qiE '^Default:.*allow \(incoming\)' <<<"$(ufw status verbose 2>/dev/null)"; then
        prob "ufw lets EVERYTHING in by default (Default: allow incoming), also on your public 44Net address"
        why_ "Anyone on the internet can reach every program on your node."
        fix_firewall
      else
        while IFS= read -r item; do
          [[ -n "$item" ]] || continue
          plain="${item//:/-}"; [[ "$plain" =~ ^[0-9-]+$ ]] && plain+="/udp"      # 5198:5199 or 4569 without tcp/udp
          is_allstar_ok "$plain" || [[ "$item" =~ ^IAX2?$ ]] || extra+=("$item")
        done <<<"$(ufw_open_items "$WG_IF")"
        if (( ${#extra[@]} == 0 )); then
          ok "ufw: nothing extra is allowed in on your 44Net address"
        else
          prob "ufw lets these in from the WHOLE INTERNET on your 44Net address too:"
          for item in "${extra[@]}"; do echo "           - ${item}: $(what_is "${item}")"; done
          why_ "Anyone on the internet can reach these. Only AllStar needs to be open there; use Tailscale for the rest."
          fix_firewall
        fi
      fi
    fi
    FW_STATE="checked"
  elif have nft && nft list table inet asl3_44net_fw >/dev/null 2>&1; then
    ok "firewall rules from firewall-44net.sh are in place (nftables): only AllStar gets in on 44Net"; FW_STATE="checked"
  elif have iptables && iptables -S ASL3_44NET >/dev/null 2>&1; then
    ok "firewall rules from firewall-44net.sh are in place (iptables): only AllStar gets in on 44Net"; FW_STATE="checked"
  elif nft_blocks_something; then
    note "nftables rules found; this check cannot tell what they let in on 44Net"
    FW_STATE="unknown"
  else
    FW_STATE="none"
    if (( HAS_44 )); then
      prob "NO FIREWALL found, and your 44Net address is public: anyone on the internet can reach your node"
      why_ "Anyone on the internet can reach every program on your node that listens (list below)."
      fix_firewall
    else
      note "no firewall running. Fine for a node at home behind a router; a node with its own public address should have one."
    fi
  fi

  # Which programs are listening (could be reached if the firewall lets them in)?
  (( HAS_44 )) || return 0
  have ss || { note "the 'ss' command is missing, so programs waiting for connections were not checked"; return 0; }
  listeners=$(public_listeners)
  [[ -n "$listeners" ]] || { ok "no other programs are listening for outside connections"; return 0; }
  case "$FW_STATE" in
    none)
      prob "these programs answer anyone on the internet through your 44Net address (no firewall):"
      print_listeners "$listeners"
      more "A firewall on 44Net blocks them there and keeps them working over Tailscale (see above)." ;;
    *)
      note "programs on this node waiting for connections (your firewall above decides who can reach them):"
      print_listeners "$listeners" ;;
  esac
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
    fix_setup
  else
    note "IPv6 is on. Fine without 44Net."
  fi
}

check_dns() {
  head_ "7. Name lookups (DNS)"
  if getent ahostsv4 register.allstarlink.org >/dev/null 2>&1; then
    ok "name lookups work (register.allstarlink.org found)"
  else
    prob "name lookups do not work, so the node cannot find AllStarLink servers"
    more "First check the node has internet (Wi-Fi or hotspot connected). This shows the DNS servers it uses:"
    look_ "cat ${RESOLV}"
    more "Fine to have 1.1.1.1 and 8.8.8.8 there. A restart often fixes it:"
    run_ "sudo reboot"
    safe_ "a restart changes no files or settings."
  fi
}

check_clock() {
  head_ "8. Clock"
  if ! have timedatectl; then
    note "the 'timedatectl' command is missing, so the clock was not checked"
    return
  fi
  local s now
  s=$(timedatectl show -p NTPSynchronized --value 2>/dev/null)
  now=$(date '+%Y-%m-%d %H:%M %Z')
  if [[ "$s" == yes ]]; then
    ok "the clock is set from the internet (synchronized): ${now}"
  elif [[ -n "${up:-}" ]] && (( up < 180 )) && systemctl is-enabled --quiet asl3-clock-sync 2>/dev/null; then
    # Just powered up: the cold-boot helper is still getting the time. Not a problem yet.
    note "the clock is not set yet (node started ${up} seconds ago). The cold-boot clock helper is getting the time."
    more "Wait until 3 minutes after start-up, then run this check again."
  elif systemctl is-enabled --quiet systemd-timesyncd 2>/dev/null; then
    prob "the clock is not synchronized (this node thinks it is ${now}). AllStar, 44Net and Tailscale need the right time."
    more "Common on a Pi with no clock battery after a power-up. This makes it ask the internet for the time again now:"
    run_ "sudo systemctl restart systemd-timesyncd"
    safe_ "changes no files or settings. Wait 1 minute, then run this check again."
  else
    prob "the clock is not synchronized (this node thinks it is ${now}). AllStar, 44Net and Tailscale need the right time."
    more "This node sets its clock with a different time program than the usual one. This shows the clock:"
    look_ "timedatectl"
  fi
  if [[ "${up:-}" =~ ^[0-9]+$ ]]; then
    note "this node has been running for $(fmt_dur "$up") (started $(date -d "@$(( $(date +%s) - up ))" '+%Y-%m-%d %H:%M' 2>/dev/null))"
  fi
  if systemctl is-enabled --quiet asl3-clock-sync 2>/dev/null; then
    ok "cold-boot clock helper is installed (asl3-clock-sync)"
    clock_helper_log
  elif (( HAS_44 )); then
    note "cold-boot clock helper (asl3-clock-sync) is not installed. Running the latest setup-44net-tailscale.sh adds it (Step 3 on https://github.com/k4jlb/asl3-44net-tailscale)."
  fi
}

# How far behind the clock was when the node started, in seconds (0 if not known or small).
# The helper's record is read twice: with the clock's own dates (they are wrong until the clock
# is set) and with seconds since start-up (always right). Real time passed between the first
# line and "clock synchronized" minus the seconds since start-up that passed = how far behind.
clock_behind() {
  local lu lm u0="" m0="" us="" ms="" line a b
  lu=$(journalctl -b -u asl3-clock-sync -o short-unix --no-pager -q 2>/dev/null | tail -n 400)
  lm=$(journalctl -b -u asl3-clock-sync -o short-monotonic --no-pager -q 2>/dev/null | tail -n 400)
  local -a U=() M=()
  while IFS= read -r line; do [[ "$line" =~ ^([0-9]+)\.[0-9]+[[:space:]] ]] && U+=("${BASH_REMATCH[1]}|$line"); done <<<"$lu"
  while IFS= read -r line; do [[ "$line" =~ ^\[[[:space:]]*([0-9]+)\.[0-9]+\][[:space:]] ]] && M+=("${BASH_REMATCH[1]}|$line"); done <<<"$lm"
  (( ${#U[@]} > 0 && ${#U[@]} == ${#M[@]} )) || { echo -1; return; }
  u0=${U[0]%%|*}; m0=${M[0]%%|*}
  for a in "${!U[@]}"; do
    [[ "${U[$a]}" == *"clock synchronized:"* ]] && { us=${U[$a]%%|*}; ms=${M[$a]%%|*}; }
  done
  [[ -n "$us" && -n "$ms" ]] || { echo -1; return; }
  b=$(( (us - u0) - (ms - m0) ))
  (( b < 0 )) && b=0
  echo "$b"
}
# Seconds in plain words: "27 seconds", "40 minutes 10 seconds", "17 hours 20 minutes 25 seconds",
# "1 day 2 hours 3 minutes 4 seconds". Units that are zero are left out.
fmt_dur() {
  local t="$1" d h m sec out=""
  d=$(( t / 86400 )); h=$(( t % 86400 / 3600 )); m=$(( t % 3600 / 60 )); sec=$(( t % 60 ))
  (( d )) && out+="$d day$( (( d == 1 )) || echo s) "
  (( h )) && out+="$h hour$( (( h == 1 )) || echo s) "
  (( m )) && out+="$m minute$( (( m == 1 )) || echo s) "
  (( sec || t == 0 )) && out+="$sec second$( (( sec == 1 )) || echo s) "
  echo "${out% }"
}
clock_behind_note() {   # $1 = seconds behind
  local b="$1"
  (( b >= 0 )) || return 0                                   # not known: say nothing
  if (( b < 10 )); then
    note "when the node started, its clock was already right (it was off only a moment, or this node has a clock battery)"
    return 0
  fi
  note "when the node started, its clock was about $(fmt_dur "$b") behind (normal with no clock battery: the clock starts where it stopped, so this is about how long the node was off)"
}

# What the cold-boot clock helper did since this start-up, from its own record
# (journalctl -b -u asl3-clock-sync). Information only: it never makes a PROBLEM; the
# clock line above already says whether the time is right.
clock_helper_log() {
  have journalctl || return 0
  local log line ts msg n=0 lines=0 net_ts="" sync_ts="" idle=0 gaveup=0 secs behind=-1
  # Seconds since start-up ("[  12.345678]"), NOT the clock's date and time: on a node with
  # no clock battery the clock jumps by hours when it is set, which would give a wrong answer.
  log=$(journalctl -b -u asl3-clock-sync -o short-monotonic --no-pager -q 2>/dev/null | tail -n 400)
  while IFS= read -r line; do
    [[ "$line" =~ ^\[[[:space:]]*([0-9]+)\.[0-9]+\][[:space:]] ]] || continue   # skips "-- No entries --" and the like
    ts=${BASH_REMATCH[1]}
    lines=$((lines+1))
    msg=${line#*: }
    case "$msg" in
      *"network just came up"*) n=$((n+1)); [[ -z "$net_ts" ]] && net_ts=$ts ;;
      *"restarting systemd-timesyncd"*) n=$((n+1)) ;;
      "clock synchronized:"*) sync_ts=$ts ;;
      *"nothing to do"*) idle=1 ;;
      *"after 2 hours"*) gaveup=1 ;;
    esac
  done <<<"$log"
  (( ! idle )) && [[ -n "$sync_ts" ]] && behind=$(clock_behind)
  if (( idle )); then
    note "the clock helper had nothing to do on this start-up (this node does not use systemd-timesyncd)"
  elif [[ -n "$sync_ts" && -n "$net_ts" ]]; then
    secs=$(( sync_ts - net_ts + 5 ))   # the helper waits 5 seconds after the network comes up
    (( secs < 0 )) && secs=0
    ok "on this start-up the clock was set $(fmt_dur "$secs") after the network came up (helper asked for the time ${n} time$( (( n == 1 )) || echo s))"
    clock_behind_note "$behind"
  elif [[ -n "$sync_ts" ]]; then
    ok "on this start-up the clock was already right when the helper looked (it had nothing to do)"
  elif (( gaveup )); then
    note "on this start-up the clock helper stopped after 2 hours; systemd-timesyncd keeps trying on its own"
  elif (( lines )); then
    note "on this start-up the clock helper is still waiting for the time (asked ${n} time$( (( n == 1 )) || echo s) so far)"
  else
    note "no record from the clock helper on this start-up yet"
    return 0
  fi
  more "To see the helper's full record for this start-up (changes nothing):"
  echo "    ${C_RUN}journalctl -b -u asl3-clock-sync --no-pager${C_END}"
}

summary() {
  local what pl="S"
  if (( HAS_44 && HAS_TS )); then what="AllStar, 44Net and Tailscale check out: 44Net and Tailscale are working together with no problems."
  elif (( HAS_44 )); then what="AllStar and 44Net check out: no problems found."
  elif (( HAS_TS )); then what="AllStar and Tailscale check out: no problems found."
  else what="AllStar checks out: no problems found."
  fi
  (( N_PROB == 1 )) && pl=""
  echo
  echo "${C_HEAD}=== Summary ===${C_END}"
  echo "  ${C_OK}${N_OK} OK${C_END}, ${C_NOTE}${N_NOTE} NOTE${C_END} (information only, nothing to fix), ${C_PROB}${N_PROB} PROBLEM${C_END}"
  echo "  This check changed nothing on your node."
  (( NEWER )) && echo "  ${C_PROB}A newer version is on GitHub: see the red NEWER VERSION line at the top.${C_END}"
  echo
  if (( N_PROB == 0 )); then
    echo "  ${C_OK}*** ${what} ***${C_END}"
  else
    echo "  Just rebooted? Wait at least 3 minutes after start-up and run this check again first."
    echo "  ${C_PROB}*** ${N_PROB} PROBLEM${pl} FOUND: read the red PROBLEM lines above and the FIX line under each. ***${C_END}"
  fi
}

# ------------------------------------------------------------------------------
ASKED_IF=0
while (( $# )); do
  case "$1" in
    --version)     echo "$SCRIPT_VERSION"; exit 0 ;;
    -h|--help)     sed -n '2,39p' "$0" 2>/dev/null || echo "See https://github.com/k4jlb/asl3-check-node"; exit 0 ;;
    --interface)   shift; WANT_IF="${1:-}"; ASKED_IF=1 ;;
    --interface=*) WANT_IF="${1#*=}"; ASKED_IF=1 ;;
    *) echo "Unknown option '$1' (use --interface NAME, --version or --help)" >&2; exit 2 ;;
  esac
  shift
done
if (( ASKED_IF )) && [[ -z "$WANT_IF" ]]; then
  echo "Put the tunnel's name after --interface, for example: --interface wg0" >&2; exit 2
fi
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
check_updates
up=${CHECK_NODE_UPTIME:-$(awk '{print int($1)}' /proc/uptime 2>/dev/null)}   # seconds since start-up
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
check_clock
summary
(( N_PROB == 0 ))
