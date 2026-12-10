#!/usr/bin/env bash
# Tests for setup-44net-tailscale.sh on two kinds of node:
#   (a) UPGRADE: a node set up by hand (like a car node: hand-made wg0, its own
#       firewall zone, a pasted clock fix) or by any older version of this script
#       (BUBBA's original, 1.0.0 ... 2.0.0), then the current script run over it;
#   (b) FRESH: a brand-new node that never had any of it.
# Each case also re-runs the script (nothing may be added twice) and runs --undo
# (the node must come back to how it was before the first run).
#
# Run as root on any Linux test box (NOT on a node):  sudo bash tests/test-setup-upgrade.sh
# Every case runs in its own private sandbox: /etc, /usr/local and /var/lib are
# copy-on-write layers that vanish afterwards, and the routing rules live in a
# private network namespace. systemctl, tailscale, firewall-cmd, nmcli, chattr,
# lsattr, getent and curl are stand-ins. Needs: unshare, overlayfs, iproute2,
# wireguard-tools (for "wg-quick strip"), git (older versions come from history).
set -uo pipefail
HERE=$(cd "$(dirname "$0")" && pwd)
REPO="$HERE/.."
CUR="$REPO/setup-44net-tailscale.sh"
[[ $EUID -eq 0 ]] || { echo "run as root (in a sandbox; nothing on this box is changed)"; exit 2; }
for c in unshare ip wg-quick; do command -v "$c" >/dev/null || { echo "needs $c"; exit 2; }; done
T=$(mktemp -d); trap 'rm -rf "$T"' EXIT
PASS=0; FAIL=0
pass() { echo "PASS  $*"; PASS=$((PASS+1)); }
fail() { echo "FAIL  $*"; FAIL=$((FAIL+1)); }

# --- older versions, from git history ---------------------------------------
declare -A OLD=(
  [bubba]=a548bd2 [1.0.0]=9eb34fe [1.0.2]=1fa8874 [1.0.3]=3244d95
  [1.2.0]=8b1ab4e [1.2.1]=965707a [2.0.0]=8a2f658 [2.1.0]=4c96b90
)
mkdir -p "$T/old"
HAVE_GIT=1
for v in "${!OLD[@]}"; do
  git -C "$REPO" show "${OLD[$v]}:setup-44net-tailscale.sh" > "$T/old/$v.sh" 2>/dev/null || HAVE_GIT=0
done

# --- stand-ins ---------------------------------------------------------------
B="$T/bin"; mkdir -p "$B"
# systemctl: state in /var/lib/fake/{active,enabled}; every call logged.
cat > "$B/systemctl" <<'S'
#!/bin/bash
mkdir -p /var/lib/fake; touch /var/lib/fake/active /var/lib/fake/enabled
echo "systemctl $*" >> /var/lib/fake/log
q=0; [[ "$1" == "--quiet" ]] && { q=1; shift; }
cmd=$1; shift; [[ "${1:-}" == "--quiet" ]] && shift
u=${1:-}; u=${u%.service}
case "$cmd" in
  is-active)  grep -qx "$u" /var/lib/fake/active ;;
  is-enabled) grep -qx "$u" /var/lib/fake/enabled ;;
  enable)  for x in "$@"; do [[ "$x" == --* ]] && continue; x=${x%.service}; grep -qx "$x" /var/lib/fake/enabled || echo "$x" >> /var/lib/fake/enabled; done ;;
  disable) for x in "$@"; do x=${x%.service}; sed -i "/^${x//@/\\@}\$/d" /var/lib/fake/enabled; done ;;
  *) exit 0 ;;
esac
S
cat > "$B/tailscale" <<'S'
#!/bin/bash
echo "tailscale $*" >> /var/lib/fake/log
case "$1" in status) exit 0 ;; ip) echo 100.64.0.9 ;; esac
exit 0
S
# chattr/lsattr: the immutable flag is a marker file.
cat > "$B/chattr" <<'S'
#!/bin/bash
mkdir -p /var/lib/fake
case "$1" in +i) touch /var/lib/fake/immutable ;; -i) rm -f /var/lib/fake/immutable ;; esac
S
cat > "$B/lsattr" <<'S'
#!/bin/bash
[[ -f /var/lib/fake/immutable ]] && echo "----i---------e------- $1" || echo "--------------e------- $1"
S
cat > "$B/getent" <<'S'
#!/bin/bash
echo "203.0.113.7     STREAM ${!#}"
S
printf '#!/bin/bash\nexit 6\n' > "$B/curl"
cat > "$B/wg" <<'S'
#!/bin/bash
echo -e "PEERKEY=\t$(( $(date +%s) - 20 ))"
S
cat > "$B/timedatectl" <<'S'
#!/bin/bash
[[ "$*" == *NTPSynchronized* ]] && echo yes
exit 0
S
# firewall-cmd: a small firewalld. Zones in /var/lib/fakefw; changes logged.
cat > "$B/firewall-cmd" <<'S'
#!/bin/bash
D=/var/lib/fakefw; mkdir -p "$D/if" "$D/zone"
zone=""; args=()
for a in "$@"; do case "$a" in --permanent) ;; --zone=*) zone=${a#--zone=} ;; *) args+=("$a") ;; esac; done
a=${args[0]:-}
case "$a" in
  --get-zone-of-interface=*) i=${a#*=}; if [[ -f "$D/if/$i" ]]; then cat "$D/if/$i"; else echo "no zone"; exit 2; fi ;;
  --get-default-zone) echo allstarlink ;;
  --get-zones) ls "$D/zone" | tr '\n' ' '; echo ;;
  --get-active-zones) for z in $(ls "$D/zone"); do echo "$z"; done ;;
  --list-services) cat "$D/zone/$zone" 2>/dev/null | grep '^svc ' | cut -d' ' -f2 | tr '\n' ' '; echo ;;
  --list-ports) cat "$D/zone/$zone" 2>/dev/null | grep '^port ' | cut -d' ' -f2 | tr '\n' ' '; echo ;;
  --list-interfaces) grep -lx "$zone" "$D"/if/* 2>/dev/null | xargs -r -n1 basename | tr '\n' ' '; echo ;;
  --get-target|--state|--reload|--list-all|--list-sources) : ;;
  *)
    echo "firewall-cmd $*" >> "$D/changes"
    case "$a" in
      --new-zone=*) touch "$D/zone/${a#*=}" ;;
      --delete-zone=*) rm -f "$D/zone/${a#*=}" ;;
      --change-interface=*|--add-interface=*) touch "$D/zone/$zone"; echo "$zone" > "$D/if/${a#*=}" ;;
      --remove-interface=*) rm -f "$D/if/${a#*=}" ;;
      --add-service=*) echo "svc ${a#*=}" >> "$D/zone/$zone" ;;
      --remove-service=*) sed -i "/^svc ${a#*=}\$/d" "$D/zone/$zone" ;;
      --add-port=*) echo "port ${a#*=}" >> "$D/zone/$zone" ;;
      --remove-port=*) sed -i "/^port ${a#*=//\//\\/}\$/d" "$D/zone/$zone" ;;
    esac ;;
esac
exit 0
S
# nmcli: one web page tunnel (wg44net) plus a Wi-Fi profile, from /var/lib/fakenm.
cat > "$B/nmcli" <<'S'
#!/bin/bash
D=/var/lib/fakenm; mkdir -p "$D"
echo "nmcli $*" >> /var/lib/fake/log
case "$*" in
  "-t -f UUID,TYPE,FILENAME connection show")
     echo "u-44:wireguard:/etc/NetworkManager/system-connections/44Net Connect.nmconnection"
     echo "u-wifi:802-11-wireless:/etc/NetworkManager/system-connections/home.nmconnection" ;;
  "-t -f UUID,TYPE connection show") echo "u-44:wireguard"; echo "u-wifi:802-11-wireless" ;;
  "-g connection.interface-name connection show u-44") echo wg44net ;;
  "-g ipv4.addresses connection show u-44") echo "44.5.6.7/32" ;;
  "-g connection.autoconnect connection show u-44") echo yes ;;
  "-g ipv6.method connection show u-wifi") cat "$D/v6" 2>/dev/null || echo auto ;;
  "-g connection.id connection show u-wifi") echo home ;;
  "connection modify u-wifi ipv6.method disabled") echo disabled > "$D/v6" ;;
esac
exit 0
S
chmod +x "$B"/*

# --- sandbox -----------------------------------------------------------------
# run_case NAME SCRIPT: runs SCRIPT (bash, with helpers below) in a fresh sandbox.
cat > "$T/helpers.sh" <<'S'
set -uo pipefail
export PATH="$STUBS:$PATH"
fresh_net() {   # a running "tunnel" interface and tailscale0, like a real node
  ip link set lo up
  ip link add "${1:-wg0}" type veth peer name peer44 2>/dev/null
  ip link add tailscale0 type veth peer name peerts 2>/dev/null
}
portal_conf() {   # wg0.conf as the 44Net portal gives it (with a DNS line)
  mkdir -p /etc/wireguard; chmod 700 /etc/wireguard
  cat > "/etc/wireguard/${1:-wg0}.conf" <<'EOF'
[Interface]
PrivateKey = aGVsbG8taGVsbG8taGVsbG8taGVsbG8taGVsbG8taGU=
Address = 44.27.143.244/24
DNS = 44.0.0.1
MTU = 1280

[Peer]
PublicKey = d29ybGQtd29ybGQtd29ybGQtd29ybGQtd29ybGQtd28=
Endpoint = 44.27.232.1:44000
PersistentKeepalive = 15
AllowedIPs = 0.0.0.0/0
EOF
  chmod 600 "/etc/wireguard/${1:-wg0}.conf"
}
public_dns() { rm -f /etc/resolv.conf; printf 'nameserver 1.1.1.1\nnameserver 8.8.8.8\n' > /etc/resolv.conf; }
services() { mkdir -p /var/lib/fake; printf '%s\n' "$@" > /var/lib/fake/active; }
enabled()  { mkdir -p /var/lib/fake; printf '%s\n' "$@" >> /var/lib/fake/enabled; }
fw_zone()  { mkdir -p /var/lib/fakefw/zone /var/lib/fakefw/if; touch "/var/lib/fakefw/zone/$1"; shift; local z; z=$(ls -t /var/lib/fakefw/zone | head -1); }
fw_bind()  { mkdir -p /var/lib/fakefw/zone /var/lib/fakefw/if; touch "/var/lib/fakefw/zone/$2"; echo "$2" > "/var/lib/fakefw/if/$1"; }
fw_svc()   { echo "svc $2" >> "/var/lib/fakefw/zone/$1"; }
rules()    { ip rule show | grep -E '^(49|50)[0-9][0-9]:' ; }
count_rule() { ip rule show | grep -c "^$1:"; }
snapshot() {    # everything the setup script may touch, as one text (for before/after)
  local f
  for f in /etc/wireguard/* /etc/systemd/system/wg-quick@*.service.d/* /etc/systemd/system/asl3-clock-sync.service \
           /usr/local/sbin/asl3-clock-sync /etc/systemd/timesyncd.conf.d/* /etc/sysctl.d/90-asl3* \
           /etc/NetworkManager/dispatcher.d/90-asl3* /etc/NetworkManager/conf.d/90-asl3* /etc/resolv.conf; do
    [[ -f "$f" ]] || continue
    [[ "$f" == *.bak.* || "$f" == *.before-setup ]] && continue   # backups are kept on purpose
    echo "##### $f"; cat "$f"
  done
  echo "##### enabled"; grep -vx tailscaled /var/lib/fake/enabled 2>/dev/null | sort
  echo "##### fw"; for f in /var/lib/fakefw/if/*; do [[ -f "$f" ]] && echo "$(basename "$f") -> $(cat "$f")"; done
  echo "##### immutable"; [[ -f /var/lib/fake/immutable ]] && echo yes || echo no
}
S
run_case() {   # $1 name, $2 body. Prints the body's output; result lines start with "R ".
  local name=$1 body=$2 d="$T/case.$RANDOM"
  mkdir -p "$d"/{etc,usr,var}/{u,w}
  unshare -m -n env STUBS="$B" OLDDIR="$T/old" CUR="$CUR" HELP="$T/helpers.sh" bash -c '
    set -e
    mount -t overlay overlay -o lowerdir=/etc,upperdir='"$d"'/etc/u,workdir='"$d"'/etc/w /etc
    mount -t overlay overlay -o lowerdir=/usr/local,upperdir='"$d"'/usr/u,workdir='"$d"'/usr/w /usr/local
    mount -t overlay overlay -o lowerdir=/var/lib,upperdir='"$d"'/var/u,workdir='"$d"'/var/w /var/lib
    # start from a clean node: nothing of ours from this test box
    rm -rf /etc/wireguard /etc/systemd/system/wg-quick@* /etc/systemd/system/tailscaled.service.d \
      /etc/systemd/system/asl3-clock-sync.service /usr/local/sbin/asl3-clock-sync /etc/systemd/timesyncd.conf.d \
      /etc/sysctl.d/90-asl3* /etc/NetworkManager /var/lib/asl3-44net-tailscale /var/lib/fake /var/lib/fakefw /var/lib/fakenm
    mkdir -p /etc/systemd/system /etc/sysctl.d /usr/local/sbin /var/lib/fake
    set +e
    source "$HELP"
    '"$body"'
  ' 2>&1
}
# Turn "R name ok|bad detail" lines into PASS/FAIL; show the log when anything failed.
judge() {   # $1 case name, $2 output
  local out=$2 line any=0
  while IFS= read -r line; do
    case "$line" in
      "R ok "*)  pass "$1: ${line#R ok }" ;;
      "R bad "*) fail "$1: ${line#R bad }"; any=1 ;;
    esac
  done <<<"$out"
  grep -q '^R ' <<<"$out" || { fail "$1: case did not run"; any=1; }
  (( any )) && sed 's/^/      | /' <<<"$out" | grep -v '^      | R ' | tail -60
  return 0
}

# Shared checks after the current script ran on a hand-made wg-quick tunnel.
CHECK_WGQ='
  c=/etc/wireguard/${IF:-wg0}.conf
  [[ $(grep "^PostUp" $c | grep -c "lookup 52") == 1 ]] && echo "R ok one PostUp line with the rules" || { echo "R bad PostUp lines: $(grep -c "^PostUp" $c)"; grep -n "Up\|Down" $c; }
  [[ $(grep "^PreDown" $c | grep -c "lookup 52") == 1 ]] && echo "R ok one PreDown line with the rules" || echo "R bad PreDown lines: $(grep -c "^PreDown" $c)"
  [[ $(grep -c "100.64.0.0/10 lookup 52" $c) == 2 ]] && echo "R ok rule 5000 written once" || echo "R bad rule 5000 text appears $(grep -c "100.64.0.0/10 lookup 52" $c) times"
  for p in 4900 5000 5001 5002 5003; do n=$(count_rule $p); [[ $n == 1 ]] || echo "R bad rule $p active $n times"; done
  [[ $(rules | wc -l) == 5 ]] && echo "R ok rules 4900 5000 5001-5003 active once each" || { echo "R bad active rules:"; rules; }
  d=/etc/systemd/system/wg-quick@${IF:-wg0}.service.d
  grep -q "tailscaled" $d/mobile-resilience.conf && echo "R bad boot drop-in still waits for tailscaled" || echo "R ok boot drop-in has no tailscaled loop"
  [[ $(grep -c "ExecStartPost" $d/clock-fix.conf) == 3 ]] && echo "R ok clock-fix drop-in has 3 rules" || echo "R bad clock-fix.conf: $(cat $d/clock-fix.conf)"
  ls $d | grep -vxE "mobile-resilience.conf|clock-fix.conf|.*\.before-setup|override.conf" | grep -q . && echo "R bad extra files in drop-in dir: $(ls $d)" || echo "R ok no extra drop-ins"
  [[ -x /usr/local/sbin/asl3-clock-sync ]] && grep -qx asl3-clock-sync /var/lib/fake/enabled && echo "R ok clock helper installed and on" || echo "R bad clock helper missing"
  [[ $(grep -cx asl3-clock-sync /var/lib/fake/enabled) == 1 ]] || echo "R bad clock helper enabled twice"
  wg-quick strip $c >/dev/null 2>&1 && echo "R ok wg-quick accepts the config" || echo "R bad wg-quick strip failed"
  grep -q "PrivateKey = aGVs" $c && echo "R ok private key kept" || echo "R bad private key lost"
'

# =============================================================================
# (b) FRESH installs
# =============================================================================
out=$(run_case fresh-wg0 '
  fresh_net wg0; portal_conf wg0; public_dns; services tailscaled; enabled wg-quick@wg0
  orig=$(snapshot); cp /etc/wireguard/wg0.conf /var/lib/orig.conf
  bash "$CUR" -y >/var/lib/run1.log 2>&1; echo "R $([[ $? == 0 ]] && echo ok || echo bad) first run exit code"
  '"$CHECK_WGQ"'
  grep -q "^# \[asl3-44net-tailscale\] turned off .*DNS = 44.0.0.1" /etc/wireguard/wg0.conf && echo "R ok DNS line turned off" || echo "R bad DNS line not handled"
  cmp -s /etc/wireguard/wg0.conf.before-setup /var/lib/orig.conf && echo "R ok first-run backup is the untouched original" || echo "R bad .before-setup is not the original"
  [[ -f /var/lib/fake/immutable ]] && echo "R ok resolv.conf locked (public DNS)" || echo "R bad resolv.conf not locked"
  after1=$(snapshot); nbak=$(ls /etc/wireguard/*.bak.* | wc -l)
  sleep 1; bash "$CUR" -y >/var/lib/run2.log 2>&1
  grep -q "already up to date" /var/lib/run2.log && echo "R ok second run: config already up to date" || echo "R bad second run rewrote the config"
  [[ "$(snapshot)" == "$after1" ]] && echo "R ok second run changed nothing" || { echo "R bad second run changed files"; diff <(echo "$after1") <(snapshot) | head; }
  [[ $(ls /etc/wireguard/*.bak.* | wc -l) == $nbak ]] && echo "R ok second run made no new backup" || echo "R bad second run made another backup"
  '"$CHECK_WGQ"'
  bash "$CUR" --check >/var/lib/check.log 2>&1
  grep -q "FAIL" /var/lib/check.log && { echo "R bad --check FAIL after setup"; grep FAIL /var/lib/check.log; } || echo "R ok --check has no FAIL"
  bash "$CUR" --undo >/var/lib/undo.log 2>&1
  [[ "$(snapshot)" == "$orig" ]] && echo "R ok --undo puts every file back as it was" || { echo "R bad --undo left differences:"; diff <(echo "$orig") <(snapshot); }
  [[ -z "$(rules)" ]] && echo "R ok --undo removed the rules" || { echo "R bad rules left after undo"; rules; }
')
judge "fresh wg0" "$out"

out=$(run_case fresh-webpage '
  fresh_net wg44net; public_dns; services tailscaled NetworkManager
  mkdir -p /etc/NetworkManager/system-connections /etc/NetworkManager/conf.d
  orig=$(snapshot)
  bash "$CUR" -y >/var/lib/run1.log 2>&1; echo "R $([[ $? == 0 ]] && echo ok || echo bad) first run exit code"
  grep -q "44Net tunnel: wg44net (made by the AllStarLink web page" /var/lib/run1.log && echo "R ok found the web page tunnel" || { echo "R bad tunnel not found"; cat /var/lib/run1.log; }
  [[ -x /etc/NetworkManager/dispatcher.d/90-asl3-44net-tailscale ]] && echo "R ok rules helper installed" || echo "R bad rules helper missing"
  [[ $(rules | wc -l) == 5 ]] && echo "R ok rules active once each" || { echo "R bad rules:"; rules; }
  [[ -d /etc/wireguard ]] && echo "R bad made /etc/wireguard for a web page tunnel" || echo "R ok no wg-quick files made"
  after1=$(snapshot); bash "$CUR" -y >/var/lib/run2.log 2>&1
  [[ "$(snapshot)" == "$after1" && $(rules | wc -l) == 5 ]] && echo "R ok second run changed nothing" || { echo "R bad second run changed something"; diff <(echo "$after1") <(snapshot) | head; rules; }
  bash "$CUR" --undo >/var/lib/undo.log 2>&1
  [[ -z "$(rules)" ]] && echo "R ok --undo removed the rules" || echo "R bad rules left"
  ! [[ -e /etc/NetworkManager/dispatcher.d/90-asl3-44net-tailscale || -e /usr/local/sbin/asl3-clock-sync ]] && echo "R ok --undo removed the helpers" || echo "R bad helpers left"
')
judge "fresh web page tunnel" "$out"

out=$(run_case fresh-no-tunnel '
  public_dns; services tailscaled
  bash "$CUR" -y >/var/lib/run.log 2>&1; rc=$?
  [[ -f /etc/wireguard/wg0.conf ]] && grep -q YOUR_44NET_ /etc/wireguard/wg0.conf && echo "R ok no tunnel yet: blank template made, nothing else" || echo "R bad no template"
  [[ ! -e /usr/local/sbin/asl3-clock-sync && ! -e /etc/sysctl.d/90-asl3-disable-ipv6.conf ]] && echo "R ok stopped before changing anything else" || echo "R bad changed things with no tunnel"
  bash "$CUR" -y >/var/lib/run2.log 2>&1
  grep -q "placeholders" /var/lib/run2.log && echo "R ok second run stops on the blank template" || echo "R bad second run did not stop"
')
judge "fresh node, no 44Net yet" "$out"

# =============================================================================
# (a) UPGRADE: hand-built node (like the car node: never ran any setup script)
# =============================================================================
HANDMADE='
  fresh_net wg0; portal_conf wg0; services tailscaled firewalld; enabled wg-quick@wg0
  # resolv.conf managed by resolvconf (a link), as on the car node
  mkdir -p /var/lib/rc; printf "nameserver 1.1.1.1\n" > /var/lib/rc/resolv.conf; rm -f /etc/resolv.conf; ln -s /var/lib/rc/resolv.conf /etc/resolv.conf
  # BUBBA-style rule lines pasted by hand into wg0.conf
  sed -i "/^\[Interface\]/a PostUp = ip rule add fwmark 0x80000/0xff0000 lookup main priority 4900; ip rule add to 100.64.0.0/10 lookup 52 priority 5000\nPreDown = ip rule del fwmark 0x80000/0xff0000 lookup main priority 4900; ip rule del to 100.64.0.0/10 lookup 52 priority 5000" /etc/wireguard/wg0.conf
  # hand-pasted power-cut clock fix (no "written by" line)
  mkdir -p /etc/systemd/system/wg-quick@wg0.service.d
  printf "[Service]\nExecStartPost=-/usr/sbin/ip rule add ipproto udp dport 123 lookup main priority 5001\nExecStartPost=-/usr/sbin/ip rule add ipproto udp dport 53 lookup main priority 5002\nExecStartPost=-/usr/sbin/ip rule add ipproto tcp dport 53 lookup main priority 5003\nExecStopPost=-/usr/sbin/ip rule del priority 5001\nExecStopPost=-/usr/sbin/ip rule del priority 5002\nExecStopPost=-/usr/sbin/ip rule del priority 5003\n" > /etc/systemd/system/wg-quick@wg0.service.d/clock-fix.conf
  # hand-pasted cold-boot clock add-on (from the paste steps, no "written by" line)
  printf "#!/bin/sh\n# asl3-clock-sync: cold-boot clock fix (pasted by hand)\nexit 0\n" > /usr/local/sbin/asl3-clock-sync; chmod 755 /usr/local/sbin/asl3-clock-sync
  printf "# asl3-clock-sync: cold-boot clock fix (pasted by hand)\n[Service]\nExecStart=/bin/sh /usr/local/sbin/asl3-clock-sync\n[Install]\nWantedBy=multi-user.target\n" > /etc/systemd/system/asl3-clock-sync.service
  mkdir -p /etc/systemd/timesyncd.conf.d; printf "# asl3-clock-sync: extra time servers (pasted by hand)\n[Time]\nNTP=time.cloudflare.com\n" > /etc/systemd/timesyncd.conf.d/90-asl3-clock.conf
  enabled asl3-clock-sync
  # its own firewall zone for wg0; tailscale0 in no zone (falls to allstarlink)
  fw_bind wg0 44NetConnect; fw_svc 44NetConnect iax2; fw_svc 44NetConnect echolink; fw_svc 44NetConnect rtcm; touch /var/lib/fakefw/zone/allstarlink
  # rules already live, as on the running node
  ip rule add fwmark 0x80000/0xff0000 lookup main priority 4900; ip rule add to 100.64.0.0/10 lookup 52 priority 5000
  for p in "udp dport 123:5001" "udp dport 53:5002" "tcp dport 53:5003"; do ip rule add ipproto ${p%%:*} lookup main priority ${p##*:}; done
'
out=$(run_case handmade "$HANDMADE"'
  cp /etc/wireguard/wg0.conf /var/lib/orig.conf; orig=$(snapshot)
  bash "$CUR" -y >/var/lib/run1.log 2>&1; echo "R $([[ $? == 0 ]] && echo ok || echo bad) setup over the hand-built node exit code"
  '"$CHECK_WGQ"'
  [[ ! -s /var/lib/fakefw/changes ]] && echo "R ok firewall not touched (44NetConnect and tailscale0 as they were)" || { echo "R bad firewall changed:"; cat /var/lib/fakefw/changes; }
  [[ -L /etc/resolv.conf && ! -f /var/lib/fake/immutable ]] && echo "R ok managed resolv.conf left alone" || echo "R bad resolv.conf touched"
  after1=$(snapshot); bash "$CUR" -y >/var/lib/run2.log 2>&1
  [[ "$(snapshot)" == "$after1" ]] && echo "R ok second run changed nothing" || { echo "R bad second run changed files"; diff <(echo "$after1") <(snapshot) | head; }
  bash "$CUR" --undo >/var/lib/undo.log 2>&1
  cmp -s /etc/wireguard/wg0.conf /var/lib/orig.conf && echo "R ok --undo: wg0.conf back to the hand-made one" || echo "R bad --undo: wg0.conf differs"
  [[ -f /etc/systemd/system/wg-quick@wg0.service.d/clock-fix.conf ]] && ! grep -q setup-44net /etc/systemd/system/wg-quick@wg0.service.d/clock-fix.conf \
    && echo "R ok --undo: hand-pasted power-cut clock fix is back" || echo "R bad --undo removed the hand-pasted power-cut clock fix (node had it before)"
  [[ -f /usr/local/sbin/asl3-clock-sync ]] && grep -qx asl3-clock-sync /var/lib/fake/enabled \
    && echo "R ok --undo: hand-pasted cold-boot clock add-on is back and on" || echo "R bad --undo removed the hand-pasted cold-boot clock add-on (node had it before)"
  [[ "$(snapshot)" == "$orig" ]] && echo "R ok --undo: every file back as it was" || { echo "R bad --undo left differences:"; diff <(echo "$orig") <(snapshot); }
  [[ ! -s /var/lib/fakefw/changes ]] && echo "R ok --undo did not touch the firewall" || { echo "R bad --undo changed firewall:"; cat /var/lib/fakefw/changes; }
')
judge "hand-built node (like the car node)" "$out"

# A hand-made PostUp line that does more than the Tailscale rules (e.g. also an
# iptables line) must not lose the extra command.
out=$(run_case handmade-mixed '
  fresh_net wg0; portal_conf wg0; public_dns; services tailscaled; enabled wg-quick@wg0
  sed -i "/^\[Interface\]/a PostUp = iptables -I INPUT -i wg0 -p udp --dport 4569 -j ACCEPT; ip rule add to 100.64.0.0/10 lookup 52 priority 5000" /etc/wireguard/wg0.conf
  bash "$CUR" -y >/var/lib/run1.log 2>&1
  grep -q "^PostUp = iptables -I INPUT -i wg0 -p udp --dport 4569 -j ACCEPT$" /etc/wireguard/wg0.conf && echo "R ok other commands on a hand-made PostUp line are kept" || echo "R bad a hand-made PostUp line with other commands was dropped whole (iptables line lost)"
  bash "$CUR" -y >/var/lib/run2.log 2>&1
  [[ $(grep -c "iptables -I INPUT" /etc/wireguard/wg0.conf) == 1 ]] && grep -q "already up to date" /var/lib/run2.log && echo "R ok second run leaves it as is" || echo "R bad second run changed it"
  '"$CHECK_WGQ"'
')
judge "hand-built node, mixed PostUp line" "$out"

# =============================================================================
# (a) UPGRADE: every older version, then the current one
# =============================================================================
if (( ! HAVE_GIT )); then
  fail "older versions not found in git history (run from a git clone)"
else
  for v in bubba 1.0.0 1.0.2 1.0.3 1.2.0 1.2.1 2.0.0 2.1.0; do
    out=$(run_case "up-$v" '
      fresh_net wg0; portal_conf wg0; public_dns; services tailscaled firewalld; enabled wg-quick@wg0
      mkdir -p /var/lib/fakefw/zone; touch /var/lib/fakefw/zone/allstarlink
      cp /etc/wireguard/wg0.conf /var/lib/orig.conf; orig=$(snapshot)
      yes y | bash "$OLDDIR/'"$v"'.sh" -y >/var/lib/old.log 2>&1 || yes y | bash "$OLDDIR/'"$v"'.sh" >/var/lib/old.log 2>&1
      grep -q "100.64.0.0/10" /etc/wireguard/wg0.conf && echo "R ok old version '"$v"' set the node up" || { echo "R bad old version did not run"; tail /var/lib/old.log; }
      : > /var/lib/fakefw/changes.before; cp /var/lib/fakefw/changes /var/lib/fakefw/changes.before 2>/dev/null
      ts_before=$(cat /var/lib/fakefw/if/tailscale0 2>/dev/null || echo none)
      bash "$CUR" -y >/var/lib/run1.log 2>&1; echo "R $([[ $? == 0 ]] && echo ok || echo bad) upgrade run exit code"
      '"$CHECK_WGQ"'
      cmp -s /var/lib/fakefw/changes /var/lib/fakefw/changes.before 2>/dev/null || [[ ! -s /var/lib/fakefw/changes ]] \
        && echo "R ok upgrade did not touch the firewall (tailscale0 stays in: $ts_before)" || { echo "R bad upgrade changed firewall"; diff /var/lib/fakefw/changes.before /var/lib/fakefw/changes; }
      after1=$(snapshot); bash "$CUR" -y >/var/lib/run2.log 2>&1
      [[ "$(snapshot)" == "$after1" ]] && echo "R ok second run changed nothing" || { echo "R bad second run changed files"; diff <(echo "$after1") <(snapshot) | head; }
      bash "$CUR" --check >/var/lib/check.log 2>&1
      grep -q "FAIL" /var/lib/check.log && { echo "R bad --check FAIL after upgrade"; grep FAIL /var/lib/check.log; } || echo "R ok --check has no FAIL"
      bash "$CUR" --undo >/var/lib/undo.log 2>&1
      if [[ '"$v"' == bubba ]]; then
        # BUBBA's original kept no first-run copy: undo goes back to the node as BUBBA's script left it.
        grep -q "lookup 52 priority 5000" /etc/wireguard/wg0.conf && echo "R ok --undo: back to the BUBBA-script wg0.conf" || echo "R bad --undo: wg0.conf not restored"
      else
        cmp -s /etc/wireguard/wg0.conf /var/lib/orig.conf && echo "R ok --undo: wg0.conf back to before the first run" || { echo "R bad --undo: wg0.conf differs from the original"; diff /var/lib/orig.conf /etc/wireguard/wg0.conf; }
        ts_after=$(cat /var/lib/fakefw/if/tailscale0 2>/dev/null || echo none)
        [[ "$ts_after" != tailnet ]] && echo "R ok --undo: tailscale0 out of the old tailnet zone ($ts_after)" || echo "R bad --undo left tailscale0 in tailnet"
        [[ -z "$(rules)" ]] && echo "R ok --undo removed the rules" || { echo "R bad rules left after undo"; rules; }
        for f in /usr/local/sbin/asl3-clock-sync /etc/sysctl.d/90-asl3-disable-ipv6.conf /etc/systemd/system/wg-quick@wg0.service.d/clock-fix.conf; do
          [[ -e $f ]] && echo "R bad --undo left $f"; done
        echo "R ok --undo removed the script files"
      fi
    ')
    judge "upgrade from $v" "$out"
  done
  out=$(run_case up-nm-2.0.0 '
    fresh_net wg44net; public_dns; services tailscaled NetworkManager
    mkdir -p /etc/NetworkManager/system-connections /etc/NetworkManager/conf.d
    bash "$OLDDIR/2.0.0.sh" -y >/var/lib/old.log 2>&1
    grep -q "setup-44net-tailscale.sh 2.0.0" /etc/NetworkManager/dispatcher.d/90-asl3-44net-tailscale && echo "R ok 2.0.0 installed its rules helper" || echo "R bad 2.0.0 did not run"
    bash "$CUR" -y >/var/lib/run1.log 2>&1
    v=$(bash "$CUR" --version)
    grep -q "setup-44net-tailscale.sh $v" /etc/NetworkManager/dispatcher.d/90-asl3-44net-tailscale && echo "R ok helper now says $v" || echo "R bad helper not updated"
    [[ $(rules | wc -l) == 5 ]] && echo "R ok rules active once each" || { echo "R bad rules:"; rules; }
    [[ -x /usr/local/sbin/asl3-clock-sync ]] && echo "R ok clock helper added on upgrade" || echo "R bad clock helper missing"
  ')
  judge "upgrade web page tunnel from 2.0.0" "$out"
fi

echo
echo "setup upgrade/fresh tests: ${PASS} passed, ${FAIL} failed"
(( FAIL == 0 ))
