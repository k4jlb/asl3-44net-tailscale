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
#
# Safe to run more than once. It never restarts WireGuard or Tailscale, so an
# SSH session over Tailscale is not cut. Changes that need a restart take
# effect at the next reboot.
# ==============================================================================

set -euo pipefail
SCRIPT_VERSION="1.2.1"   # keep in step with the VERSION file
umask 077   # wg0.conf and its backups hold the private key

WG_IF="wg0"
WG_DIR="/etc/wireguard"
WG_CONF="${WG_DIR}/${WG_IF}.conf"
ORIG_BACKUP="${WG_CONF}.before-setup"          # first-run copy, never overwritten
OVERRIDE_DIR="/etc/systemd/system/wg-quick@${WG_IF}.service.d"
OVERRIDE_FILE="${OVERRIDE_DIR}/mobile-resilience.conf"
CLOCK_FILE="${OVERRIDE_DIR}/clock-fix.conf"       # power-cut clock/DNS fix
SYSCTL_FILE="/etc/sysctl.d/90-asl3-disable-ipv6.conf"
NM_DNS_FILE="/etc/NetworkManager/conf.d/90-asl3-dns-none.conf"
RESOLV="/etc/resolv.conf"
STATE_DIR="/var/lib/asl3-44net-tailscale"   # remembers what this script did, for --undo
TS_DROPIN_DIR="/etc/systemd/system/tailscaled.service.d"

# firewalld zones
WG_ZONE="44net"              # wg0: public 44Net address, AllStar (IAX2 UDP 4569) only.
                             # If wg0 already has its own zone (e.g. 44NetConnect), that one is kept.
TS_ZONE="tailnet"            # tailscale0: only the management services below
OLD_TS_ZONE="allstarlink"    # ASL3 default zone (used by --undo)
TS_SERVICES="ssh http https cockpit iax2"   # SSH, Allmon/Supermon web pages, Cockpit, AllStar links over Tailscale
TS_PORTS="5038/tcp 8088/tcp"           # Asterisk Manager (NodeRemote/Node Control), Asterisk HTTP

# /etc/resolv.conf is only locked when every nameserver is one of these public
# resolvers. A home router address (e.g. 192.168.1.1) does not exist on a phone
# hotspot, so locking it in would leave a car node with no DNS.
PUBLIC_DNS="1.1.1.1 1.0.0.1 8.8.8.8 8.8.4.4 9.9.9.9 149.112.112.112 208.67.222.222 208.67.220.220"

RULES_MARK="asl3-44net-tailscale-rules"
NOTE_MARK="[asl3-44net-tailscale]"

# Policy rules added by wg0.conf PostUp when wg0 comes up (priority, selector).
#  5000  Tailscale addresses always use Tailscale's table 52, never the 44Net tunnel.
#  4900  Tailscale's own encrypted packets (fwmark 0x80000) go straight out Wi-Fi,
#        so Tailscale keeps working even when 44Net is down.
RULES=(
  "4900|fwmark 0x80000/0xff0000 lookup main"
  "5000|to 100.64.0.0/10 lookup 52"
)
# Clock fix rules, added by their own systemd drop-in (clock-fix.conf), not wg0.conf.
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

# Permanent zone of an interface, or empty if it has none ("no zone").
zone_of() {
  local z
  z=$(firewall-cmd --permanent --get-zone-of-interface="$1" 2>/dev/null || true)
  [[ "$z" == "no zone" ]] && z=""
  echo "$z"
}

# If wg0 already sits in a zone of its own (not the default zone or a broad one),
# keep using that zone instead of making a second one.
pick_wg_zone() {
  local cur def
  fw_active || return 0
  cur=$(zone_of "$WG_IF")
  def=$(firewall-cmd --get-default-zone 2>/dev/null || true)
  case "$cur" in
    ""|"$def"|allstarlink|public|trusted|home|internal|work|external|dmz) ;;
    *) WG_ZONE="$cur" ;;
  esac
}

# Build the PostUp / PreDown command strings. wg-quick runs hooks with "set -e",
# so every command must succeed or wg0 is torn down: hence "|| true" and loops.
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
  POSTUP_CMDS="${up%; }"
  PREDOWN_CMDS="${down%; }"
}

# ------------------------------------------------------------------------------
# --check : read-only health check
# ------------------------------------------------------------------------------
do_check() {
  set +e   # read-only: keep going past any failed test
  local ip hs now age entry sel prio line ts_zone reg http_reg
  say "=== 1. 44Net tunnel (${WG_IF}) ==="
  if ip link show "$WG_IF" >/dev/null 2>&1; then
    ok "${WG_IF} is up: $(ip -4 -br addr show "$WG_IF" | awk '{print $3}')"
    hs=$(wg show "$WG_IF" latest-handshakes 2>/dev/null | awk '{print $2}' | sort -n | tail -1)
    now=$(date +%s)
    if [[ -n "${hs:-}" && "$hs" != "0" ]]; then
      age=$(( now - hs ))
      if (( age < 180 )); then ok "last handshake ${age}s ago"; else warn "last handshake ${age}s ago (should be under 3 minutes)"; fi
    else
      bad "no handshake with the 44Net server yet"
    fi
  else
    bad "${WG_IF} is not up (try: sudo systemctl status wg-quick@${WG_IF})"
  fi
  ip=$(curl -4 -s --max-time 10 ifconfig.me 2>/dev/null || true)
  if [[ "$ip" == 44.* ]]; then ok "internet sees this node as ${ip}"; else warn "internet sees this node as '${ip:-no answer}' (expected a 44.x address)"; fi

  say "=== 2. Routing rules ==="
  for entry in "${RULES[@]}" "${CLOCK_RULES[@]}"; do
    prio="${entry%%|*}"; sel="${entry#*|}"
    # Match the priority too: Tailscale's own 5210 rule looks the same as 4900.
    line=$(ip rule show | grep "^${prio}:" | grep -F "$sel" | head -1)
    if [[ -n "$line" ]]; then ok "$line"; else bad "missing rule ${prio}: ${sel}"; fi
  done

  say "=== 3. Tailscale ==="
  if have tailscale && tailscale status >/dev/null 2>&1; then
    ok "Tailscale up: $(tailscale ip -4 2>/dev/null | head -1)"
  else
    warn "Tailscale not running or not logged in"
  fi

  say "=== 4. Firewall zones ==="
  pick_wg_zone
  if fw_active; then
    firewall-cmd --get-active-zones | sed 's/^/        /'
    if [[ "$(firewall-cmd --get-zone-of-interface="$WG_IF" 2>/dev/null)" == "$WG_ZONE" ]]; then
      ok "${WG_IF} is in zone ${WG_ZONE} (open: $(firewall-cmd --zone="$WG_ZONE" --list-services) $(firewall-cmd --zone="$WG_ZONE" --list-ports))"
    else
      bad "${WG_IF} is NOT in zone ${WG_ZONE}: SSH/web may be open to the internet"
    fi
    ts_zone=$(firewall-cmd --get-zone-of-interface=tailscale0 2>/dev/null)
    if [[ "$ts_zone" == "$TS_ZONE" ]]; then
      ok "tailscale0 is in zone ${TS_ZONE} (open: $(firewall-cmd --zone="$TS_ZONE" --list-services) $(firewall-cmd --zone="$TS_ZONE" --list-ports))"
    else
      # Only reachable from your own tailnet, so another zone is a choice, not a fault.
      note "tailscale0 uses zone ${ts_zone:-default ($(firewall-cmd --get-default-zone 2>/dev/null))}, not ${TS_ZONE}."
      note "That is fine if you chose it. Nothing to change."
    fi
  else
    warn "firewalld is not running"
  fi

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
}

# ------------------------------------------------------------------------------
# --undo : put things back the way they were before the first run
# ------------------------------------------------------------------------------
do_undo() {
  say "=== Undo ==="
  pick_wg_zone
  if [[ -f "$ORIG_BACKUP" ]]; then
    cp -a "$ORIG_BACKUP" "$WG_CONF"
    ok "restored ${WG_CONF} from ${ORIG_BACKUP}"
  else
    warn "${ORIG_BACKUP} not found; ${WG_CONF} left as is"
  fi
  # Only remove files this script wrote (they carry its name). A hand-made file
  # with the same name is left alone.
  local f entry
  for f in "$OVERRIDE_FILE" "$CLOCK_FILE" "$SYSCTL_FILE"; do
    [[ -f "$f" ]] || continue
    if grep -q 'setup-44net-tailscale' "$f"; then
      rm -f "$f"; ok "removed ${f}"
      if [[ "$f" == "$CLOCK_FILE" ]]; then
        for entry in "${CLOCK_RULES[@]}"; do
          # shellcheck disable=SC2086  # selector words must split
          while ip rule del ${entry#*|} priority "${entry%%|*}" 2>/dev/null; do :; done
        done
      fi
    else
      say "  ${f} was not written by this script; left in place"
    fi
  done
  rmdir "$OVERRIDE_DIR" 2>/dev/null || true
  systemctl daemon-reload
  if [[ -f "${STATE_DIR}/locked-resolv" ]]; then
    chattr -i "$RESOLV" 2>/dev/null || true
    rm -f "${STATE_DIR}/locked-resolv"
    ok "unlocked ${RESOLV}"
  elif lsattr "$RESOLV" 2>/dev/null | awk '{print $1}' | grep -q i; then
    say "  ${RESOLV} was locked before this script ran; left locked (unlock: sudo chattr -i ${RESOLV})"
  fi
  if [[ -f "$NM_DNS_FILE" ]]; then rm -f "$NM_DNS_FILE"; ok "removed ${NM_DNS_FILE}"; fi
  if fw_active && [[ "$(firewall-cmd --permanent --get-zone-of-interface=tailscale0 2>/dev/null || true)" == "$TS_ZONE" ]]; then
    local back="$OLD_TS_ZONE"
    if [[ -f "${STATE_DIR}/tailscale0-zone" ]]; then
      back=$(cat "${STATE_DIR}/tailscale0-zone")
    fi
    if [[ -z "$back" || "$back" == "(default)" ]]; then
      # It had no zone of its own before: take it out, so it falls back to the default zone.
      firewall-cmd --permanent --zone="$TS_ZONE" --remove-interface=tailscale0 >/dev/null
      ok "took tailscale0 out of zone ${TS_ZONE} (back to the default zone, as before)"
    else
      firewall-cmd --permanent --zone="$back" --change-interface=tailscale0 >/dev/null
      ok "moved tailscale0 back to zone ${back}"
    fi
    firewall-cmd --reload >/dev/null
    rm -f "${STATE_DIR}/tailscale0-zone"
  fi
  say ""
  say "Left in place on purpose (they protect the node):"
  say "  - wg0 stays in firewall zone ${WG_ZONE} (check what is open: sudo firewall-cmd --zone=${WG_ZONE} --list-all)"
  say "  - IPv6 stays off on your saved Wi-Fi/Ethernet connections (see README to turn back on)"
  say "  - Tailscale keeps --accept-dns=false"
  say "Nothing was restarted. Reboot to finish: sudo reboot"
}

# ------------------------------------------------------------------------------
# setup
# ------------------------------------------------------------------------------
do_setup() {
  local assume_yes="$1"

  say "=== 44Net (WireGuard) + Tailscale Coexistence Setup version ${SCRIPT_VERSION} ==="
  have ip || die "the 'ip' command is missing"
  have wg-quick || die "WireGuard tools are not installed (sudo apt install -y wireguard-tools)"

  # 1. wg0.conf must exist (or create a template)
  if [[ ! -f "$WG_CONF" ]]; then
    say "No existing ${WG_CONF} found. Creating a blank template..."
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

  # Both must already work before this script runs (see README "Before you install").
  if ! ip link show "$WG_IF" >/dev/null 2>&1; then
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

  local n_iface
  n_iface=$(grep -cE '^[[:space:]]*\[Interface\][[:space:]]*$' "$WG_CONF" || true)
  [[ "$n_iface" == "1" ]] || die "${WG_CONF} must have exactly one [Interface] section (found ${n_iface}). Nothing changed."

  # 2. Endpoint: use an IP address, not a name (no DNS needed to bring up the tunnel)
  local ep_lines ep_val ep_host="" ep_port="" ep_ip=""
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

  # 3. Decide whether /etc/resolv.conf can be locked: only when every nameserver
  #    is a public resolver that works on any connection (home Wi-Fi or hotspot).
  local lock_dns=0 ns ns_all="" ns_other=""
  pick_wg_zone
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
  say "  - add routing rules to ${WG_CONF} (backup made first if it changes)"
  [[ -n "$ep_host" ]] && say "  - change Endpoint '${ep_host}' to its IP ${ep_ip}"
  (( lock_dns )) && grep -qE '^[[:space:]]*DNS[[:space:]]*=' "$WG_CONF" && say "  - turn off the 'DNS =' line in ${WG_CONF}"
  say "  - set boot order for wg-quick@${WG_IF}, and add the power-cut clock fix"
  fw_active && say "  - firewall: ${WG_IF} -> zone ${WG_ZONE} (AllStar only), tailscale0 -> zone ${TS_ZONE} (${TS_SERVICES} ${TS_PORTS})"
  say "  - turn IPv6 off"
  (( lock_dns )) && say "  - lock ${RESOLV} so nothing overwrites it"
  say "Nothing is restarted. Your connection will not drop."
  if [[ "$assume_yes" != "1" ]]; then
    local ans=""
    read -r -p "Continue? [y/N] " ans || true
    [[ "$ans" =~ ^[Yy] ]] || { say "Stopped. Nothing changed."; exit 0; }
  fi
  say ""

  # 4. Write the new wg0.conf (one pass, validated, then swapped in)
  build_hooks
  local newconf
  TMPDIR_SETUP=$(mktemp -d "${WG_DIR}/.setup.XXXXXX")
  trap 'rm -rf "${TMPDIR_SETUP:-}"' EXIT
  newconf="${TMPDIR_SETUP}/${WG_IF}.conf"

  awk -v postup="PostUp = ${POSTUP_CMDS}" -v predown="PreDown = ${PREDOWN_CMDS}" \
      -v rmark="$RULES_MARK" -v nmark="$NOTE_MARK" \
      -v ephost="$ep_host" -v epip="$ep_ip" -v epport="$ep_port" -v lockdns="$lock_dns" '
    # drop rule lines from earlier runs or hand edits, wherever they are
    index($0, rmark) { next }
    /^[ \t]*(PreUp|PostUp|PreDown|PostDown)[ \t]*=/ &&
      ($0 ~ /100\.64\.0\.0\/10 lookup 52/ || $0 ~ /0x80000\/0xff0000 lookup main/ || $0 ~ /dport 123 lookup main/) { next }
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
  #    tailscaled drop-ins that say "After=wg-quick@wg0".
  mkdir -p "$OVERRIDE_DIR"
  (umask 022; cat > "$OVERRIDE_FILE" << 'EOF'
# Written by setup-44net-tailscale.sh
[Unit]
Wants=network-online.target
After=network-online.target

[Service]
Environment=WG_ENDPOINT_RESOLUTION_RETRIES=infinity
EOF
  )
  # Clock fix: its own drop-in. "-" means a failed line never stops wg0.
  local ipbin prio sel clock entry
  ipbin=$(command -v ip)
  clock="# Written by setup-44net-tailscale.sh: power-cut clock fix"$'\n'"[Service]"$'\n'
  for entry in "${CLOCK_RULES[@]}"; do
    prio="${entry%%|*}"; sel="${entry#*|}"
    clock+="ExecStartPost=-${ipbin} rule add ${sel} priority ${prio}"$'\n'
  done
  for entry in "${CLOCK_RULES[@]}"; do
    clock+="ExecStopPost=-${ipbin} rule del priority ${entry%%|*}"$'\n'
  done
  (umask 022; printf '%s' "$clock" > "$CLOCK_FILE")
  ok "clock fix for power cuts (${CLOCK_FILE})"

  systemctl daemon-reload
  systemctl enable "wg-quick@${WG_IF}" >/dev/null 2>&1 || true
  systemctl enable tailscaled >/dev/null 2>&1 || true
  ok "boot settings for wg-quick@${WG_IF}"
  if grep -rqs 'wg-quick@wg0' "$TS_DROPIN_DIR" 2>/dev/null; then
    warn "a tailscaled drop-in mentions wg-quick@wg0 (an older hand-made fix). It is not needed any more but is harmless; see README."
  fi

  # 6. Firewall (firewalld, the ASL3 default)
  if fw_active; then
    local zones cur s p extra
    zones=" $(firewall-cmd --permanent --get-zones) "
    [[ "$zones" == *" ${WG_ZONE} "* ]] || firewall-cmd --permanent --new-zone="$WG_ZONE" >/dev/null
    [[ "$zones" == *" ${TS_ZONE} "* ]] || firewall-cmd --permanent --new-zone="$TS_ZONE" >/dev/null

    cur=$(firewall-cmd --permanent --get-zone-of-interface="$WG_IF" 2>/dev/null || true)
    [[ "$cur" == "$WG_ZONE" ]] || firewall-cmd --permanent --zone="$WG_ZONE" --change-interface="$WG_IF" >/dev/null
    firewall-cmd --permanent --zone="$WG_ZONE" --add-service=iax2 >/dev/null 2>&1 \
      || firewall-cmd --permanent --zone="$WG_ZONE" --add-port=4569/udp >/dev/null
    extra="$(firewall-cmd --permanent --zone="$WG_ZONE" --list-services | tr ' ' '\n' | grep -vx 'iax2' | tr '\n' ' ' || true)"
    extra+="$(firewall-cmd --permanent --zone="$WG_ZONE" --list-ports)"
    [[ -z "${extra// /}" ]] || warn "zone ${WG_ZONE} also allows: ${extra} (open to the whole internet; remove if not needed)"

    for s in $TS_SERVICES; do
      if ! firewall-cmd --permanent --zone="$TS_ZONE" --add-service="$s" >/dev/null 2>&1; then
        if [[ "$s" == "iax2" ]] && firewall-cmd --permanent --zone="$TS_ZONE" --add-port=4569/udp >/dev/null 2>&1; then
          ok "no iax2 service in firewalld; opened 4569/udp instead"
        else
          warn "could not add service ${s}"
        fi
      fi
    done
    for p in $TS_PORTS;    do firewall-cmd --permanent --zone="$TS_ZONE" --add-port="$p"    >/dev/null 2>&1 || warn "could not add port ${p}"; done
    cur=$(zone_of tailscale0)
    if [[ "$cur" != "$TS_ZONE" ]]; then
      # Remember where it was, so --undo can put it back exactly.
      mkdir -p "$STATE_DIR"
      [[ -f "${STATE_DIR}/tailscale0-zone" ]] || (umask 022; echo "${cur:-(default)}" > "${STATE_DIR}/tailscale0-zone")
      firewall-cmd --permanent --zone="$TS_ZONE" --change-interface=tailscale0 >/dev/null
    fi

    firewall-cmd --reload >/dev/null   # keeps open connections
    ok "firewall: ${WG_IF} in ${WG_ZONE}, tailscale0 in ${TS_ZONE}"
  else
    warn "firewalld is not running; firewall not changed. Your 44Net address is public, so protect it (see README)."
  fi

  # 7. IPv6 off (44Net Connect is IPv4 only; a hotspot's IPv6 would go around it).
  #    Loopback keeps IPv6 so local services that listen on ::1 keep working.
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

  # 9. Apply routing rules now if wg0 is already up (no restart needed)
  if ip link show "$WG_IF" >/dev/null 2>&1; then
    bash -c "$POSTUP_CMDS"
    for entry in "${CLOCK_RULES[@]}"; do
      prio="${entry%%|*}"; sel="${entry#*|}"
      # shellcheck disable=SC2086  # selector words must split
      while ip rule del ${sel} priority "${prio}" 2>/dev/null; do :; done
      # shellcheck disable=SC2086
      ip rule add ${sel} priority "${prio}" || warn "could not add rule ${sel}"
    done
    ok "routing rules active now"
  fi

  say ""
  say "Done. Nothing was restarted. To test everything, reboot when convenient:"
  say "    sudo reboot"
  say "then run:"
  say "    sudo bash $0 --check"
  say "To undo:  sudo bash $0 --undo"
}

[[ "${1:-}" == "--version" ]] && { echo "$SCRIPT_VERSION"; exit 0; }
[[ $EUID -eq 0 ]] || die "Please run this script with sudo (e.g., sudo bash $0)"

case "${1:-}" in
  --check) do_check ;;
  --undo)  do_undo ;;
  -y|--yes) do_setup 1 ;;
  "")      do_setup 0 ;;
  -h|--help) sed -n '2,18p' "$0" ;;
  *) die "unknown option '$1' (use --check, --undo, -y or --help)" ;;
esac
