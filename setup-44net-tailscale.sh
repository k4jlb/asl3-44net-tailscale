#!/usr/bin/env bash
# ==============================================================================
# 44Net (WireGuard) + Tailscale Coexistence & Mobile Resilience Setup
# Designed for AllStarLink 3 (ASL3) / Debian / Raspberry Pi Nodes
# Originally from BUBBA KD4HZN. Maintained by K4JLB.
#
# Usage:
#   sudo bash setup-44net-tailscale.sh          set up (asks once before changing)
#   sudo bash setup-44net-tailscale.sh -y       set up without asking
#   sudo bash setup-44net-tailscale.sh --check  read-only health check
#   sudo bash setup-44net-tailscale.sh --undo   put things back (see README)
#   bash setup-44net-tailscale.sh --version     print the version
#   Add  --interface NAME  to set up or --check to pick the 44Net tunnel yourself
#   (only needed if the script finds more than one and cannot tell which).
#
# Works with either kind of 44Net tunnel, and finds it by itself:
#   - made by hand with wg-quick (/etc/wireguard/NAME.conf, wg-quick@NAME),
#     usually named wg0, sometimes 44net or another name
#   - made by the AllStarLink web page (44Net Connect): a NetworkManager
#     tunnel named wg44net, in firewall zone 44NetConnect
#
# It does NOT set up or change any firewall. The routing fix works with any
# firewall or none. Your 44Net address is public, so at the very end it offers
# (asks y/N, default No) to download and run the SEPARATE, optional firewall
# script, firewall-44net.sh (README step 4). Not asked with -y or when piped.
#
# Safe to run more than once. It never restarts WireGuard or Tailscale, so an
# SSH session over Tailscale is not cut. Changes that need a restart take
# effect at the next reboot.
# ==============================================================================

set -euo pipefail
SCRIPT_VERSION="2.3.2"   # keep in step with the VERSION file
umask 077   # the tunnel's .conf file and its backups hold the private key

WG_DIR="/etc/wireguard"
# The 44Net tunnel. Found by pick_tunnel (or --interface); set_paths fills in the rest.
WG_IF=""          # interface name, e.g. wg0, 44net or wg44net
WG_KIND=""        # wgquick (hand-made, /etc/wireguard/NAME.conf) or nm (NetworkManager, e.g. the web page's)
WANT_IF=""        # from --interface
PICK_ERR=""
WG_CONF=""; ORIG_BACKUP=""; OVERRIDE_DIR=""; OVERRIDE_FILE=""; CLOCK_FILE=""
# For a NetworkManager tunnel the routing rules are added by this dispatcher
# script, which NetworkManager runs each time an interface goes up or down.
# (Not ipv4.routing-rules on the connection: the AllStarLink web page rewrites
# those whenever you switch between full and split tunnel.)
NM_DISPATCH="/etc/NetworkManager/dispatcher.d/90-asl3-44net-tailscale"
SYSCTL_FILE="/etc/sysctl.d/90-asl3-disable-ipv6.conf"
NM_DNS_FILE="/etc/NetworkManager/conf.d/90-asl3-dns-none.conf"
RESOLV="/etc/resolv.conf"
STATE_DIR="/var/lib/asl3-44net-tailscale"   # remembers what this script did, for --undo
# A file of your own (made by hand, or pasted from a guide) that this script is about
# to replace is first copied here, under its full path, and --undo puts it back.
SAVED_DIR="${STATE_DIR}/saved"
# The version of this script that last set the node up (Check Node reads it).
VERSION_FILE="${STATE_DIR}/version"
OUR_MARK="Written by setup-44net-tailscale.sh"   # first lines of every file this script writes
TS_DROPIN_DIR="/etc/systemd/system/tailscaled.service.d"
# Cold-boot clock helper (asl3-clock-sync). A Pi with no clock battery starts with
# the wrong time, and systemd-timesyncd may ask for the time once before Wi-Fi or a
# phone hotspot is up, then wait ~17 minutes before asking again. The helper runs
# once per boot and asks it to try again as soon as the network is up, until the
# clock is synchronized. Extra time servers are added in case one does not answer.
CLOCK_SYNC_BIN="/usr/local/sbin/asl3-clock-sync"
CLOCK_SYNC_UNIT="/etc/systemd/system/asl3-clock-sync.service"
CLOCK_SYNC_NTP="/etc/systemd/timesyncd.conf.d/90-asl3-clock.conf"

# Firewall: since 2.0.0 this script changes no firewall. These two names are only
# used by --undo, to put back what versions before 2.0.0 did (tailscale0 moved to
# a "tailnet" zone).
TS_ZONE="tailnet"
OLD_TS_ZONE="allstarlink"    # ASL3 default zone

# /etc/resolv.conf is only locked when every nameserver is one of these public
# resolvers. A home router address (e.g. 192.168.1.1) does not exist on a phone
# hotspot, so locking it in would leave a car node with no DNS.
PUBLIC_DNS="1.1.1.1 1.0.0.1 8.8.8.8 8.8.4.4 9.9.9.9 149.112.112.112 208.67.222.222 208.67.220.220"

RULES_MARK="asl3-44net-tailscale-rules"
NOTE_MARK="[asl3-44net-tailscale]"

# Policy rules added when the 44Net tunnel comes up (priority, selector): by the
# PostUp line in a hand-made tunnel's .conf, or by NM_DISPATCH for a web page tunnel.
#  5000  Tailscale addresses always use Tailscale's table 52, never the 44Net tunnel.
#  4900  Tailscale's own encrypted packets (fwmark 0x80000) go straight out Wi-Fi,
#        so Tailscale keeps working even when 44Net is down.
RULES=(
  "4900|fwmark 0x80000/0xff0000 lookup main"
  "5000|to 100.64.0.0/10 lookup 52"
)
# Clock fix rules: for a hand-made tunnel by their own systemd drop-in
# (clock-fix.conf), not its .conf file; for a web page tunnel by NM_DISPATCH.
#  5001-5003  Time (NTP) and DNS go straight out Wi-Fi. A Pi with no clock battery
#        starts behind after a power cut, the 44Net server rejects the WireGuard
#        handshake until the clock is right, and the clock can't be set through a
#        tunnel that is down. These rules break that loop. Tested on a real Pi 5
#        cold boot (no RTC battery).
CLOCK_RULES=(
  "5001|ipproto udp dport 123 lookup main"
  "5002|ipproto udp dport 53 lookup main"
  "5003|ipproto tcp dport 53 lookup main"
)

say()  { echo "$*"; }
ok()   { echo "  OK    $*"; }
warn() { echo "  WARN  $*"; }
bad()  { echo "  FAIL  $*"; }
note() { echo "  NOTE  $*"; }   # information only, nothing wrong
die()  { echo "ERROR: $*" >&2; exit 1; }

have() { command -v "$1" >/dev/null 2>&1; }
fw_active() { have firewall-cmd && systemctl is-active --quiet firewalld; }
nm_active() { have nmcli && systemctl is-active --quiet NetworkManager; }

# Before replacing a file: if it is the node owner's own (no "Written by" line from
# this script), keep a copy for --undo. Only the first copy is kept, so a re-run never
# loses the original.
keep_own() {
  local f="$1" s
  [[ -f "$f" ]] || return 0
  grep -qF "$OUR_MARK" "$f" && return 0
  s="${SAVED_DIR}${f}"
  [[ -e "$s" ]] && return 0
  mkdir -p "$(dirname "$s")"
  cp -a "$f" "$s"
  note "you already had ${f} (made by hand?). A copy is kept; --undo puts it back."
}
has_own() { [[ -f "${SAVED_DIR}$1" ]]; }

# ------------------------------------------------------------------------------
# Finding the 44Net tunnel
# ------------------------------------------------------------------------------
valid_ifname() { [[ "$1" =~ ^[A-Za-z0-9_=+.-]{1,15}$ ]]; }   # the names wg-quick accepts

# Hand-made tunnels: /etc/wireguard/NAME.conf with a 44.x Address. Prints "NAME wgquick".
wgquick_tunnels() {
  local f n
  for f in "$WG_DIR"/*.conf; do
    [[ -f "$f" ]] || continue
    n=$(basename "$f" .conf)
    valid_ifname "$n" || continue
    grep -qiE '^[[:space:]]*Address[[:space:]]*=[[:space:]]*([^#]*[,[:space:]])?44\.' "$f" || continue
    echo "$n wgquick"
  done
}

# NetworkManager WireGuard connections saved under /etc/NetworkManager with a 44.x
# address, such as the web page's "44Net Connect" (wg44net). Prints "NAME nm UUID".
# NetworkManager also lists, in memory only (under /run), tunnels it merely sees but
# does not run, such as a hand-made wg0; those are skipped.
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

if_up()      { ip link show dev "$1" >/dev/null 2>&1; }   # a WireGuard interface exists only while it is up
wgq_in_use() { systemctl is-active --quiet "wg-quick@$1" 2>/dev/null || systemctl is-enabled --quiet "wg-quick@$1" 2>/dev/null; }
starts_at_boot() {  # $1 name, $2 kind, $3 uuid
  if [[ "$2" == "nm" ]]; then
    [[ "$(nmcli -g connection.autoconnect connection show "$3" 2>/dev/null)" == "yes" ]]
  else
    systemctl is-enabled --quiet "wg-quick@$1" 2>/dev/null
  fi
}

# Choose the tunnel: the one asked for with --interface; else the only one found;
# else the one that is up; else the one that starts at boot. Sets WG_IF and WG_KIND. Returns 1 with PICK_ERR set when it cannot tell (nothing is guessed).
pick_tunnel() {
  local -a names=() kinds=() uuids=() upi=() booti=()
  local n k u i idx list=""
  while read -r n k u; do
    [[ -n "$n" ]] || continue
    idx=-1
    for i in "${!names[@]}"; do [[ "${names[$i]}" == "$n" ]] && idx=$i; done
    if (( idx >= 0 )); then
      # Same name as a hand-made .conf AND a NetworkManager connection: use the one
      # that actually runs it (wg-quick when its unit is running or enabled).
      if [[ "$k" == "nm" ]] && ! wgq_in_use "$n"; then kinds[idx]="nm"; uuids[idx]="$u"; fi
      continue
    fi
    names+=("$n"); kinds+=("$k"); uuids+=("${u:-}")
  done < <(wgquick_tunnels; nm_tunnels)
  for i in "${!names[@]}"; do list+="${names[$i]} "; done
  list="${list% }"

  if [[ -n "$WANT_IF" ]]; then
    for i in "${!names[@]}"; do
      if [[ "${names[$i]}" == "$WANT_IF" ]]; then
        WG_IF="${names[$i]}"; WG_KIND="${kinds[$i]}"; return 0
      fi
    done
    if [[ -f "${WG_DIR}/${WANT_IF}.conf" ]]; then   # a .conf with no 44.x Address line
      WG_IF="$WANT_IF"; WG_KIND="wgquick"; return 0
    fi
    PICK_ERR="no 44Net tunnel named '${WANT_IF}' was found (found: ${list:-none})."
    return 1
  fi

  case "${#names[@]}" in
    0)
      # Nothing with a 44.x address. Keep the old behaviour: wg0 (its .conf, or a
      # blank template made by setup).
      WG_IF="wg0"; WG_KIND="wgquick"; return 0 ;;
    1)
      WG_IF="${names[0]}"; WG_KIND="${kinds[0]}"; return 0 ;;
  esac
  for i in "${!names[@]}"; do
    if_up "${names[$i]}" && upi+=("$i")
    starts_at_boot "${names[$i]}" "${kinds[$i]}" "${uuids[$i]}" && booti+=("$i")
  done
  if (( ${#upi[@]} == 1 )); then
    i=${upi[0]}
  elif (( ${#upi[@]} > 1 )); then
    PICK_ERR="more than one 44Net tunnel is running (${list}). Two tunnels for one node fight each other: stop the one you do not use."
    return 1
  elif (( ${#booti[@]} == 1 )); then
    i=${booti[0]}
  else
    PICK_ERR="found more than one 44Net tunnel (${list}) and none is running. Start the one you use first."
    return 1
  fi
  WG_IF="${names[$i]}"; WG_KIND="${kinds[$i]}"
  return 0
}

kind_words() { [[ "$WG_KIND" == "nm" ]] && echo "made by the AllStarLink web page / NetworkManager" || echo "made by hand, wg-quick"; }

# Moved to the web page's tunnel, but the old hand-made one still starts at boot (or the
# other way round)? Only says so; changes nothing.
warn_second_tunnel() {
  local n k u
  while read -r n k u; do
    [[ -n "$n" && "$n" != "$WG_IF" ]] || continue
    starts_at_boot "$n" "$k" "${u:-}" || continue
    warn "another 44Net tunnel, ${n}, is also set to start at boot. Two tunnels for one node"
    if [[ "$k" == "nm" ]]; then
      warn "fight each other. If you do not use ${n}, turn it off on the AllStarLink web page."
    else
      warn "fight each other. If you do not use ${n}: sudo systemctl disable wg-quick@${n}"
    fi
  done < <(wgquick_tunnels; nm_tunnels)
  return 0
}

set_paths() {
  WG_CONF="${WG_DIR}/${WG_IF}.conf"
  ORIG_BACKUP="${WG_CONF}.before-setup"          # first-run copy, never overwritten
  OVERRIDE_DIR="/etc/systemd/system/wg-quick@${WG_IF}.service.d"
  OVERRIDE_FILE="${OVERRIDE_DIR}/mobile-resilience.conf"
  CLOCK_FILE="${OVERRIDE_DIR}/clock-fix.conf"       # power-cut clock/DNS fix
}

# Build the PostUp / PreDown command strings. wg-quick runs hooks with "set -e",
# so every command must succeed or the tunnel is torn down: hence "|| true" and loops.
# Every delete names the priority, so it only removes this script's own rule.
# Tailscale has an identical-looking rule of its own at priority 5210
# ("fwmark 0x80000/0xff0000 lookup main"); a delete without a priority would
# remove that one too.
build_hooks() {
  local entry prio sel up="" down=""
  for entry in "${RULES[@]}"; do
    prio="${entry%%|*}"; sel="${entry#*|}"
    up+="while ip rule del ${sel} priority ${prio} 2>/dev/null; do :; done; ip rule add ${sel} priority ${prio} || true; "
    down+="while ip rule del ${sel} priority ${prio} 2>/dev/null; do :; done; "
  done
  # The clock rules (5001-5003) are added by the systemd drop-in, but "wg-quick down"
  # by hand does not run it. Left behind, they make the next "wg-quick up" put its own
  # rules at 4999 and 5000, ahead of our 5000, and Tailscale goes into the tunnel.
  for entry in "${CLOCK_RULES[@]}"; do
    prio="${entry%%|*}"; sel="${entry#*|}"
    down+="while ip rule del ${sel} priority ${prio} 2>/dev/null; do :; done; "
  done
  POSTUP_CMDS="${up%; }"
  PREDOWN_CMDS="${down%; }"
}

# awk code that takes this script's lines out of a tunnel's .conf (setup puts fresh
# ones in after that; --undo leaves them out).
# shellcheck disable=SC2016  # awk code, not shell
AWK_OURS='
  # Rule commands from earlier runs or hand edits are taken out, wherever they
  # are. Only those commands: anything else on the same line (an iptables
  # command, say) is kept. A line left with nothing on it is dropped.
  function ours(seg) {
    return seg ~ /ip rule/ && seg ~ /(100\.64\.0\.0\/10 lookup 52|0x80000\/0xff0000 lookup main|dport (123|53) lookup main)/
  }
  function clean_hook(line,   val, n, i, segs, out, seg) {
    val = line; sub(/^[^=]*=/, "", val)
    gsub(/;[ \t]*do[ \t]*:[ \t]*;[ \t]*done/, " @@DODONE@@", val)   # keep "while ...; do :; done" together
    n = split(val, segs, ";")
    out = ""
    for (i = 1; i <= n; i++) {
      seg = segs[i]
      if (ours(seg)) continue
      gsub(/^[ \t]+|[ \t]+$/, "", seg)
      if (seg == "") continue
      out = out (out == "" ? "" : "; ") seg
    }
    gsub(/ @@DODONE@@/, "; do :; done", out)
    return out
  }
  index($0, rmark) { next }
  /^[ \t]*(PreUp|PostUp|PreDown|PostDown)[ \t]*=/ && ours($0) {
    rest = clean_hook($0)
    if (rest == "") next
    key = $0; sub(/[ \t]*=.*/, "", key); sub(/^[ \t]+/, "", key)
    print key " = " rest
    next
  }
'
# The tunnel's .conf as it would be without this script: its rules and notes out, a
# DNS line it had turned off back on. Everything else stays exactly as it is now.
strip_ours() {
  awk -v rmark="$RULES_MARK" -v nmark="$NOTE_MARK" "$AWK_OURS"'
    index($0, "# " nmark " turned off (DNS") == 1 { sub(/^[^)]*\): /, ""); print; next }
    index($0, "# " nmark " Endpoint was:") == 1 { next }
    { print }
  ' "$1"
}
endpoint_of() { grep -E '^[[:space:]]*Endpoint[[:space:]]*=' "$1" | sed -E 's/^[^=]*=[[:space:]]*//; s/[[:space:]]*#.*$//; s/[[:space:]]+$//' || true; }
# Is the tunnel in $1 (now) still the one in $2 (saved before the first run), apart
# from what this script changed? If not sure, the answer is no.
same_tunnel() {
  local now old
  cmp -s <(strip_ours "$1" | grep -vE '^[[:space:]]*Endpoint[[:space:]]*=') \
         <(strip_ours "$2" | grep -vE '^[[:space:]]*Endpoint[[:space:]]*=') || return 1
  now=$(endpoint_of "$1"); old=$(endpoint_of "$2")
  [[ "$now" == "$old" ]] && return 0
  # This script swaps a server name for its IP: still the same if the name gives that IP.
  grep -qxF "# ${NOTE_MARK} Endpoint was: ${old}" "$1" || return 1
  [[ "${now##*:}" == "${old##*:}" ]] || return 1
  grep -qxF "${now%:*}" <<<"$(getent ahostsv4 "${old%:*}" 2>/dev/null | awk '{print $1}')"
}

# Put a hand-made tunnel's .conf back. The copy from before the first run is used only
# if the tunnel is still the same one. If you changed it since (new key, address or
# server), only this script's own lines are taken out of the file as it is now.
undo_conf() {   # $1 the .conf, $2 the copy from before the first run
  local c="$1" b="$2" bak
  if [[ ! -f "$c" ]]; then
    say "  ${c} is not there any more; left that way (old copy: ${b})"; return 0
  fi
  if same_tunnel "$c" "$b"; then
    cp -a "$b" "$c"; ok "restored ${c} from ${b}"; return 0
  fi
  TMPDIR_SETUP=$(mktemp -d "${WG_DIR}/.setup.XXXXXX")
  trap 'rm -rf "${TMPDIR_SETUP:-}"' EXIT
  local new
  new="${TMPDIR_SETUP}/$(basename "$c")"
  strip_ours "$c" > "$new"
  if cmp -s "$new" "$c"; then
    ok "${c}: nothing of this script in it; left as it is"
  elif [[ "$(grep -c 'PrivateKey' "$new" || true)" != "$(grep -c 'PrivateKey' "$c" || true)" ]] || ! wg-quick strip "$new" >/dev/null 2>&1; then
    warn "${c} could not be cleaned safely; left as it is. Its rules do no harm."
  else
    bak="${c}.bak.$(date +%Y%m%d-%H%M%S)"
    cp -a "$c" "$bak"; chmod 600 "$new"; mv -f "$new" "$c"
    ok "took this script's lines out of ${c} (backup: ${bak})"
    note "this tunnel was changed after the first setup, so your address, keys and server stay as they are NOW."
    note "The older file was not put back. It is still in ${b}"
    if ! cmp -s <(strip_ours "$b") "$b"; then
      note "Tailscale rules you had put in by hand before the first setup are only in that older file."
    fi
  fi
  rm -rf "$TMPDIR_SETUP"
}

# ------------------------------------------------------------------------------
# Firewall: advice only
# ------------------------------------------------------------------------------
# Since 2.0.0 this script never changes any firewall (firewalld, ufw, nftables,
# iptables, ...). The routing fix does not need one. It only says, in plain
# words, that the public 44Net address should be behind a firewall, and what to
# allow. --check reports what it finds.
detect_firewall() {
  if fw_active; then echo "firewalld"; return; fi
  if have ufw && ufw status 2>/dev/null | grep -q '^Status: active'; then echo "ufw"; return; fi
  echo "none"
}

firewall_advice() {
  say "=== Firewall: please read ==="
  say "This script does not set up or change any firewall."
  say "Your 44Net address (${WG_IF:-the tunnel}) is PUBLIC: anyone on the internet can reach it."
  say "So the node SHOULD have a firewall. Firewall running now: $(detect_firewall)."
  if [[ "$WG_KIND" == "nm" ]]; then
    say "The AllStarLink web page's 44Net Connect page sets up the firewall zone for its"
    say "tunnel (44NetConnect). Leave only AllStar, EchoLink and VOTER open there."
  fi
  say "Keep open on the 44Net address only: AllStar, UDP 4569"
  say "  (plus EchoLink UDP 5198-5199 if you use EchoLink). Close everything else there"
  say "  (SSH, web pages, Cockpit, Node Control 5038)."
  say "Over Tailscale (only your own devices) these can stay open: SSH 22, web 80/443,"
  say "  Cockpit 9090, AllStar UDP 4569, Node Control 5038."
  say "To see what is open: sudo bash $0 --check (section 4)."
  say "Examples (optional, you run them yourself): docs/FIREWALL.md on the GitHub page."
}

# At the very end of a setup run: offer the SEPARATE, optional firewall script
# (firewall-44net.sh, README step 4). This script itself still never changes the
# firewall. Asked only on a real keyboard (not with -y, not when piped), default No.
FW_URL="https://raw.githubusercontent.com/k4jlb/asl3-44net-tailscale/main/firewall-44net.sh"
firewall_oneliner() {
  say "Later, if you want it: README step 4 on the GitHub page. Copy this one line:"
  say ""
  say "cd ~ && curl -fLO ${FW_URL} && sha256sum firewall-44net.sh && sudo bash firewall-44net.sh --dry-run"
  say ""
}
offer_firewall() {
  local assume_yes="$1" ans="" g="" y="" n=""
  if [[ -t 1 ]]; then g=$'\e[1;32m'; y=$'\e[1;33m'; n=$'\e[0m'; fi
  say ""
  say "=== Optional: firewall for your 44Net address (README step 4) ==="
  if [[ -s "/var/lib/asl3-44net-firewall/undo-commands" ]]; then
    say "The firewall script has already been run on this node. To see what is open now"
    say "(looks only, changes nothing):"
    say ""
    say "sudo bash firewall-44net.sh --check"
    say ""
    return 0
  fi
  if [[ "$assume_yes" == "1" || ! -t 0 || ! -t 1 ]]; then
    firewall_oneliner; return 0
  fi
  read -r -p "${g}Also set up the optional firewall for your 44Net address now? (y/N) ${n}" ans || true
  if [[ ! "$ans" =~ ^[Yy] ]]; then
    say "OK, no firewall changes."
    firewall_oneliner; return 0
  fi
  # Download next to this script (your home folder if you used the README line),
  # owned by you, so the README's own commands can use or replace it later.
  local dir fw
  dir=$(cd "$(dirname "$0")" 2>/dev/null && pwd) || dir="$PWD"
  fw="${dir}/firewall-44net.sh"
  have curl || { say "curl is missing, so the firewall script cannot be downloaded."; firewall_oneliner; return 0; }
  say "Downloading the firewall script (a separate script, firewall-44net.sh) ..."
  if ! curl -fsSL -o "${fw}.part" "$FW_URL"; then
    rm -f "${fw}.part"
    say "Could not download it (no internet?). Nothing changed."
    firewall_oneliner; return 0
  fi
  mv -f "${fw}.part" "$fw"
  chmod 644 "$fw"
  [[ -n "${SUDO_USER:-}" && "${SUDO_USER}" != root ]] && chown "${SUDO_USER}:" "$fw" 2>/dev/null || true
  say "Its fingerprint (compare it with README step 4 on the GitHub page):"
  sha256sum "$fw" | awk '{print "  " $1}'
  say "${y}The firewall script now shows the whole list of changes first and asks once:${n}"
  say "${y}y = do them all, s = step by step, Enter = stop and change nothing.${n}"
  say ""
  bash "$fw" || say "The firewall script stopped (see above). The 44Net + Tailscale setup is still done."
  return 0
}

# Remember one fact for --undo, only the first time (so a re-run never loses the original).
# Versions before 2.0.0 could move tailscale0 to its own zone. Undo that, and only
# what this script recorded doing.
undo_firewalld() {
  fw_active || return 0
  local f ifn back zone what changed=0
  if [[ "$(firewall-cmd --permanent --get-zone-of-interface=tailscale0 2>/dev/null || true)" == "$TS_ZONE" ]]; then
    back="$OLD_TS_ZONE"
    [[ -f "${STATE_DIR}/tailscale0-zone" ]] && back=$(cat "${STATE_DIR}/tailscale0-zone")
    if [[ -z "$back" || "$back" == "(default)" ]]; then
      # It had no zone of its own before: take it out, so it falls back to the default zone.
      firewall-cmd --permanent --zone="$TS_ZONE" --remove-interface=tailscale0 >/dev/null
      ok "took tailscale0 out of zone ${TS_ZONE} (back to the default zone, as before)"
    else
      firewall-cmd --permanent --zone="$back" --change-interface=tailscale0 >/dev/null
      ok "moved tailscale0 back to zone ${back}"
    fi
    changed=1
  fi
  rm -f "${STATE_DIR}/tailscale0-zone"
  # Other firewall changes recorded by this script (none since 2.0.0; kept so undo stays complete).
  for f in "$STATE_DIR"/*-zone; do
    [[ -f "$f" ]] || continue
    ifn=$(basename "$f" -zone); back=$(cat "$f")
    zone=$(firewall-cmd --permanent --get-zone-of-interface="$ifn" 2>/dev/null || true)
    if [[ -n "$zone" && "$zone" != "no zone" ]]; then
      if [[ "$back" == "(default)" ]]; then
        firewall-cmd --permanent --zone="$zone" --remove-interface="$ifn" >/dev/null
        ok "took ${ifn} out of zone ${zone} (back to the default zone, as before)"
      else
        firewall-cmd --permanent --zone="$back" --change-interface="$ifn" >/dev/null
        ok "moved ${ifn} back to zone ${back}"
      fi
      warn "${ifn} is your public 44Net address: check what its zone opens now (sudo firewall-cmd --get-zone-of-interface=${ifn})"
      changed=1
    fi
    rm -f "$f"
  done
  for f in "$STATE_DIR"/added-*; do
    [[ -f "$f" ]] || continue
    zone=${f##*/added-}; what=$(cat "$f")
    case "$what" in
      "service iax2")  firewall-cmd --permanent --zone="$zone" --remove-service=iax2 >/dev/null 2>&1 || true ;;
      "port 4569/udp") firewall-cmd --permanent --zone="$zone" --remove-port=4569/udp >/dev/null 2>&1 || true ;;
    esac
    ok "closed ${what} again in zone ${zone}"
    rm -f "$f"; changed=1
  done
  for f in "$STATE_DIR"/created-zone-*; do
    [[ -f "$f" ]] || continue
    zone=${f##*/created-zone-}
    if [[ -z "$(firewall-cmd --permanent --zone="$zone" --list-interfaces 2>/dev/null)" ]]; then
      firewall-cmd --permanent --delete-zone="$zone" >/dev/null 2>&1 && ok "deleted zone ${zone} (made by this script)"
      changed=1
    else
      say "  zone ${zone} still has interfaces in it; left in place"
    fi
    rm -f "$f"
  done
  (( changed )) && firewall-cmd --reload >/dev/null
  return 0
}

# ------------------------------------------------------------------------------
# Web page (NetworkManager) tunnel: the rules helper
# ------------------------------------------------------------------------------
write_nm_dispatcher() {
  local ipbin entry prio sel up="" down="" text
  ipbin=$(command -v ip)
  for entry in "${RULES[@]}" "${CLOCK_RULES[@]}"; do
    prio="${entry%%|*}"; sel="${entry#*|}"
    up+="    while \$IP rule del ${sel} priority ${prio} 2>/dev/null; do :; done"$'\n'
    up+="    \$IP rule add ${sel} priority ${prio} || true"$'\n'
    down+="    while \$IP rule del ${sel} priority ${prio} 2>/dev/null; do :; done"$'\n'
  done
  text="#!/bin/sh
# Written by setup-44net-tailscale.sh ${SCRIPT_VERSION}. Remove with: sudo bash setup-44net-tailscale.sh --undo
# NetworkManager runs this each time an interface goes up or down. When the 44Net
# tunnel comes up it adds the rules that keep Tailscale working beside it
# (4900, 5000) and the power-cut clock fix (5001-5003); when it goes down it
# removes them. Each delete names its priority, so nothing else is touched.
IFACE=\"${WG_IF}\"
IP=${ipbin}
[ \"\$1\" = \"\$IFACE\" ] || exit 0
case \"\$2\" in
  up)
${up}    ;;
  down)
${down}    ;;
esac
exit 0
"
  mkdir -p "$(dirname "$NM_DISPATCH")"
  keep_own "$NM_DISPATCH"
  (umask 022; printf '%s' "$text" > "${NM_DISPATCH}.new")
  chown root:root "${NM_DISPATCH}.new" 2>/dev/null || true
  chmod 755 "${NM_DISPATCH}.new"
  sh -n "${NM_DISPATCH}.new" || { rm -f "${NM_DISPATCH}.new"; die "internal check failed (rules helper). Nothing changed there."; }
  mv -f "${NM_DISPATCH}.new" "$NM_DISPATCH"
  # NetworkManager starts its dispatcher by itself when needed; enabling it is harmless.
  systemctl enable NetworkManager-dispatcher.service >/dev/null 2>&1 || true
  ok "routing rules helper for ${WG_IF} (${NM_DISPATCH})"
}

# Cold-boot clock helper: three small files. Same files as the stand-alone add-on.
write_clock_sync() {
  local f
  for f in "$CLOCK_SYNC_BIN" "$CLOCK_SYNC_UNIT" "$CLOCK_SYNC_NTP"; do keep_own "$f"; done
  # The hand-pasted add-on (same files) was turned on at boot: remember that for --undo.
  if has_own "$CLOCK_SYNC_UNIT" && systemctl is-enabled --quiet asl3-clock-sync 2>/dev/null; then
    : > "${SAVED_DIR}/asl3-clock-sync.was-on"
  fi
  (umask 022
   cat > "$CLOCK_SYNC_BIN" << 'EOF'
#!/bin/sh
# asl3-clock-sync: cold-boot clock fix for a node with no clock battery.
# Written by setup-44net-tailscale.sh. Remove with: sudo bash setup-44net-tailscale.sh --undo
# After a power-up the clock starts wrong, and systemd-timesyncd may ask for the
# time once before Wi-Fi or the phone hotspot is ready, then wait a long time
# before asking again. This keeps nudging it until the clock is synchronized,
# then stops. It never sets the clock itself and never touches 44Net or Tailscale.
# Runs once per boot (asl3-clock-sync.service). Gives up after 2 hours.
systemctl is-enabled --quiet systemd-timesyncd 2>/dev/null || { echo "systemd-timesyncd not in use; nothing to do"; exit 0; }
synced() { [ "$(timedatectl show -p NTPSynchronized --value 2>/dev/null)" = yes ]; }
nudge() { echo "clock not synchronized yet ($1); restarting systemd-timesyncd"; systemctl restart systemd-timesyncd; }
had_net=no
i=0
while [ "$i" -lt 720 ]; do          # 720 x 10 seconds = 2 hours
  if synced; then echo "clock synchronized: $(date)"; exit 0; fi
  if ip -4 route show default 2>/dev/null | grep -q .; then net=yes; else net=no; fi
  i=$((i + 1))
  if [ "$net" = yes ] && [ "$had_net" = no ]; then
    sleep 5; synced || nudge "network just came up"
  elif [ "$net" = yes ] && { { [ "$i" -le 90 ] && [ $((i % 6)) -eq 0 ]; } || [ $((i % 30)) -eq 0 ]; }; then
    nudge "still waiting"           # every minute for 15 minutes, then every 5 minutes
  fi
  had_net=$net
  sleep 10
done
echo "clock still not synchronized after 2 hours; systemd-timesyncd keeps trying on its own"
exit 0
EOF
   chmod 755 "$CLOCK_SYNC_BIN"
   cat > "$CLOCK_SYNC_UNIT" << 'EOF'
# asl3-clock-sync: cold-boot clock fix (see /usr/local/sbin/asl3-clock-sync)
# Written by setup-44net-tailscale.sh. Remove with: sudo bash setup-44net-tailscale.sh --undo
[Unit]
Description=Nudge the clock to synchronize after power-up (no clock battery)
After=systemd-timesyncd.service

[Service]
Type=simple
ExecStart=/bin/sh /usr/local/sbin/asl3-clock-sync

[Install]
WantedBy=multi-user.target
EOF
   mkdir -p "$(dirname "$CLOCK_SYNC_NTP")"
   cat > "$CLOCK_SYNC_NTP" << 'EOF'
# asl3-clock-sync: extra time servers, tried when the first one does not answer.
# Written by setup-44net-tailscale.sh. Remove with: sudo bash setup-44net-tailscale.sh --undo
# Adds to the servers already set; it does not replace them.
[Time]
NTP=time.cloudflare.com 0.debian.pool.ntp.org 1.debian.pool.ntp.org
EOF
  )
  systemctl daemon-reload
  systemctl enable asl3-clock-sync >/dev/null 2>&1 || warn "could not turn on asl3-clock-sync at boot"
  ok "cold-boot clock helper (${CLOCK_SYNC_UNIT}, extra time servers in ${CLOCK_SYNC_NTP}; from next boot)"
}

# ------------------------------------------------------------------------------
# --check : read-only health check
# ------------------------------------------------------------------------------
do_check() {
  set +e   # read-only: keep going past any failed test
  local ip hs now age entry sel prio line reg http_reg cur_zone fw open_list extra iax
  if ! pick_tunnel; then
    say "=== 1. 44Net tunnel ==="
    bad "$PICK_ERR"
    say "        Pick it yourself by adding:  --interface NAME"
    WG_IF="(unknown)"
  else
    set_paths
    say "=== 1. 44Net tunnel (${WG_IF}, $(kind_words)) ==="
    warn_second_tunnel
  fi
  if [[ "$WG_IF" == "(unknown)" ]]; then
    :
  elif ip link show "$WG_IF" >/dev/null 2>&1; then
    ok "${WG_IF} is up: $(ip -4 -br addr show "$WG_IF" | awk '{print $3}')"
    hs=$(wg show "$WG_IF" latest-handshakes 2>/dev/null | awk '{print $2}' | sort -n | tail -1)
    now=$(date +%s)
    if [[ -n "${hs:-}" && "$hs" != "0" ]]; then
      age=$(( now - hs ))
      if (( age < 180 )); then ok "last handshake ${age}s ago"; else warn "last handshake ${age}s ago (should be under 3 minutes)"; fi
    else
      bad "no handshake with the 44Net server yet"
    fi
  elif [[ "$WG_KIND" == "nm" ]]; then
    bad "${WG_IF} is not up (start it on the AllStarLink web page, 44Net Connect)"
  else
    bad "${WG_IF} is not up (try: sudo systemctl status wg-quick@${WG_IF})"
  fi
  if [[ "$WG_KIND" == "nm" ]]; then
    if [[ -f "$NM_DISPATCH" ]] && grep -q 'setup-44net-tailscale' "$NM_DISPATCH" && grep -q "^IFACE=\"${WG_IF}\"$" "$NM_DISPATCH"; then
      ok "routing rules helper for ${WG_IF} is installed (${NM_DISPATCH})"
    else
      bad "routing rules helper for ${WG_IF} is missing: run the setup again"
    fi
  fi
  ip=$(curl -4 -s --max-time 10 ifconfig.me 2>/dev/null || true)
  if [[ "$ip" == 44.* ]]; then
    ok "internet sees this node as ${ip}"
  elif [[ "$WG_KIND" == "nm" && -n "$ip" ]]; then
    # The web page's "split" mode sends only AllStarLink traffic through 44Net.
    note "internet sees this node as '${ip}'. Fine if the web page uses split routing; with a full tunnel expect a 44.x address."
  else
    warn "internet sees this node as '${ip:-no answer}' (expected a 44.x address)"
  fi

  say "=== 2. Routing rules ==="
  local missing=0
  for entry in "${RULES[@]}" "${CLOCK_RULES[@]}"; do
    prio="${entry%%|*}"; sel="${entry#*|}"
    # Match the priority too: Tailscale's own 5210 rule looks the same as 4900.
    line=$(ip rule show | grep "^${prio}:" | grep -F "$sel" | head -1)
    if [[ -n "$line" ]]; then ok "$line"; else bad "missing rule ${prio}: ${sel}"; missing=1; fi
  done
  if (( missing )); then say "        A reboot puts missing rules back (if not, run the setup again)."; fi

  say "=== 3. Tailscale ==="
  if have tailscale && tailscale status >/dev/null 2>&1; then
    ok "Tailscale up: $(tailscale ip -4 2>/dev/null | head -1)"
  else
    warn "Tailscale not running or not logged in"
  fi

  say "=== 4. Firewall (looked at only; this script does not change it) ==="
  fw=$(detect_firewall)
  case "$fw" in
    firewalld)
      firewall-cmd --get-active-zones | sed 's/^/        /'
      if [[ "$WG_IF" != "(unknown)" ]] && if_up "$WG_IF"; then
        cur_zone=$(firewall-cmd --get-zone-of-interface="$WG_IF" 2>/dev/null)
        [[ "$cur_zone" == "no zone" ]] && cur_zone=""
        cur_zone=${cur_zone:-$(firewall-cmd --get-default-zone 2>/dev/null)}
        open_list="$(firewall-cmd --zone="$cur_zone" --list-services 2>/dev/null) $(firewall-cmd --zone="$cur_zone" --list-ports 2>/dev/null)"
        open_list="${open_list% }"
        # AllStar's own port, if this node does not use the normal 4569.
        iax=$(grep -hiE '^[[:space:]]*bindport[[:space:]]*=' /etc/asterisk/iax.conf 2>/dev/null | head -1 | sed -E 's/[^=]*=[[:space:]]*([0-9]*).*/\1/')
        # shellcheck disable=SC2086  # one service or port per line
        extra=$(printf '%s\n' $open_list | grep -vxE "iax2|echolink|rtcm|4569/udp|${iax:-4569}/udp|5198-5199/udp|5198/udp|5199/udp" | tr '\n' ' ')
        if [[ -z "${extra// /}" ]]; then
          ok "${WG_IF} (public 44Net address) is in zone ${cur_zone}: only AllStar/EchoLink/VOTER open (${open_list# })"
        else
          warn "${WG_IF} (public 44Net address) is in zone ${cur_zone}, which also opens: ${extra}"
          warn "that is open to the whole internet; close what you do not need"
        fi
      fi
      note "tailscale0 uses zone $(firewall-cmd --get-zone-of-interface=tailscale0 2>/dev/null || echo "default ($(firewall-cmd --get-default-zone 2>/dev/null))") (only your own devices reach it)"
      ;;
    ufw)
      note "ufw is running. This script does not read its rules; check them with: sudo ufw status verbose"
      ;;
    *)
      warn "no firewall found (no firewalld, no ufw). Your 44Net address is public: please set one up (see README)"
      ;;
  esac

  say "=== 5. IPv6 (should be off) ==="
  if ip -6 addr show scope global 2>/dev/null | grep -q inet6; then
    bad "IPv6 addresses found:"; ip -6 -br addr show scope global | sed 's/^/        /'
  else
    ok "no global IPv6 addresses"
  fi

  say "=== 6. DNS (${RESOLV}) ==="
  if [[ -L "$RESOLV" ]]; then
    # resolvconf or systemd-resolved manage it. Fine as long as lookups work (tested below).
    note "${RESOLV} is managed by another service (link to $(readlink "$RESOLV"))."
    note "That is fine when the DNS line below says OK. It is not locked, by design."
  else
    if grep -qE '^[[:space:]]*nameserver' "$RESOLV" 2>/dev/null; then
      grep -E '^[[:space:]]*nameserver' "$RESOLV" | sed 's/^/        /'
    else
      bad "no nameserver lines"
    fi
    if lsattr "$RESOLV" 2>/dev/null | awk '{print $1}' | grep -q i; then ok "locked (immutable)"; else warn "not locked"; fi
  fi
  if getent ahostsv4 register.allstarlink.org >/dev/null 2>&1; then ok "DNS lookups work"; else bad "DNS lookup failed"; fi

  say "=== 7. AllStar registration ==="
  if have asterisk; then
    # ASL3 registers over IAX2 by default ("iax2 show registry").
    # Nodes set up for HTTP registration show it in "rpt show registrations" instead,
    # a command that only exists when that module is loaded.
    reg=$(asterisk -rx "iax2 show registry" 2>/dev/null)
    http_reg=$(asterisk -rx "rpt show registrations" 2>/dev/null)
    [[ "$http_reg" == *"No such command"* ]] && http_reg=""
    if [[ -z "$reg$http_reg" ]]; then
      warn "could not ask Asterisk (is it running? try: sudo systemctl status asterisk)"
    else
      [[ -n "$reg" ]] && printf '%s\n' "$reg" | sed 's/^/        /'
      [[ -n "$http_reg" ]] && printf '%s\n' "$http_reg" | sed 's/^/        /'
      if printf '%s\n%s\n' "$reg" "$http_reg" | grep -qw "Registered"; then
        ok "node is registered with AllStarLink"
      else
        warn "not registered yet (normal for a minute or two after boot; check again)"
      fi
    fi
  else
    warn "asterisk command not found"
  fi

  say "=== 8. Clock ==="
  if have timedatectl; then
    if [[ "$(timedatectl show -p NTPSynchronized --value 2>/dev/null)" == yes ]]; then
      ok "clock synchronized: $(date '+%Y-%m-%d %H:%M %Z')"
    else
      bad "clock not synchronized (node thinks it is $(date '+%Y-%m-%d %H:%M %Z'))"
      say "        To ask for the time again now: sudo systemctl restart systemd-timesyncd"
    fi
  else
    warn "timedatectl not found; clock not checked"
  fi
  if systemctl is-enabled --quiet asl3-clock-sync 2>/dev/null; then
    ok "cold-boot clock helper turned on (asl3-clock-sync)"
  else
    warn "cold-boot clock helper (asl3-clock-sync) not turned on: run the setup again"
  fi
}

# ------------------------------------------------------------------------------
# --undo : put things back the way they were before the first run
# ------------------------------------------------------------------------------
do_undo() {
  say "=== Undo ==="
  local f b d entry n found=0 tun_up=0
  # While the 44Net tunnel is up, its live routing rules are left alone until the reboot:
  # taking them out now could cut the Tailscale login you are typing this in.
  for b in "$WG_DIR"/*.conf.before-setup; do
    [[ -f "$b" ]] || continue
    n=$(basename "$b" .conf.before-setup); if if_up "$n"; then tun_up=1; fi
  done
  for d in /etc/systemd/system/wg-quick@*.service.d; do
    [[ -d "$d" ]] || continue
    n=${d##*/wg-quick@}; n=${n%.service.d}; if if_up "$n"; then tun_up=1; fi
  done
  if [[ -f "$NM_DISPATCH" ]]; then
    n=$(sed -n 's/^IFACE="\(.*\)"$/\1/p' "$NM_DISPATCH" | head -1)
    if [[ -n "$n" ]] && if_up "$n"; then tun_up=1; fi
  fi
  # Hand-made (wg-quick) tunnels: every one this script set up, whatever its name.
  for b in "$WG_DIR"/*.conf.before-setup; do
    [[ -f "$b" ]] || continue
    found=1
    undo_conf "${b%.before-setup}" "$b"
    # The restored file has no Tailscale rules of its own: take this script's
    # rules out now too (a hand-made file that has them keeps them running).
    if (( ! tun_up )) && ! grep -qsE '100\.64\.0\.0/10|0x80000' "${b%.before-setup}"; then
      for entry in "${RULES[@]}"; do
        # shellcheck disable=SC2086  # selector words must split
        while ip rule del ${entry#*|} priority "${entry%%|*}" 2>/dev/null; do :; done
      done
    fi
  done
  # Only remove files this script wrote (they carry its name). A hand-made file
  # with the same name is left alone.
  for d in /etc/systemd/system/wg-quick@*.service.d; do
    [[ -d "$d" ]] || continue
    for f in "${d}/mobile-resilience.conf" "${d}/clock-fix.conf"; do
      [[ -f "$f" ]] || continue
      found=1
      if grep -q 'setup-44net-tailscale' "$f"; then
        rm -f "$f"; ok "removed ${f}"
        # Your own clock fix comes back below: keep its rules running.
        if (( ! tun_up )) && [[ "$f" == */clock-fix.conf ]] && ! has_own "$f"; then
          for entry in "${CLOCK_RULES[@]}"; do
            # shellcheck disable=SC2086  # selector words must split
            while ip rule del ${entry#*|} priority "${entry%%|*}" 2>/dev/null; do :; done
          done
        fi
      else
        say "  ${f} was not written by this script; left in place"
      fi
    done
    rmdir "$d" 2>/dev/null || true
  done
  # Web page (NetworkManager) tunnel: the rules helper.
  if [[ -f "$NM_DISPATCH" ]]; then
    found=1
    if grep -q 'setup-44net-tailscale' "$NM_DISPATCH"; then
      rm -f "$NM_DISPATCH"; ok "removed ${NM_DISPATCH}"
      if (( ! tun_up )); then
        for entry in "${RULES[@]}" "${CLOCK_RULES[@]}"; do
          # shellcheck disable=SC2086  # selector words must split
          while ip rule del ${entry#*|} priority "${entry%%|*}" 2>/dev/null; do :; done
        done
        ok "removed this script's routing rules (4900, 5000, 5001-5003)"
      fi
    else
      say "  ${NM_DISPATCH} was not written by this script; left in place"
    fi
  fi
  (( found )) || say "  no 44Net tunnel settings from this script were found"
  # Cold-boot clock helper (also the stand-alone add-on, which has the same files).
  if [[ -f "$CLOCK_SYNC_UNIT" ]] && grep -q 'asl3-clock-sync' "$CLOCK_SYNC_UNIT"; then
    systemctl disable asl3-clock-sync >/dev/null 2>&1 || true
  fi
  for f in "$CLOCK_SYNC_UNIT" "$CLOCK_SYNC_BIN" "$CLOCK_SYNC_NTP"; do
    [[ -f "$f" ]] || continue
    if grep -q 'asl3-clock-sync' "$f"; then
      rm -f "$f"; ok "removed ${f}"
    else
      say "  ${f} was not written by this script; left in place"
    fi
  done
  rmdir "$(dirname "$CLOCK_SYNC_NTP")" 2>/dev/null || true
  f="$SYSCTL_FILE"
  if [[ -f "$f" ]]; then
    if grep -q 'setup-44net-tailscale' "$f"; then
      rm -f "$f"; ok "removed ${f}"
    else
      say "  ${f} was not written by this script; left in place"
    fi
  fi
  systemctl daemon-reload
  if [[ -f "${STATE_DIR}/locked-resolv" ]]; then
    chattr -i "$RESOLV" 2>/dev/null || true
    rm -f "${STATE_DIR}/locked-resolv"
    ok "unlocked ${RESOLV}"
  elif lsattr "$RESOLV" 2>/dev/null | awk '{print $1}' | grep -q i; then
    say "  ${RESOLV} was locked before this script ran; left locked (unlock: sudo chattr -i ${RESOLV})"
  fi
  if [[ -f "$NM_DNS_FILE" ]]; then
    if grep -q 'setup-44net-tailscale' "$NM_DNS_FILE"; then
      rm -f "$NM_DNS_FILE"; ok "removed ${NM_DNS_FILE}"
    else
      say "  ${NM_DNS_FILE} was not written by this script; left in place"
    fi
  fi
  # Put back your own files that this script had replaced (kept in SAVED_DIR).
  if [[ -d "$SAVED_DIR" ]]; then
    while IFS= read -r -d '' f; do
      d="${f#"$SAVED_DIR"}"
      mkdir -p "$(dirname "$d")"
      cp -a "$f" "$d"; rm -f "$f"
      ok "put back your own ${d}"
    done < <(find "$SAVED_DIR" -mindepth 2 -type f -print0 2>/dev/null)
    if [[ -f "${SAVED_DIR}/asl3-clock-sync.was-on" ]]; then
      systemctl daemon-reload
      systemctl enable asl3-clock-sync >/dev/null 2>&1 && ok "your own asl3-clock-sync is turned on again"
      rm -f "${SAVED_DIR}/asl3-clock-sync.was-on"
    fi
    rm -rf "$SAVED_DIR"
  fi
  systemctl daemon-reload
  rm -f "$VERSION_FILE"
  undo_firewalld
  say ""
  say "Left in place on purpose (they protect the node):"
  say "  - your firewall, whatever it is (this script does not change it)"
  say "  - IPv6 stays off on your saved Wi-Fi/Ethernet connections (see README to turn back on)"
  say "  - Tailscale keeps --accept-dns=false"
  if (( tun_up )); then
    say ""
    note "the routing rules stay active until you reboot, so a Tailscale login is not cut now."
    warn "after the reboot nothing keeps 44Net and Tailscale apart any more: Tailscale may not"
    warn "work while 44Net is on. Before you reboot, make sure you can reach this node another"
    warn "way (at the node, or over your home network)."
  fi
  say "Nothing was restarted. Reboot to finish: sudo reboot"
}

# ------------------------------------------------------------------------------
# setup
# ------------------------------------------------------------------------------
do_setup() {
  local assume_yes="$1"

  say "=== 44Net (WireGuard) + Tailscale Coexistence Setup version ${SCRIPT_VERSION} ==="
  have ip || die "the 'ip' command is missing"

  # 0. Which 44Net tunnel? (wg0, 44net, the web page's wg44net, ...)
  pick_tunnel || die "${PICK_ERR}
       To pick it yourself, run the script again with:  --interface NAME
       Nothing changed."
  set_paths
  say "44Net tunnel: ${WG_IF} ($(kind_words))"
  warn_second_tunnel

  if [[ "$WG_KIND" == "wgquick" ]]; then
    have wg-quick || die "WireGuard tools are not installed (sudo apt install -y wireguard-tools)"
    # 1. The tunnel's .conf must exist (or create a template)
    if [[ ! -f "$WG_CONF" ]]; then
      say "No 44Net tunnel found and no ${WG_CONF}."
      say "If your node has the AllStarLink web page, the easy way is its 44Net Connect page:"
      say "set the tunnel up there, then run this script again. Nothing else to do here."
      say "To set it up by hand instead, a blank template is being made..."
      mkdir -p "$WG_DIR"; chmod 700 "$WG_DIR"
      cat > "$WG_CONF" << 'EOF'
[Interface]
PrivateKey = YOUR_44NET_PRIVATE_KEY_HERE
Address = 44.x.x.x/24
MTU = 1280

[Peer]
PublicKey = YOUR_44NET_GATEWAY_PUBLIC_KEY_HERE
Endpoint = YOUR_44NET_GATEWAY_IP:44000
PersistentKeepalive = 15
AllowedIPs = 0.0.0.0/0
EOF
      chmod 600 "$WG_CONF"
      say "Created template at ${WG_CONF}. Fill in your keys, address and gateway IP from"
      say "the 44Net portal (leave out any 'DNS =' line), then run this script again."
      exit 0
    fi
    grep -q 'YOUR_44NET_' "$WG_CONF" && die "${WG_CONF} still has template placeholders (YOUR_44NET_...). Fill them in first."
  fi

  # Both must already work before this script runs (see README "Before you install").
  if ! ip link show "$WG_IF" >/dev/null 2>&1; then
    if [[ "$WG_KIND" == "nm" ]]; then
      die "44Net is not running (no ${WG_IF}). Start it on the AllStarLink web page
       (44Net Connect), confirm it there, then run this again. Nothing changed."
    fi
    die "44Net is not running (no ${WG_IF}). Get 44Net working first, then run this again.
       Start it with:  sudo systemctl enable --now wg-quick@${WG_IF}
       See docs/STEP-BY-STEP-GUIDE.md, Step 2. Nothing changed."
  fi
  if ! have tailscale; then
    die "Tailscale is not installed. Install it and log in first, then run this again.
       See docs/STEP-BY-STEP-GUIDE.md, Step 3. Nothing changed."
  fi
  if ! tailscale status >/dev/null 2>&1; then
    die "Tailscale is installed but not logged in. Log in first, then run this again:
       sudo tailscale up --accept-dns=false
       Nothing changed."
  fi

  local ep_host="" ep_port="" ep_ip=""
  if [[ "$WG_KIND" == "wgquick" ]]; then
    # Saved on Windows? The hidden line endings would make the checks below fail.
    if grep -qE $'^[[:space:]]*\\[Interface\\][[:space:]]*\r$' "$WG_CONF"; then
      die "${WG_CONF} was saved with Windows line endings. Fix the file with this, then run the script again:
       sudo sed -i 's/\\r\$//' ${WG_CONF}
       Nothing changed."
    fi
    local n_iface
    n_iface=$(grep -cE '^[[:space:]]*\[Interface\][[:space:]]*$' "$WG_CONF" || true)
    [[ "$n_iface" == "1" ]] || die "${WG_CONF} must have exactly one [Interface] section (found ${n_iface}). Nothing changed."

    # 2. Endpoint: use an IP address, not a name (no DNS needed to bring up the tunnel)
    local ep_lines ep_val
    ep_lines=$(grep -cE '^[[:space:]]*Endpoint[[:space:]]*=' "$WG_CONF" || true)
    if [[ "$ep_lines" == "1" ]]; then
      ep_val=$(grep -E '^[[:space:]]*Endpoint[[:space:]]*=' "$WG_CONF" | sed -E 's/^[^=]*=[[:space:]]*//; s/[[:space:]]*#.*$//; s/[[:space:]]+$//')
      ep_host="${ep_val%:*}"; ep_port="${ep_val##*:}"
      if [[ "$ep_host" =~ ^[0-9]{1,3}(\.[0-9]{1,3}){3}$ ]]; then
        ep_host=""   # already an IP
      elif [[ "$ep_host" == \[* ]]; then
        warn "Endpoint is an IPv6 address; 44Net Connect is IPv4. Left as is."
        ep_host=""
      else
        ep_ip=$(getent ahostsv4 "$ep_host" 2>/dev/null | awk 'NR==1{print $1}' || true)
        if [[ -z "$ep_ip" ]]; then
          warn "Could not look up Endpoint '${ep_host}'. Left as a name; put the gateway IP in by hand."
          ep_host=""
        fi
      fi
    elif [[ "$ep_lines" != "0" ]]; then
      warn "More than one Endpoint line; Endpoint left as is."
    fi
  fi

  # 3. Decide whether /etc/resolv.conf can be locked: only when every nameserver
  #    is a public resolver that works on any connection (home Wi-Fi or hotspot).
  local lock_dns=0 ns ns_all="" ns_other=""
  if [[ -L "$RESOLV" ]]; then
    warn "${RESOLV} is a link ($(readlink "$RESOLV")), managed by another service. Not locking it."
  else
    while read -r ns; do
      [[ -n "$ns" ]] || continue
      ns_all+="${ns} "
      [[ " ${PUBLIC_DNS} " == *" ${ns} "* ]] || ns_other+="${ns} "
    done < <(awk '$1 == "nameserver" {print $2}' "$RESOLV" 2>/dev/null || true)
    if [[ -z "$ns_all" ]]; then
      warn "${RESOLV} has no nameserver lines. Not locking it. See ROLLBACK.md 'DNS'."
    elif [[ -n "$ns_other" ]]; then
      warn "${RESOLV} uses ${ns_other% } (not a public resolver). Not locking it:"
      warn "a home router or local address may not exist on a phone hotspot."
      warn "To lock DNS, put only public ones in (e.g. 1.1.1.1 and 8.8.8.8) and run this again. See ROLLBACK.md 'DNS'."
    else
      lock_dns=1
    fi
  fi

  say ""
  say "This will:"
  if [[ "$WG_KIND" == "wgquick" ]]; then
    say "  - add routing rules to ${WG_CONF} (backup made first if it changes)"
    [[ -n "$ep_host" ]] && say "  - change Endpoint '${ep_host}' to its IP ${ep_ip}"
    (( lock_dns )) && grep -qE '^[[:space:]]*DNS[[:space:]]*=' "$WG_CONF" && say "  - turn off the 'DNS =' line in ${WG_CONF}"
    say "  - set boot order for wg-quick@${WG_IF}, and add the power-cut clock fix"
  else
    say "  - add a small helper (${NM_DISPATCH}) that puts the routing rules and the"
    say "    power-cut clock fix in place each time ${WG_IF} comes up. The web page's own"
    say "    tunnel settings are not touched."
  fi
  say "  - add a cold-boot clock helper, so the clock is set as soon as Wi-Fi or the"
  say "    hotspot is up (a Pi with no clock battery starts with the wrong time)"
  say "  - turn IPv6 off"
  (( lock_dns )) && say "  - lock ${RESOLV} so nothing overwrites it"
  say "It does NOT change your firewall (see the firewall advice at the end)."
  say "Nothing is restarted. Your connection will not drop."
  local ans=""
  if [[ "$assume_yes" != "1" ]]; then
    read -r -p "Continue? [y/N] " ans || true
    [[ "$ans" =~ ^[Yy] ]] || { say "Stopped. Nothing changed."; exit 0; }
  fi
  say ""

  if [[ "$WG_KIND" == "wgquick" ]]; then
    # 4. Write the new .conf (one pass, validated, then swapped in)
    build_hooks
    local newconf
    TMPDIR_SETUP=$(mktemp -d "${WG_DIR}/.setup.XXXXXX")
    trap 'rm -rf "${TMPDIR_SETUP:-}"' EXIT
    newconf="${TMPDIR_SETUP}/${WG_IF}.conf"

    awk -v postup="PostUp = ${POSTUP_CMDS}" -v predown="PreDown = ${PREDOWN_CMDS}" \
        -v rmark="$RULES_MARK" -v nmark="$NOTE_MARK" \
        -v ephost="$ep_host" -v epip="$ep_ip" -v epport="$ep_port" -v lockdns="$lock_dns" "$AWK_OURS"'
      /^[ \t]*\[Interface\][ \t]*$/ && !done {
        print
        print "# --- added by setup-44net-tailscale.sh (" rmark "): re-run the script instead of editing ---"
        print postup
        print predown
        done = 1
        next
      }
      ephost != "" && /^[ \t]*Endpoint[ \t]*=/ {
        print "# " nmark " Endpoint was: " ephost ":" epport
        print "Endpoint = " epip ":" epport
        next
      }
      lockdns == "1" && /^[ \t]*DNS[ \t]*=/ {
        print "# " nmark " turned off (DNS comes from /etc/resolv.conf): " $0
        next
      }
      { print }
    ' "$WG_CONF" > "$newconf"

    [[ "$(grep -cE '^[[:space:]]*\[Interface\][[:space:]]*$' "$newconf" || true)" == "1" ]] || die "internal check failed ([Interface]). Nothing changed."
    [[ "$(grep -c "^PostUp = ${POSTUP_CMDS:0:20}" "$newconf" || true)" == "1" ]] || die "internal check failed (PostUp). Nothing changed."
    [[ "$(grep -c 'PrivateKey' "$newconf" || true)" == "$(grep -c 'PrivateKey' "$WG_CONF" || true)" ]] || die "internal check failed (PrivateKey). Nothing changed."
    wg-quick strip "$newconf" >/dev/null || die "new config did not pass 'wg-quick strip'. Nothing changed."

    if cmp -s "$newconf" "$WG_CONF"; then
      ok "${WG_CONF} already up to date"
    else
      [[ -f "$ORIG_BACKUP" ]] || cp -a "$WG_CONF" "$ORIG_BACKUP"
      local backup
      backup="${WG_CONF}.bak.$(date +%Y%m%d-%H%M%S)"
      cp -a "$WG_CONF" "$backup"
      chmod 600 "$newconf"
      mv -f "$newconf" "$WG_CONF"
      ok "updated ${WG_CONF} (backup: ${backup}; original: ${ORIG_BACKUP})"
    fi

    # 5. systemd drop-in: wait for the network, retry endpoint lookups forever.
    #    No ordering against tailscaled: the rules do not need it, and an
    #    "After=tailscaled" here can form a boot-order loop with hand-made
    #    tailscaled drop-ins that say "After=wg-quick@<tunnel>".
    mkdir -p "$OVERRIDE_DIR"
    keep_own "$OVERRIDE_FILE"; keep_own "$CLOCK_FILE"
    (umask 022; cat > "$OVERRIDE_FILE" << 'EOF'
# Written by setup-44net-tailscale.sh
[Unit]
Wants=network-online.target
After=network-online.target

[Service]
Environment=WG_ENDPOINT_RESOLUTION_RETRIES=infinity
EOF
    )
    # Clock fix: its own drop-in. "-" means a failed line never stops the tunnel.
    local ipbin prio sel clock entry
    ipbin=$(command -v ip)
    clock="# Written by setup-44net-tailscale.sh: power-cut clock fix"$'\n'"[Service]"$'\n'
    for entry in "${CLOCK_RULES[@]}"; do
      prio="${entry%%|*}"; sel="${entry#*|}"
      clock+="ExecStartPost=-${ipbin} rule add ${sel} priority ${prio}"$'\n'
    done
    # Name the whole rule, not just its number: only this script's own rule goes.
    for entry in "${CLOCK_RULES[@]}"; do
      prio="${entry%%|*}"; sel="${entry#*|}"
      clock+="ExecStopPost=-${ipbin} rule del ${sel} priority ${prio}"$'\n'
    done
    (umask 022; printf '%s' "$clock" > "$CLOCK_FILE")
    ok "clock fix for power cuts (${CLOCK_FILE})"

    systemctl daemon-reload
    systemctl enable "wg-quick@${WG_IF}" >/dev/null 2>&1 || true
    systemctl enable tailscaled >/dev/null 2>&1 || true
    ok "boot settings for wg-quick@${WG_IF}"

  else
    write_nm_dispatcher
  fi
  if grep -rqs 'wg-quick@' "$TS_DROPIN_DIR" 2>/dev/null; then
    warn "a tailscaled drop-in mentions wg-quick@ (an older hand-made fix). It is not needed any more but is harmless; see README."
  fi

  # 6. Cold-boot clock helper (any tunnel kind)
  write_clock_sync

  # 7. IPv6 off (44Net Connect is IPv4 only; a hotspot's IPv6 would go around it).
  #    Loopback keeps IPv6 so local services that listen on ::1 keep working.
  keep_own "$SYSCTL_FILE"
  (umask 022; cat > "$SYSCTL_FILE" << 'EOF'
# Written by setup-44net-tailscale.sh: IPv6 off except loopback
net.ipv6.conf.all.disable_ipv6 = 1
net.ipv6.conf.default.disable_ipv6 = 1
net.ipv6.conf.lo.disable_ipv6 = 0
EOF
  )
  if nm_active; then
    local uuid type
    while IFS=: read -r uuid type; do
      case "$type" in
        802-3-ethernet|802-11-wireless)
          if [[ "$(nmcli -g ipv6.method connection show "$uuid" 2>/dev/null)" != "disabled" ]]; then
            nmcli connection modify "$uuid" ipv6.method disabled \
              && ok "IPv6 off for connection '$(nmcli -g connection.id connection show "$uuid")' (applies next time it connects)"
          fi ;;
      esac
    done < <(nmcli -t -f UUID,TYPE connection show)
  fi
  ok "IPv6 off from next boot (${SYSCTL_FILE})"

  # 8. Keep /etc/resolv.conf from being overwritten
  if (( lock_dns )); then
    if have tailscale && tailscale status >/dev/null 2>&1; then
      if tailscale set --accept-dns=false >/dev/null 2>&1; then
        ok "Tailscale will not change DNS"
      else
        warn "could not run 'tailscale set --accept-dns=false'"
      fi
    fi
    if [[ -d "$(dirname "$NM_DNS_FILE")" ]]; then
      keep_own "$NM_DNS_FILE"
      (umask 022; printf '# Written by setup-44net-tailscale.sh\n[main]\ndns=none\n' > "$NM_DNS_FILE")
      ok "NetworkManager will not change DNS (from next boot)"
    fi
    if lsattr "$RESOLV" 2>/dev/null | awk '{print $1}' | grep -q i; then
      ok "${RESOLV} already locked"
    elif chattr +i "$RESOLV" 2>/dev/null; then
      mkdir -p "$STATE_DIR"; : > "${STATE_DIR}/locked-resolv"
      ok "locked ${RESOLV}"
    else
      warn "could not lock ${RESOLV}"
    fi
  fi

  # 9. Apply routing rules now if the tunnel is already up (no restart needed)
  if ip link show "$WG_IF" >/dev/null 2>&1; then
    if [[ "$WG_KIND" == "nm" ]]; then
      "$NM_DISPATCH" "$WG_IF" up
    else
      bash -c "$POSTUP_CMDS"
      for entry in "${CLOCK_RULES[@]}"; do
        prio="${entry%%|*}"; sel="${entry#*|}"
        # shellcheck disable=SC2086  # selector words must split
        while ip rule del ${sel} priority "${prio}" 2>/dev/null; do :; done
        # shellcheck disable=SC2086
        ip rule add ${sel} priority "${prio}" || warn "could not add rule ${sel}"
      done
    fi
    ok "routing rules active now"
  fi

  # 10. Remember which version set this node up (Check Node compares it with GitHub).
  mkdir -p "$STATE_DIR"
  (umask 022; echo "$SCRIPT_VERSION" > "$VERSION_FILE")

  say ""
  say "Done. Nothing was restarted. To test everything, reboot when convenient:"
  say "    sudo reboot"
  say "then run:"
  say "    sudo bash $0 --check"
  say "To undo:  sudo bash $0 --undo"
  say ""
  firewall_advice
  offer_firewall "$assume_yes"
}

ACTION="setup"; ASSUME_YES=0
while (( $# )); do
  case "$1" in
    --version)   echo "$SCRIPT_VERSION"; exit 0 ;;
    -h|--help)   sed -n '2,30p' "$0"; exit 0 ;;
    --check)     ACTION="check" ;;
    --undo)      ACTION="undo" ;;
    -y|--yes)    ASSUME_YES=1 ;;
    --interface) shift; WANT_IF="${1:-}" ;;
    --interface=*) WANT_IF="${1#*=}" ;;
    *) die "unknown option '$1' (use --check, --undo, -y, --interface NAME or --help)" ;;
  esac
  shift
done
if [[ -n "$WANT_IF" ]] && ! valid_ifname "$WANT_IF"; then
  die "'${WANT_IF}' is not a valid interface name"
fi
[[ $EUID -eq 0 ]] || die "Please run this script with sudo (e.g., sudo bash $0)"

case "$ACTION" in
  check) do_check ;;
  undo)  do_undo ;;
  setup) do_setup "$ASSUME_YES" ;;
esac
