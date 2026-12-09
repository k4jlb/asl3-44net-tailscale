#!/usr/bin/env bash
# Tests for the cold-boot clock helper (asl3-clock-sync) that setup-44net-tailscale.sh
# writes. Runs on any Linux box, no root needed. The helper is taken out of the setup
# script and run with stand-ins for systemctl, timedatectl, ip and sleep: a fake clock
# and a fake network. Nothing real is looked at or changed.
set -uo pipefail
HERE=$(cd "$(dirname "$0")" && pwd)
SETUP="$HERE/../setup-44net-tailscale.sh"
T=$(mktemp -d); trap 'rm -rf "$T"' EXIT
PASS=0; FAIL=0
pass() { echo "PASS  $*"; PASS=$((PASS+1)); }
fail() { echo "FAIL  $*"; FAIL=$((FAIL+1)); }

# The helper, exactly as the setup script writes it.
sed -n "/cat > \"\$CLOCK_SYNC_BIN\" << 'EOF'/,/^EOF/p" "$SETUP" | sed '1d;$d' > "$T/helper"
[[ -s "$T/helper" ]] && pass "helper found in setup script" || fail "helper found in setup script"
sh -n "$T/helper" && pass "helper is valid sh" || fail "helper is valid sh"

# Stand-ins. Time moves only when the helper sleeps (one tick per sleep).
# NET_AT: tick the network comes up.  SYNC_AFTER: restarts needed before the clock syncs.
# TSD_ON=0: systemd-timesyncd not in use.
mkdir -p "$T/bin"
cat > "$T/bin/systemctl" <<'S'
#!/bin/sh
if [ "$1" = is-enabled ]; then [ "${TSD_ON:-1}" = 1 ]; exit; fi
n=$(cat "$ST/restarts"); echo $((n+1)) > "$ST/restarts"; echo "$(cat "$ST/tick")" >> "$ST/restart-ticks"
S
cat > "$T/bin/timedatectl" <<'S'
#!/bin/sh
[ "$(cat "$ST/restarts")" -ge "${SYNC_AFTER:-99999}" ] && echo yes || echo no
S
cat > "$T/bin/ip" <<'S'
#!/bin/sh
[ "$(cat "$ST/tick")" -ge "${NET_AT:-0}" ] && echo "default via 172.20.10.1 dev wlan0"
exit 0
S
cat > "$T/bin/sleep" <<'S'
#!/bin/sh
echo $(( $(cat "$ST/tick") + 1 )) > "$ST/tick"
S
chmod +x "$T/bin"/*
run() {   # VAR=value ... ; sets OUT, TICKS, RESTARTS
  export ST="$T/st.$RANDOM"; mkdir -p "$ST"; echo 0 > "$ST/tick"; echo 0 > "$ST/restarts"; : > "$ST/restart-ticks"
  OUT=$(env "$@" PATH="$T/bin:$PATH" sh "$T/helper" 2>&1)
  TICKS=$(cat "$ST/tick"); RESTARTS=$(cat "$ST/restarts")
}

run SYNC_AFTER=0
[[ "$RESTARTS" == 0 && "$TICKS" == 0 && "$OUT" == *"clock synchronized"* ]] && pass "already synchronized: does nothing, stops at once" || fail "already synchronized ($RESTARTS restarts, $TICKS ticks)"

run SYNC_AFTER=1 NET_AT=6
[[ "$RESTARTS" == 1 && "$(head -1 "$ST/restart-ticks")" == 7 && "$OUT" == *"network just came up"* ]] && pass "hotspot comes up late: asks again 5 s after the network appears" || fail "late network ($RESTARTS restarts at $(tr '\n' ' ' <"$ST/restart-ticks"))"

run SYNC_AFTER=3 NET_AT=0
[[ "$RESTARTS" == 3 && "$OUT" == *"still waiting"* && "$OUT" == *"clock synchronized"* ]] && pass "server slow to answer: keeps asking until synchronized, then stops" || fail "slow server ($RESTARTS restarts)"

run NET_AT=999999
[[ "$RESTARTS" == 0 && "$TICKS" == 720 && "$OUT" == *"after 2 hours"* ]] && pass "no network at all: never restarts, gives up after 2 hours" || fail "no network ($RESTARTS restarts, $TICKS ticks)"

run NET_AT=0
[[ "$RESTARTS" -le 40 && "$TICKS" -ge 720 ]] && pass "never syncs: at most every minute, then every 5 minutes ($RESTARTS restarts in 2 hours)" || fail "never syncs: $RESTARTS restarts"

run TSD_ON=0 NET_AT=0
[[ "$RESTARTS" == 0 && "$TICKS" == 0 && "$OUT" == *"not in use"* ]] && pass "another time program in use: does nothing" || fail "timesyncd off ($RESTARTS restarts)"

# The setup script's --undo removes only files that carry the helper's name.
grep -q 'grep -q .asl3-clock-sync. "\$f"' "$SETUP" && pass "--undo removes only its own clock files" || fail "--undo check"
grep -q '^NTP=time.cloudflare.com' "$SETUP" && ! grep -q '^NTP=$' "$SETUP" && pass "extra time servers are added, existing ones kept (no empty NTP= reset)" || fail "NTP line"

echo; echo "$PASS passed, $FAIL failed"
(( FAIL == 0 ))
