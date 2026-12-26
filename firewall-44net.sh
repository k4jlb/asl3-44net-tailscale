#!/usr/bin/env bash
# ==============================================================================
# OPTIONAL: firewall for the public 44Net address of an AllStarLink 3 node
# Part of k4jlb/asl3-44net-tailscale. Maintained by K4JLB.
#
# This is a SEPARATE, optional script. The main script (setup-44net-tailscale.sh)
# never touches any firewall, and this script never touches what the main
# script does. Use this one only if you want help closing your 44Net address.
#
# What it does: on the 44Net tunnel ONLY (wg0, 44net, wg44net, ... found by
# itself), it lets in AllStar (IAX2, UDP 4569), and EchoLink and VOTER if you
# use them, and blocks everything else that comes in over the tunnel. Replies
# to the node's own traffic still come back. Nothing else is touched: SSH,
# Tailscale, your local network, Wi-Fi and the phone hotspot stay exactly as
# they are, and so does Node Control (5038) / web pages over Tailscale.
#
# Usage:
#   sudo bash firewall-44net.sh              set up (finds your firewall; shows all changes, asks once)
#   sudo bash firewall-44net.sh --dry-run    show exactly what it would do, change nothing
#   sudo bash firewall-44net.sh --check      look only, change nothing
#   sudo bash firewall-44net.sh --undo       take back what this script added
#   bash firewall-44net.sh --version
# Options: --firewall firewalld|ufw|nftables|iptables   --interface NAME
#
# Safety rules it keeps:
#   - adds only: never flushes, resets or replaces your existing rules
#   - never turns on a firewall that is not already running
#   - stops, changing nothing, if you are connected over the 44Net address
#     itself, or if it is unsure about anything
#   - backs up your firewall settings before the first change
#   - every change it makes is written down so --undo can take it back
# ==============================================================================

set -euo pipefail
SCRIPT_VERSION="1.2.1"
umask 077

STATE_DIR="/var/lib/asl3-44net-firewall"
UNDO_FILE="${STATE_DIR}/undo-commands"      # one command per line, newest last
BACKUP_ROOT="/var/backups/asl3-44net-firewall"
WG_DIR="/etc/wireguard"
ZONE="44NetConnect"                          # same zone name AllStarLink uses
NFT_TABLE="asl3_44net_fw"
IPT_CHAIN="ASL3_44NET"
HELPER="/usr/local/sbin/asl3-44net-firewall-rules"
UNIT_NAME="asl3-44net-firewall.service"
UNIT_FILE="/etc/systemd/system/${UNIT_NAME}"
UFW_TAG="asl3-44net-firewall"

DRY=0; MODE="setup"; FW=""; WANT_IF=""
WG_IF=""; WG_KIND=""; WG_UUID=""
USE_ECHOLINK=0; USE_VOTER=0
IAX_PORT=4569; VOTER_PORT=1667
BACKED_UP=0; CHANGED=0; SKIPPED=0
AUTO=0        # 1 = you said yes to the whole list once: no question per change
PLAN_FILE=""  # set while working out the list of changes (a dry run, nothing done)

# Colours only on a real terminal, and not if NO_COLOR is set (same as check-node.sh):
# OK green, NOTE/WARN yellow, STOPPED red.
if [[ -t 1 && -z "${NO_COLOR:-}" && "${TERM:-dumb}" != "dumb" ]]; then
  C_OK=$'\e[1;32m'; C_NOTE=$'\e[1;33m'; C_PROB=$'\e[1;31m'; C_END=$'\e[0m'
else
  C_OK=""; C_NOTE=""; C_PROB=""; C_END=""
fi
say()  { echo "$*"; }
ok()   { echo "  ${C_OK}OK${C_END}    $*"; }
warn() { echo "  ${C_NOTE}WARN${C_END}  $*"; }
note() { echo "  ${C_NOTE}NOTE${C_END}  $*"; }
die()  { echo; echo "${C_PROB}STOPPED: $*${C_END}" >&2; echo "Nothing more was changed." >&2; exit 1; }
have() { command -v "$1" >/dev/null 2>&1; }

# Read an answer from the keyboard (works even when the script is piped).
read_tty() {
  local ans=""
  if [[ -t 0 ]]; then
    read -r ans || true
  elif { : </dev/tty; } 2>/dev/null; then
    read -r ans </dev/tty || true      # e.g. when the script itself was piped in
  else
    read -r ans || true
  fi
  printf '%s' "$ans"
}
ask_def() {   # $1 question, $2 1 = Enter means yes, 0 = Enter means no
  local a
  if [[ "$2" == 1 ]]; then printf '%s [Y/n] ' "$1"; else printf '%s [y/N] ' "$1"; fi
  a=$(read_tty)
  [[ -z "$a" ]] && { [[ "$2" == 1 ]]; return; }
  [[ "$a" =~ ^[Yy]([Ee][Ss])?$ ]]
}
ask_yes() {   # $1 question. Default is NO: only y or yes counts.
  local a
  printf '%s [y/N] ' "$1"
  a=$(read_tty)
  [[ "$a" =~ ^[Yy]([Ee][Ss])?$ ]]
}

usage() {
  sed -n '3,33p' "$0" | sed 's/^# \{0,1\}//'
}

# ------------------------------------------------------------------------------
# Finding the 44Net tunnel (same rules as setup-44net-tailscale.sh)
# ------------------------------------------------------------------------------
valid_ifname() { [[ "$1" =~ ^[A-Za-z0-9_=+.-]{1,15}$ ]]; }
nm_active() { have nmcli && systemctl is-active --quiet NetworkManager 2>/dev/null; }
if_up() { ip link show dev "$1" >/dev/null 2>&1; }

wgquick_tunnels() {
  local f n
  for f in "$WG_DIR"/*.conf; do
    [[ -f "$f" ]] || continue
    n=$(basename "$f" .conf)
    valid_ifname "$n" || continue
    grep -qiE '^[[:space:]]*Address[[:space:]]*=[[:space:]]*([^#]*[,[:space:]])?44\.' "$f" || continue
    echo "$n wgquick -"
  done
}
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
    echo "$ifn nm $uuid"
  done < <(nmcli -t -f UUID,TYPE,FILENAME connection show 2>/dev/null || true)
}

# Picks WG_IF. Unlike the main script it never guesses wg0: no tunnel found = stop.
pick_tunnel() {
  local -a names=() kinds=() uuids=() upi=()
  local n k u i seen
  while read -r n k u; do
    [[ -n "$n" ]] || continue
    seen=0
    for i in "${!names[@]}"; do
      if [[ "${names[$i]}" == "$n" ]]; then
        seen=1
        if [[ "$k" == "nm" ]] && ! systemctl is-enabled --quiet "wg-quick@$n" 2>/dev/null \
           && ! systemctl is-active --quiet "wg-quick@$n" 2>/dev/null; then
          kinds[i]="nm"; uuids[i]="$u"
        fi
      fi
    done
    (( seen )) || { names+=("$n"); kinds+=("$k"); uuids+=("$u"); }
  done < <(wgquick_tunnels; nm_tunnels)

  if [[ -n "$WANT_IF" ]]; then
    valid_ifname "$WANT_IF" || die "'${WANT_IF}' is not a valid interface name."
    for i in "${!names[@]}"; do
      if [[ "${names[$i]}" == "$WANT_IF" ]]; then
        WG_IF="${names[$i]}"; WG_KIND="${kinds[$i]}"; WG_UUID="${uuids[$i]}"; return 0
      fi
    done
    if if_up "$WANT_IF" || [[ -f "${WG_DIR}/${WANT_IF}.conf" ]]; then
      WG_IF="$WANT_IF"; WG_KIND="wgquick"; WG_UUID="-"; return 0
    fi
    die "no 44Net tunnel named '${WANT_IF}' was found."
  fi
  case "${#names[@]}" in
    0) die "no 44Net tunnel was found (no tunnel with a 44.x address). Set up 44Net first. If yours has an unusual setup, name it: --interface NAME" ;;
    1) WG_IF="${names[0]}"; WG_KIND="${kinds[0]}"; WG_UUID="${uuids[0]}"; return 0 ;;
  esac
  for i in "${!names[@]}"; do if_up "${names[$i]}" && upi+=("$i"); done
  (( ${#upi[@]} == 1 )) || die "found more than one 44Net tunnel (${names[*]}) and cannot tell which one you use. Run again with: --interface NAME"
  i=${upi[0]}
  WG_IF="${names[$i]}"; WG_KIND="${kinds[$i]}"; WG_UUID="${uuids[$i]}"
}

tunnel_ips() { ip -4 -o addr show dev "$WG_IF" 2>/dev/null | awk '{split($4,a,"/"); print a[1]}'; }

# ------------------------------------------------------------------------------
# What firewall is really running? (looked at only)
# ------------------------------------------------------------------------------
firewalld_on() { have firewall-cmd && systemctl is-active --quiet firewalld 2>/dev/null; }
ufw_on()       { have ufw && ufw status 2>/dev/null | grep -q '^Status: active'; }
nft_has_rules() {
  have nft || return 1
  # Tables other than our own and other than those iptables-nft makes.
  nft list tables 2>/dev/null | grep -v " ${NFT_TABLE}\$" | grep -vqE '^table (ip|ip6|inet|arp|bridge) (filter|nat|mangle|raw|security)$' \
    && return 0
  systemctl is-active --quiet nftables 2>/dev/null
}
ipt_has_rules() {
  have iptables || return 1
  # Ignore Tailscale's own chains (ts-input, ts-forward, ...): Tailscale is not a firewall.
  iptables -S 2>/dev/null | grep -v "${IPT_CHAIN}" | grep -vE '(^| )ts-[a-z]+' | grep -qvE '^-P ' && return 0
  systemctl is-active --quiet netfilter-persistent 2>/dev/null
}
detect_firewall() {
  if firewalld_on; then echo firewalld; return; fi
  if ufw_on; then echo ufw; return; fi
  if nft_has_rules; then echo nftables; return; fi
  if ipt_has_rules; then echo iptables; return; fi
  echo none
}
fw_words() {
  case "$1" in
    firewalld) echo "firewalld (the normal ASL3 firewall)";;
    ufw) echo "ufw";;
    nftables) echo "nftables";;
    iptables) echo "iptables";;
    *) echo "no firewall";;
  esac
}

# ------------------------------------------------------------------------------
# Ports to allow on the tunnel
# ------------------------------------------------------------------------------
read_ports() {
  local p
  p=$(grep -hiE '^[[:space:]]*bindport[[:space:]]*=' /etc/asterisk/iax.conf 2>/dev/null | head -1 | sed -E 's/.*=[[:space:]]*([0-9]+).*/\1/' || true)
  [[ "$p" =~ ^[0-9]+$ ]] && (( p > 0 && p < 65536 )) && IAX_PORT=$p
  p=$(grep -hiE '^[[:space:]]*port[[:space:]]*=' /etc/asterisk/voter.conf 2>/dev/null | head -1 | sed -E 's/.*=[[:space:]]*([0-9]+).*/\1/' || true)
  [[ "$p" =~ ^[0-9]+$ ]] && (( p > 0 && p < 65536 )) && VOTER_PORT=$p
  return 0
}
module_loaded() { grep -qE "^[[:space:]]*load[[:space:]]*=>[[:space:]]*$1" /etc/asterisk/modules.conf 2>/dev/null; }

# Is it let in on the 44Net address right now? Prints open, closed or unknown.
# Only firewalld can be read this way; for the others the answer is unknown.
open_now() {   # $1 firewalld service name, $2 port (e.g. 5198-5199/udp)
  if [[ "$FW" != firewalld ]] || ! firewalld_on; then echo unknown; return; fi
  local z
  z=$(firewall-cmd --get-zone-of-interface="$WG_IF" 2>/dev/null || true)
  [[ -z "$z" || "$z" == "no zone" ]] && z=$(firewall-cmd --permanent --get-zone-of-interface="$WG_IF" 2>/dev/null || true)
  [[ -z "$z" || "$z" == "no zone" ]] && z=$(firewall-cmd --get-default-zone 2>/dev/null)
  local svc="$1"
  [[ "$1" == rtcm && "$2" != 1667/udp ]] && svc="-"    # the rtcm service is port 1667 only
  if [[ " $(firewall-cmd --permanent --zone="$z" --list-services 2>/dev/null) " == *" $svc "* ]] ||
     [[ " $(firewall-cmd --permanent --zone="$z" --list-ports 2>/dev/null) " == *" $2 "* ]]; then
    echo open
  else
    echo closed
  fi
}

# EchoLink and VOTER. Nothing is asked when what is open now already matches what
# the node uses. Otherwise one question, and Enter keeps it as it is now.
#   $1 name  $2 firewalld service  $3 port  $4 Asterisk module  $5 variable to set
choose_one() {
  local name="$1" svc="$2" port="$3" mod="$4" var="$5" state used=0
  module_loaded "$mod" && used=1
  state=$(open_now "$svc" "$port")
  if [[ "$state" == open && $used == 1 ]]; then
    ok "${name} is let in now and this node uses it: kept"; printf -v "$var" 1; return
  fi
  if [[ "$state" == closed && $used == 0 ]]; then
    ok "${name} stays closed (this node does not use it)"; printf -v "$var" 0; return
  fi
  local qtext d=1
  case "$state" in
    open)   qtext="${name} is let in now, but this node does not seem to use it. Keep ${name} open (UDP ${port%/udp})? Enter keeps it." ;;
    closed) qtext="This node seems to use ${name}, but it is not let in now. Let ${name} in (UDP ${port%/udp})?" ;;
    *)      if (( used )); then qtext="This node seems to use ${name}. Let ${name} in (UDP ${port%/udp})?"
            else qtext="This node does not seem to use ${name}. Let ${name} in anyway (UDP ${port%/udp})?"; d=0; fi ;;
  esac
  if ask_def "$qtext" "$d"; then printf -v "$var" 1; else printf -v "$var" 0; fi
}

choose_services() {
  say ""
  say "AllStar (UDP ${IAX_PORT}) will always be let in on the 44Net address."
  choose_one "EchoLink" echolink "5198-5199/udp" chan_echolink USE_ECHOLINK
  choose_one "VOTER" rtcm "${VOTER_PORT}/udp" chan_voter USE_VOTER
}

# ------------------------------------------------------------------------------
# Safety checks before any change
# ------------------------------------------------------------------------------
lockout_check() {
  local ips listen line laddr lport bad=""
  ips=$(tunnel_ips)
  [[ -n "$ips" ]] || { note "tunnel ${WG_IF} is down right now, so nobody can be connected over it"; return 0; }
  have ss || { warn "cannot check open connections (no 'ss' command)"; return 0; }
  listen=" $(ss -Htln 2>/dev/null | awk '{n=split($4,a,":"); print a[n]}' | sort -u | tr '\n' ' ') "
  while read -r line; do
    laddr="$line"; lport="${laddr##*:}"; laddr="${laddr%:*}"
    laddr="${laddr#[}"; laddr="${laddr%]}"; laddr="${laddr#::ffff:}"
    if grep -qxF "$laddr" <<<"$ips" && [[ "$listen" == *" ${lport} "* ]]; then
      bad+="${laddr}:${lport} "
    fi
  done < <(ss -Htn state established 2>/dev/null | awk '{print $3}')
  if [[ -n "$bad" ]]; then
    say ""
    say "You (or someone) are connected to this node THROUGH its 44Net address right now"
    say "(${bad% }). This firewall would cut that connection and lock you out."
    die "connect over Tailscale, your local network or the hotspot instead, then run this again."
  fi
  ok "nobody is connected over the 44Net address (${ips//$'\n'/ }), so nobody gets cut off"
}

tailscale_check() {
  if have tailscale && tailscale status >/dev/null 2>&1; then
    ok "Tailscale is up ($(tailscale ip -4 2>/dev/null | head -1)): your remote way in is not touched"
  else
    warn "Tailscale is not running or not logged in."
    say "        This firewall only touches the 44Net tunnel, so SSH over your local network"
    say "        or hotspot keeps working. But if this node is far away, make sure you have"
    say "        a way in that does not use the 44Net address."
    (( DRY )) || ask_yes "Go on anyway?" || die "you chose to stop."
  fi
}

# ------------------------------------------------------------------------------
# Running changes: show, ask, run, remember how to undo
# ------------------------------------------------------------------------------
q() { printf '%q ' "$@"; }

backup_now() {
  (( BACKED_UP )) && return 0
  local d
  d="${BACKUP_ROOT}/$(date +%Y%m%d-%H%M%S)"
  mkdir -p "$d"
  case "$FW" in
    firewalld)
      tar -czf "$d/etc-firewalld.tgz" -C /etc firewalld 2>/dev/null || true
      firewall-cmd --list-all-zones >"$d/all-zones.txt" 2>&1 || true ;;
    ufw)
      tar -czf "$d/etc-ufw.tgz" -C /etc ufw 2>/dev/null || true
      ufw status numbered >"$d/ufw-status.txt" 2>&1 || true ;;
  esac
  have nft && { nft list ruleset >"$d/nft-ruleset.txt" 2>&1 || true; }
  have iptables-save && { iptables-save >"$d/iptables-save.txt" 2>&1 || true; }
  if [[ "$WG_KIND" == "nm" && -n "$WG_UUID" && "$WG_UUID" != "-" ]]; then
    nmcli -g connection.zone connection show "$WG_UUID" >"$d/nm-zone.txt" 2>&1 || true
  fi
  mkdir -p "$STATE_DIR"
  echo "$d" >"${STATE_DIR}/last-backup"
  ok "backed up your current firewall settings to ${d}"
  BACKED_UP=1
}

remember_undo() { mkdir -p "$STATE_DIR"; printf '%s\n' "$1" >>"$UNDO_FILE"; }

# step "what it does in plain words" "undo command (already quoted)" command args...
step() {
  local desc="$1" undo="$2"; shift 2
  say ""
  say "--- ${desc}"
  say "    Command: $(q "$@")"
  if (( DRY )); then
    [[ -n "$PLAN_FILE" ]] && printf '%s\n' "$desc" >>"$PLAN_FILE"
    say "    (dry run: not done)"; return 0
  fi
  if (( ! AUTO )) && ! ask_yes "    Do this?"; then say "    Skipped."; SKIPPED=$((SKIPPED + 1)); return 1; fi
  backup_now
  if "$@"; then
    [[ -n "$undo" ]] && remember_undo "$undo"
    CHANGED=$((CHANGED + 1)); ok "done"
    return 0
  fi
  die "that command failed (see the message above). What was done before it can be taken back with: sudo bash $0 --undo"
}

# ------------------------------------------------------------------------------
# firewalld
# ------------------------------------------------------------------------------
fwd() { firewall-cmd "$@"; }
fwd_has_service() { fwd --get-services 2>/dev/null | tr ' ' '\n' | grep -qx "$1"; }
fwd_zone_exists() { fwd --permanent --get-zones 2>/dev/null | tr ' ' '\n' | grep -qx "$1"; }

# Allowed items for the zone: "service:NAME" or "port:N/udp", plus the same in the other form.
fwd_allowed_list() {
  if fwd_has_service iax2; then echo "service:iax2"; fi
  echo "port:${IAX_PORT}/udp"
  if (( USE_ECHOLINK )); then
    fwd_has_service echolink && echo "service:echolink"
    echo "port:5198-5199/udp"; echo "port:5198/udp"; echo "port:5199/udp"
  fi
  if (( USE_VOTER )); then
    fwd_has_service rtcm && echo "service:rtcm"
    echo "port:${VOTER_PORT}/udp"
  fi
}

fwd_open_one() {  # $1 zone, $2 service name or "", $3 port
  local z="$1" svc="$2" port="$3" what="$4"
  local svcs ports
  svcs=" $(fwd --permanent --zone="$z" --list-services) "
  ports=" $(fwd --permanent --zone="$z" --list-ports) "
  # The named services only cover the normal ports. On another port, open that port itself.
  case "$svc:$port" in
    iax2:4569/udp|rtcm:1667/udp|echolink:*) ;;
    *) svc="" ;;
  esac
  if [[ -n "$svc" && "$svcs" == *" $svc "* ]] || [[ "$ports" == *" $port "* ]]; then
    ok "${what} is already let in on zone ${z}"; return 0
  fi
  if [[ -n "$svc" ]] && fwd_has_service "$svc"; then
    step "Let ${what} in on the 44Net address (zone ${z})" \
      "$(q firewall-cmd --permanent --zone="$z" --remove-service="$svc")" \
      firewall-cmd --permanent --zone="$z" --add-service="$svc" || true
  else
    step "Let ${what} in on the 44Net address (zone ${z}, port ${port})" \
      "$(q firewall-cmd --permanent --zone="$z" --remove-port="$port")" \
      firewall-cmd --permanent --zone="$z" --add-port="$port" || true
  fi
}

setup_firewalld() {
  local cur perm_zone z ifs srcs others target allowed item
  say ""
  say "=== Firewall: firewalld ==="
  perm_zone=$(fwd --permanent --get-zone-of-interface="$WG_IF" 2>/dev/null || true)
  [[ "$perm_zone" == "no zone" ]] && perm_zone=""
  cur=$(fwd --get-zone-of-interface="$WG_IF" 2>/dev/null || true)
  [[ "$cur" == "no zone" ]] && cur=""
  [[ -n "$cur" ]] || cur="$perm_zone"
  say "Tunnel ${WG_IF} is now in zone: ${cur:-none (it uses the default zone, $(fwd --get-default-zone))}"

  # A zone is "the tunnel's own" when it holds only this tunnel, no sources, and
  # is not the default zone (the default zone also covers tailscale0 and Wi-Fi).
  is_own_zone() {
    local zz="$1" i
    [[ -n "$zz" && "$zz" != "$(fwd --get-default-zone)" ]] || return 1
    for i in $(fwd --permanent --zone="$zz" --list-interfaces 2>/dev/null) $(fwd --zone="$zz" --list-interfaces 2>/dev/null); do
      [[ "$i" == "$WG_IF" ]] || return 1
    done
    [[ -z "$(fwd --permanent --zone="$zz" --list-sources 2>/dev/null)$(fwd --zone="$zz" --list-sources 2>/dev/null)" ]]
  }

  if is_own_zone "$cur"; then
    z="$cur"
    ok "${WG_IF} already has its own zone (${z}). Only that zone is looked at."
  elif [[ "$WG_KIND" == "nm" ]]; then
    say ""
    say "This tunnel was made by the AllStarLink web page (NetworkManager). The web page"
    say "puts it in its own firewall zone itself. Please turn that on in the web page:"
    say "open 44Net Connect and set up its firewall zone (${ZONE}). Then, if you like,"
    say "run this script again to check that only AllStar/EchoLink/VOTER are open there."
    die "not changing a zone the web page manages."
  else
    z="$ZONE"
    if fwd_zone_exists "$z"; then
      ifs="$(fwd --permanent --zone="$z" --list-interfaces) $(fwd --zone="$z" --list-interfaces)"
      srcs="$(fwd --permanent --zone="$z" --list-sources)"
      others=$(tr ' ' '\n' <<<"$ifs" | grep -vx "$WG_IF" | grep -v '^$' | sort -u | tr '\n' ' ' || true)
      if [[ -n "${others// /}" || -n "$srcs" ]]; then
        die "a zone named ${z} already exists and holds other things (${others}${srcs}). Not mixing the tunnel into it."
      fi
      ok "zone ${z} already exists and is empty: it will be used"
    else
      step "Make a new firewall zone called ${z}, just for the 44Net tunnel (ASL3's own name for it)" \
        "$(q firewall-cmd --permanent --delete-zone="$z")" \
        firewall-cmd --permanent --new-zone="$z" || die "the tunnel needs its own zone; nothing else to do without it."
    fi
  fi

  # Open what should be open, BEFORE moving the tunnel, so AllStar never drops.
  if (( DRY )) && ! fwd_zone_exists "$z"; then
    if [[ -n "$PLAN_FILE" ]]; then
      echo "Let AllStar in on the 44Net address (zone ${z})" >>"$PLAN_FILE"
      if (( USE_ECHOLINK )); then echo "Let EchoLink in on the 44Net address (zone ${z})" >>"$PLAN_FILE"; fi
      if (( USE_VOTER )); then echo "Let VOTER in on the 44Net address (zone ${z})" >>"$PLAN_FILE"; fi
    fi
    say ""; say "--- (dry run) the new zone would then get:"
    say "    firewall-cmd --permanent --zone=${z} --$( [[ $IAX_PORT == 4569 ]] && echo "add-service=iax2   (or --add-port=4569/udp)" || echo "add-port=${IAX_PORT}/udp")"
    if (( USE_ECHOLINK )); then say "    firewall-cmd --permanent --zone=${z} --add-service=echolink   (or --add-port=5198-5199/udp)"; fi
    if (( USE_VOTER )); then say "    firewall-cmd --permanent --zone=${z} --$( [[ $VOTER_PORT == 1667 ]] && echo "add-service=rtcm   (or --add-port=1667/udp)" || echo "add-port=${VOTER_PORT}/udp")"; fi
  else
    fwd_open_one "$z" iax2 "${IAX_PORT}/udp" "AllStar (IAX2, UDP ${IAX_PORT})"
    if (( USE_ECHOLINK )); then fwd_open_one "$z" echolink "5198-5199/udp" "EchoLink (UDP 5198-5199)"; fi
    if (( USE_VOTER )); then fwd_open_one "$z" rtcm "${VOTER_PORT}/udp" "VOTER (UDP ${VOTER_PORT})"; fi
  fi

  # Move the tunnel into its own zone (hand-made tunnel only).
  if [[ "$cur" != "$z" ]]; then
    if [[ -n "$perm_zone" ]]; then
      step "Move tunnel ${WG_IF} from zone ${perm_zone} into zone ${z}. After this, only what is let in on ${z} can come in over the 44Net address. Your other connections (Wi-Fi, hotspot, Tailscale) stay in ${perm_zone}, unchanged." \
        "$(q firewall-cmd --permanent --zone="$perm_zone" --change-interface="$WG_IF")" \
        firewall-cmd --permanent --zone="$z" --change-interface="$WG_IF" || true
    else
      step "Put tunnel ${WG_IF} into zone ${z}. After this, only what is let in on ${z} can come in over the 44Net address. Your other connections (Wi-Fi, hotspot, Tailscale) are not touched." \
        "$(q firewall-cmd --permanent --zone="$z" --remove-interface="$WG_IF")" \
        firewall-cmd --permanent --zone="$z" --add-interface="$WG_IF" || true
    fi
  fi

  # Anything else open on the tunnel's own zone: offer to close, one at a time.
  if fwd_zone_exists "$z"; then
    allowed=$(fwd_allowed_list)
    for item in $(fwd --permanent --zone="$z" --list-services); do
      grep -qx "service:${item}" <<<"$allowed" && continue
      say ""
      warn "zone ${z} also lets in '${item}' from the whole internet over the 44Net address."
      step "Close '${item}' on the 44Net address only (it stays open over Wi-Fi, hotspot and Tailscale)" \
        "$(q firewall-cmd --permanent --zone="$z" --add-service="$item")" \
        firewall-cmd --permanent --zone="$z" --remove-service="$item" || true
    done
    for item in $(fwd --permanent --zone="$z" --list-ports); do
      grep -qx "port:${item}" <<<"$allowed" && continue
      say ""
      warn "zone ${z} also lets in port ${item} from the whole internet over the 44Net address."
      step "Close port ${item} on the 44Net address only" \
        "$(q firewall-cmd --permanent --zone="$z" --add-port="$item")" \
        firewall-cmd --permanent --zone="$z" --remove-port="$item" || true
    done
    target=$(fwd --permanent --zone="$z" --get-target 2>/dev/null || echo default)
    if [[ "$target" == "ACCEPT" ]]; then
      warn "zone ${z} is set to let EVERYTHING in (target ACCEPT)."
      step "Set zone ${z} back to the normal setting (only what is listed may come in)" \
        "$(q firewall-cmd --permanent --zone="$z" --set-target=ACCEPT)" \
        firewall-cmd --permanent --zone="$z" --set-target=default || true
    fi
    local rich
    rich=$(fwd --permanent --zone="$z" --list-rich-rules 2>/dev/null || true)
    [[ -z "$rich" ]] || note "zone ${z} also has rich rules; not touched. See: sudo firewall-cmd --zone=${z} --list-all"
  fi

  if (( CHANGED )) || (( DRY )); then
    step "Make the changes take effect now (firewalld reload; open connections stay up)" "" \
      firewall-cmd --reload || say "    Not reloaded: changes take effect at the next reboot."
  fi
  if ! (( DRY )) && fwd_zone_exists "$z"; then
    say ""; say "Zone ${z} now:"
    fwd --permanent --zone="$z" --list-all | sed 's/^/    /'
  fi
}

# ------------------------------------------------------------------------------
# ufw
# ------------------------------------------------------------------------------
ufw_specs() {   # one rule per line, in the order they must end up (top first)
  echo "allow in on ${WG_IF} to 0.0.0.0/0 port ${IAX_PORT} proto udp comment ${UFW_TAG}"
  if (( USE_ECHOLINK )); then echo "allow in on ${WG_IF} to 0.0.0.0/0 port 5198:5199 proto udp comment ${UFW_TAG}"; fi
  if (( USE_VOTER )); then echo "allow in on ${WG_IF} to 0.0.0.0/0 port ${VOTER_PORT} proto udp comment ${UFW_TAG}"; fi
  echo "deny in on ${WG_IF} to 0.0.0.0/0 comment ${UFW_TAG}"
}

setup_ufw() {
  local -a specs=()
  local s i have_v4 nrules
  say ""
  say "=== Firewall: ufw ==="
  if ufw show added 2>/dev/null | grep -q " on ${WG_IF} "; then
    say "ufw already has rules for ${WG_IF}:"
    ufw show added | grep " on ${WG_IF} " | sed 's/^/    /'
    die "not mixing new rules with ones already there. To redo: --undo first (only removes rules this script added)."
  fi
  mapfile -t specs < <(ufw_specs)
  say "These rules go at the TOP of your ufw list, so they win over older 'allow' rules,"
  say "but only for traffic coming in over ${WG_IF}. Replies to the node's own traffic"
  say "are still let back in (ufw does that by itself). Your other rules are not changed."
  # ufw cannot insert into an empty IPv4 list; in that case add them in order instead.
  nrules=$(ufw status numbered 2>/dev/null | grep -cE '^\[ *[0-9]+\]' || true)
  have_v4=$(ufw status numbered 2>/dev/null | grep -E '^\[ *[0-9]+\]' | grep -vc '(v6)' || true)
  if (( have_v4 > 0 )); then
    # Insert the deny first at 1, then each allow at 1 above it, last allow first.
    for (( i=${#specs[@]}-1; i>=0; i-- )); do
      s="${specs[$i]}"
      # shellcheck disable=SC2086  # the rule is meant to be split into words
      step "ufw: ${s% comment *}" "$(q ufw delete $s)" ufw insert 1 $s || die "a rule was skipped; stopping so the rules never end up in the wrong order. Undo with --undo."
    done
  else
    (( nrules == 0 )) && note "your ufw list is empty: the rules are added in order"
    for s in "${specs[@]}"; do
      # shellcheck disable=SC2086
      step "ufw: ${s% comment *}" "$(q ufw delete $s)" ufw $s || die "a rule was skipped; stopping so the rules never end up in the wrong order. Undo with --undo."
    done
  fi
  (( DRY )) || { say ""; ufw status numbered | sed 's/^/    /'; }
}

# ------------------------------------------------------------------------------
# nftables / iptables: our own table or chain, loaded at boot by a small service
# ------------------------------------------------------------------------------
write_helper() {   # $1 nftables|iptables -> prints the helper script
  local kind="$1" ports="$IAX_PORT"
  if (( USE_ECHOLINK )); then ports+=" 5198:5199"; fi
  if (( USE_VOTER )); then ports+=" ${VOTER_PORT}"; fi
  cat <<EOF
#!/bin/sh
# Made by firewall-44net.sh (k4jlb/asl3-44net-tailscale). Firewall for the 44Net
# tunnel ${WG_IF} ONLY: lets in replies, ping, and UDP ${ports}; drops the rest
# that comes in over ${WG_IF}. Nothing else on the node is touched.
# Remove it all with: sudo bash firewall-44net.sh --undo
IF='${WG_IF}'
PORTS='${ports}'
EOF
  if [[ "$kind" == "nftables" ]]; then
    cat <<'EOF'
start() {
  NFT_PORTS=$(echo "$PORTS" | sed 's/:/-/g; s/ /, /g')
  nft -f - <<NFT
table inet asl3_44net_fw
delete table inet asl3_44net_fw
table inet asl3_44net_fw {
  chain input {
    type filter hook input priority filter - 10; policy accept;
    iifname != "$IF" return
    ct state established,related accept
    ct state invalid drop
    meta l4proto icmp accept
    udp dport { $NFT_PORTS } accept
    counter drop
  }
}
NFT
}
stop() { nft delete table inet asl3_44net_fw 2>/dev/null || true; }
EOF
  else
    cat <<'EOF'
start() {
  iptables -N ASL3_44NET 2>/dev/null || iptables -F ASL3_44NET
  iptables -A ASL3_44NET -m conntrack --ctstate ESTABLISHED,RELATED -j ACCEPT
  iptables -A ASL3_44NET -m conntrack --ctstate INVALID -j DROP
  iptables -A ASL3_44NET -p icmp -j ACCEPT
  for p in $PORTS; do iptables -A ASL3_44NET -p udp --dport "$p" -j ACCEPT; done
  iptables -A ASL3_44NET -j DROP
  iptables -C INPUT -i "$IF" -j ASL3_44NET 2>/dev/null || iptables -I INPUT 1 -i "$IF" -j ASL3_44NET
}
stop() {
  while iptables -D INPUT -i "$IF" -j ASL3_44NET 2>/dev/null; do :; done
  iptables -F ASL3_44NET 2>/dev/null || true
  iptables -X ASL3_44NET 2>/dev/null || true
}
EOF
  fi
  cat <<'EOF'
case "${1:-}" in
  start) stop; start ;;
  stop)  stop ;;
  *) echo "usage: $0 start|stop" >&2; exit 2 ;;
esac
EOF
}

write_unit() {   # $1 nftables|iptables
  local partof="nftables.service"
  [[ "$1" == "iptables" ]] && partof="netfilter-persistent.service"
  cat <<EOF
[Unit]
Description=Firewall for the 44Net tunnel ${WG_IF} only (firewall-44net.sh)
# Loads before the network comes up, after any saved firewall rules, so the
# tunnel is never up unprotected. If it fails, the network still starts.
DefaultDependencies=no
After=local-fs.target nftables.service netfilter-persistent.service
Before=network-pre.target shutdown.target
Wants=network-pre.target
Conflicts=shutdown.target
PartOf=${partof}

[Service]
Type=oneshot
RemainAfterExit=yes
ExecStart=${HELPER} start
ExecStop=${HELPER} stop

[Install]
WantedBy=sysinit.target
EOF
}

install_file() { install -D -m "$1" /dev/stdin "$2"; }   # $1 mode, $2 path; content on stdin
put_helper() { write_helper "$1" | install_file 0755 "$HELPER"; }
put_unit()   { write_unit "$1" | install_file 0644 "$UNIT_FILE" && systemctl daemon-reload; }

confirm_tunnel_only_filter() {
  say ""
  say "*** PLEASE READ ***"
  say "No firewall is running on this node now. This does NOT turn on a full firewall."
  say "It adds one small filter that looks ONLY at traffic coming in over ${WG_IF}"
  say "(your public 44Net address). Wi-Fi, hotspot, local network, SSH and Tailscale"
  say "are not filtered at all, exactly as now."
  if ! (( DRY )); then
    printf 'Type the word  yes  to go on (anything else stops): '
    [[ "$(read_tty)" == "yes" ]] || die "you chose to stop."
  fi
}

table_precheck() {   # $1 nftables|iptables. Runs before anything is asked.
  if [[ -e "$HELPER" || -e "$UNIT_FILE" ]]; then
    die "this script's firewall rules are already set up (${UNIT_NAME}). To change them: --undo first, then run again."
  fi
  if [[ "$1" == "nftables" ]]; then
    have nft || die "the 'nft' command is not installed."
    if nft list tables 2>/dev/null | grep -q " ${NFT_TABLE}\$"; then die "a table named ${NFT_TABLE} already exists."; fi
  else
    have iptables || die "the 'iptables' command is not installed."
    if iptables -S "$IPT_CHAIN" >/dev/null 2>&1; then die "a chain named ${IPT_CHAIN} already exists."; fi
  fi
}

setup_table() {   # $1 nftables|iptables
  local kind="$1"
  say ""
  say "=== Firewall: ${kind} ==="
  say ""
  say "It will add its OWN separate $( [[ $kind == nftables ]] && echo "table (${NFT_TABLE})" || echo "chain (${IPT_CHAIN})" ),"
  say "loaded at every boot by a small service (${UNIT_NAME}). Your own rules and files are"
  say "not changed. What it lets in over ${WG_IF}: replies to the node's own traffic, ping,"
  say "AllStar UDP ${IAX_PORT}$( (( USE_ECHOLINK )) && echo ", EchoLink UDP 5198-5199")$( (( USE_VOTER )) && echo ", VOTER UDP ${VOTER_PORT}"). Everything else over ${WG_IF} is dropped."
  if [[ "$kind" == "nftables" && "$DETECTED" == "nftables" ]]; then
    say ""
    warn "Your own nftables rules still count after this. If they block AllStar, it stays"
    say "        blocked: this script does not open it there. Make sure your own rules let in"
    say "        UDP ${IAX_PORT}$( (( USE_ECHOLINK )) && echo ", 5198-5199")$( (( USE_VOTER )) && echo ", ${VOTER_PORT}") on ${WG_IF}."
  fi
  if (( DRY )); then
    say ""; say "--- (dry run) the helper it would write to ${HELPER}:"
    write_helper "$kind" | sed 's/^/    /'
    say ""; say "--- (dry run) the service it would write to ${UNIT_FILE}:"
    write_unit "$kind" | sed 's/^/    /'
  fi
  step "Write the helper ${HELPER}" "$(q rm -f "$HELPER")" put_helper "$kind" || die "nothing to do without it."
  step "Write the boot service ${UNIT_FILE}" "$(q rm -f "$UNIT_FILE")" put_unit "$kind" || die "nothing to do without it."
  step "Turn the rules on now and at every boot" \
    "$(q systemctl disable --now "$UNIT_NAME")" \
    systemctl enable --now "$UNIT_NAME" || say "    Not turned on. You can do it later with: sudo systemctl enable --now ${UNIT_NAME}"
  if ! (( DRY )); then
    say ""
    if [[ "$kind" == "nftables" ]]; then nft list table inet "$NFT_TABLE" 2>/dev/null | sed 's/^/    /' || true
    else iptables -S "$IPT_CHAIN" 2>/dev/null | sed 's/^/    /' || true; fi
  fi
}

# ------------------------------------------------------------------------------
# Check (look only)
# ------------------------------------------------------------------------------
do_check() {
  local fw z
  say "=== 44Net firewall check (looks only, changes nothing) ==="
  pick_tunnel
  ok "44Net tunnel: ${WG_IF} ($( [[ $WG_KIND == nm ]] && echo "made by the AllStarLink web page" || echo "made by hand"); $(if_up "$WG_IF" && echo up || echo down))"
  fw=$(detect_firewall)
  say "Firewall running: $(fw_words "$fw")"
  case "$fw" in
    firewalld)
      z=$(fwd --get-zone-of-interface="$WG_IF" 2>/dev/null || true)
      [[ -z "$z" || "$z" == "no zone" ]] && z="$(fwd --get-default-zone) (default zone)"
      say "Tunnel ${WG_IF} zone: ${z}"
      fwd --zone="${z%% *}" --list-all 2>/dev/null | sed 's/^/    /' || true ;;
    ufw)
      ufw status verbose | sed 's/^/    /'
      ;;
  esac
  if [[ -e "$UNIT_FILE" ]]; then
    if systemctl is-active --quiet "$UNIT_NAME"; then ok "${UNIT_NAME} is on"; else warn "${UNIT_NAME} is installed but not on"; fi
    have nft && nft list table inet "$NFT_TABLE" >/dev/null 2>&1 && nft list table inet "$NFT_TABLE" | sed 's/^/    /'
    have iptables && iptables -S "$IPT_CHAIN" >/dev/null 2>&1 && iptables -S "$IPT_CHAIN" | sed 's/^/    /'
  fi
  if [[ -s "$UNDO_FILE" ]]; then
    note "this script made $(wc -l <"$UNDO_FILE") change(s); --undo takes them back"
  else
    note "this script has made no changes on this node"
  fi
  [[ "$fw" == "none" ]] && warn "no firewall: your 44Net address is open to the internet"
  return 0
}

# ------------------------------------------------------------------------------
# Undo
# ------------------------------------------------------------------------------
do_undo() {
  local -a lines=()
  local i reload=0
  say "=== Undo: take back what firewall-44net.sh added ==="
  if [[ ! -s "$UNDO_FILE" ]]; then
    say "This script has no changes on record here. Nothing to undo."
    return 0
  fi
  mapfile -t lines <"$UNDO_FILE"
  say "It will run these, newest first:"
  for (( i=${#lines[@]}-1; i>=0; i-- )); do say "    ${lines[$i]}"; done
  grep -q '^firewall-cmd' "$UNDO_FILE" && { reload=1; say "    firewall-cmd --reload"; }
  if (( DRY )); then say "(dry run: nothing done)"; return 0; fi
  ask_yes "Undo all of these?" || { say "Nothing changed."; return 0; }
  for (( i=${#lines[@]}-1; i>=0; i-- )); do
    if bash -c "${lines[$i]}"; then ok "${lines[$i]}"; else warn "could not: ${lines[$i]} (maybe already gone)"; fi
  done
  if (( reload )); then { firewall-cmd --reload >/dev/null && ok "firewalld reloaded"; }; fi
  [[ -e "$UNIT_FILE" ]] || systemctl daemon-reload 2>/dev/null || true
  mv "$UNDO_FILE" "${UNDO_FILE}.done-$(date +%Y%m%d-%H%M%S)"
  say ""
  say "Done. Your firewall is back to how it was before this script."
  [[ -f "${STATE_DIR}/last-backup" ]] && say "The backup from before is still in: $(cat "${STATE_DIR}/last-backup")"
}

# ------------------------------------------------------------------------------
# Main
# ------------------------------------------------------------------------------
while (( $# )); do
  case "$1" in
    --dry-run|-n) DRY=1 ;;
    --check)      MODE="check" ;;
    --undo)       MODE="undo" ;;
    --firewall)   shift; FW="${1:-}" ;;
    --firewall=*) FW="${1#*=}" ;;
    --interface)  shift; WANT_IF="${1:-}" ;;
    --interface=*) WANT_IF="${1#*=}" ;;
    --version)    echo "firewall-44net.sh ${SCRIPT_VERSION}"; exit 0 ;;
    -h|--help)    usage; exit 0 ;;
    *) echo "Unknown option: $1 (try --help)" >&2; exit 2 ;;
  esac
  shift
done

[[ $EUID -eq 0 ]] || { echo "Please run with sudo:  sudo bash $0" >&2; exit 1; }

say "firewall-44net.sh ${SCRIPT_VERSION}: OPTIONAL firewall for your 44Net address"
if (( DRY )); then say "DRY RUN: shows what it would do. Nothing is changed."; fi

case "$MODE" in
  check) do_check; exit 0 ;;
  undo)  do_undo; exit 0 ;;
esac

pick_tunnel
ok "44Net tunnel found: ${WG_IF} ($( [[ $WG_KIND == nm ]] && echo "made by the AllStarLink web page" || echo "made by hand"))"
DETECTED=$(detect_firewall)

if [[ -z "$FW" && "$DETECTED" != none ]]; then
  # It found the firewall itself. Enter = use it; the list only if you say no.
  say ""
  say "${C_OK}This is your firewall: $(fw_words "$DETECTED")${C_END}"
  if ask_def "Continue with this one? (Enter = yes)" 1; then FW="$DETECTED"; fi
fi
if [[ -z "$FW" ]]; then
  say ""
  if [[ "$DETECTED" != none ]]; then
    say "Which firewall do you want to use instead? Type the number and press Enter."
  else
    say "No firewall is running on this node. Type a number and press Enter."
    say "Not sure? Press Enter: that changes nothing and just tells you what it found."
  fi
  say "  1) firewalld   (normal on ASL3)"
  say "  2) ufw"
  say "  3) nftables"
  say "  4) iptables"
  say "  5) none / not sure   (changes nothing, just tells you what it found)"
  printf 'Your choice [Enter = 5]: '
  case "$(read_tty)" in
    1|firewalld) FW=firewalld ;;
    2|ufw) FW=ufw ;;
    3|nftables|nft) FW=nftables ;;
    4|iptables) FW=iptables ;;
    *) FW=none ;;
  esac
fi
case "$FW" in
  firewalld|ufw|nftables|iptables) ;;
  none|unsure|"")
    say ""
    say "Nothing changed. This node is running: $(fw_words "$DETECTED")."
    case "$DETECTED" in
      none) say "If you want one, the gentlest choice here is 3 (nftables): it filters ONLY the 44Net tunnel." ;;
      *) say "To set it up, run this script again and choose: ${DETECTED}" ;;
    esac
    exit 0 ;;
  *) die "unknown firewall '${FW}'. Use firewalld, ufw, nftables or iptables." ;;
esac

# Your choice must match what is really running.
case "$FW" in nftables|iptables) table_precheck "$FW" ;; esac
if [[ "$FW" != "$DETECTED" ]]; then
  if [[ "$DETECTED" == "none" && ( "$FW" == "nftables" || "$FW" == "iptables" ) ]]; then
    confirm_tunnel_only_filter   # allowed only after a clear warning and a typed "yes"
  elif [[ "$DETECTED" == "none" ]]; then
    die "you chose ${FW}, but ${FW} is not running. This script never turns a firewall on (that can lock you out). Choose nftables instead for a tunnel-only filter, or turn ${FW} on yourself first."
  else
    die "you chose ${FW}, but this node is running $(fw_words "$DETECTED"). Two firewalls fight each other. Run again and choose ${DETECTED}."
  fi
fi

say ""
say "=== Safety checks ==="
lockout_check
tailscale_check
read_ports
choose_services

run_setup() {
  case "$FW" in
    firewalld) setup_firewalld ;;
    ufw)       setup_ufw ;;
    nftables|iptables) setup_table "$FW" ;;
  esac
}

# First work out the whole list of changes (a dry run in the background: nothing is
# done), show it in plain words, and ask ONE question.
PLAN_FILE=$(mktemp)
plan_changes() { local DRY=1; run_setup; }
( plan_changes ) >/dev/null || { rm -f "$PLAN_FILE"; exit 1; }   # a safety stop says why
mapfile -t PLAN < <(grep -v '^Make the changes take effect' "$PLAN_FILE")
rm -f "$PLAN_FILE"; PLAN_FILE=""

say ""
if (( ${#PLAN[@]} == 0 )); then
  say "=== Nothing to change ==="
  say "Your 44Net address already lets in only what it should."
  AUTO=1        # nothing will be asked; the lines below just show what was found
else
  say "=== What this will change (${#PLAN[@]} change$( (( ${#PLAN[@]} == 1 )) || echo s)) ==="
  for i in "${!PLAN[@]}"; do say "  $((i + 1)). ${PLAN[$i]}"; done
  say "Only the 44Net address is affected. Wi-Fi, hotspot, home network and Tailscale stay as"
  say "they are. Your current settings are backed up first, and --undo takes it all back."
  if (( DRY )); then
    say ""
    say "(A real run asks once: make all of these changes now? The details follow.)"
  else
    say ""
    say "Make all of these changes now?"
    say "  y      = yes, do them all (recommended)"
    say "  s      = step by step: show and ask about each one"
    say "  Enter  = stop, change nothing"
    printf 'Your answer [y/s/N]: '
    case "$(read_tty)" in
      [Yy]|[Yy][Ee][Ss]) AUTO=1 ;;
      [Ss]) AUTO=0
            say "Each change is shown first and asked about one at a time. Answer y to do it,"
            say "or just press Enter to skip it." ;;
      *) say "Stopped. Nothing changed."; exit 0 ;;
    esac
  fi
fi
run_setup

say ""
if (( DRY )); then
  say "DRY RUN finished. Nothing was changed."
elif (( CHANGED )); then
  say "Finished: ${CHANGED} change(s) made, ${SKIPPED} skipped."
  say "Check that AllStar still works: connect to another node, or look for 'Registered':"
  say "    sudo asterisk -rx \"iax2 show registry\""
  say "To take it all back:  sudo bash $0 --undo"
else
  say "No changes were made."
fi
