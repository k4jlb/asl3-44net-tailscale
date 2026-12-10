#!/usr/bin/env bash
# shellcheck disable=SC2015  # pass/fail one-liners: pass never fails
# Tests for the optional firewall offer at the end of setup-44net-tailscale.sh
# (offer_firewall). Run on any Linux box (NOT on a node):
#   bash tests/test-firewall-offer.sh
# Only the offer's own functions are taken out of the script and run, with a
# stand-in curl and a stand-in firewall script, in a temporary folder.
# Nothing real is downloaded, and no firewall is touched. Needs: script (util-linux).
set -uo pipefail
HERE=$(cd "$(dirname "$0")" && pwd)
SETUP="$HERE/../setup-44net-tailscale.sh"
command -v script >/dev/null || { echo "needs 'script' (util-linux)"; exit 2; }
T=$(mktemp -d); trap 'rm -rf "$T"' EXIT
PASS=0; FAIL=0
pass() { echo "PASS  $*"; PASS=$((PASS+1)); }
fail() { echo "FAIL  $*"; FAIL=$((FAIL+1)); }

# --- the offer, taken out of the script -------------------------------------
# From the FW_URL line to the end of offer_firewall(), with the state file
# pointed into the test folder.
sed -n '/^FW_URL=/,/^}$/p;/^offer_firewall()/,/^}$/p' "$SETUP" > "$T/offer.sh"
# the first range also catches firewall_oneliner; make sure both functions are there
grep -q '^offer_firewall()' "$T/offer.sh" || { echo "could not find offer_firewall in the script"; exit 2; }
sed -i "s#/var/lib/asl3-44net-firewall/undo-commands#$T/state/undo-commands#" "$T/offer.sh"

# --- stand-ins ----------------------------------------------------------------
B="$T/bin"; mkdir -p "$B"
cat >"$B/curl" <<'S'
#!/usr/bin/env bash
# fake curl: logs its call; F_CURL_FAIL=1 makes it fail; writes a fake firewall script for -o
echo "curl $*" >> "$T_LOG"
[[ "${F_CURL_FAIL:-0}" == 1 ]] && exit 22
out=""; while (( $# )); do [[ "$1" == -o ]] && { out="$2"; shift; }; shift; done
[[ -n "$out" ]] && printf '#!/usr/bin/env bash\necho "FAKE FIREWALL SCRIPT RAN"\nexit %s\n' "${F_FW_RC:-0}" > "$out"
exit 0
S
chmod +x "$B/curl"

cat >"$T/run.sh" <<S
#!/usr/bin/env bash
set -euo pipefail
say() { echo "\$*"; }
have() { command -v "\$1" >/dev/null 2>&1; }
source "$T/offer.sh"
cd "$T/home"
offer_firewall "\${1:-0}"
echo "OFFER-RETURNED rc=\$?"
S
# The offer saves the download next to the running script (\$0), like the
# setup script in your home folder, so the runner is put in the fake home folder.
reset() { rm -rf "${T:?}/home" "${T:?}/state" "${T:?}/log"; mkdir -p "$T/home" "$T/state"; : > "$T/log"; cp "$T/run.sh" "$T/home/run.sh"; }
# run_offer TTY ANSWER ASSUME_YES  -> output in $T/out
run_offer() {
  local tty="$1" answer="$2" ay="$3"
  export PATH="$B:$PATH" T_LOG="$T/log"
  if [[ "$tty" == 1 ]]; then
    printf '%s\n' "$answer" | script -qec "bash '$T/home/run.sh' '$ay'" /dev/null > "$T/out" 2>&1
  else
    printf '%s\n' "$answer" | bash "$T/home/run.sh" "$ay" > "$T/out" 2>&1
  fi
  sed -i 's/\x1b\[[0-9;]*m//g; s/\r//g' "$T/out"
}
has()    { grep -qF -- "$2" "$T/out" && pass "$1" || { fail "$1 (missing: $2)"; sed 's/^/      | /' "$T/out"; }; }
hasnot() { grep -qF -- "$2" "$T/out" && { fail "$1 (should not show: $2)"; sed 's/^/      | /' "$T/out"; } || pass "$1"; }
nocurl() { [[ ! -s "$T/log" ]] && pass "$1" || fail "$1 (curl was called)"; }

ONE='cd ~ && curl -fLO https://raw.githubusercontent.com/k4jlb/asl3-44net-tailscale/main/firewall-44net.sh && sha256sum firewall-44net.sh && sudo bash firewall-44net.sh --dry-run'
Q='Also set up the optional firewall for your 44Net address now? (y/N)'

# 1. piped (not a keyboard): no question, prints the README step 4 line
reset; run_offer 0 y 0
hasnot "piped: no question"            "$Q"
has    "piped: prints the one line"    "$ONE"
hasnot "piped: firewall not run"       "FAKE FIREWALL SCRIPT RAN"
nocurl "piped: nothing downloaded"

# 2. -y: no question
reset; run_offer 1 y 1
hasnot "-y: no question"               "$Q"
has    "-y: prints the one line"       "$ONE"
nocurl "-y: nothing downloaded"

# 3. keyboard, Enter (default No)
reset; run_offer 1 "" 0
has    "Enter: asks the question"      "$Q"
has    "Enter: says no changes"        "OK, no firewall changes."
has    "Enter: prints the one line"    "$ONE"
hasnot "Enter: firewall not run"       "FAKE FIREWALL SCRIPT RAN"
nocurl "Enter: nothing downloaded"

# 4. keyboard, n
reset; run_offer 1 n 0
hasnot "n: firewall not run"           "FAKE FIREWALL SCRIPT RAN"
nocurl "n: nothing downloaded"

# 5. keyboard, y: downloads the separate script, shows its fingerprint, runs it
reset; run_offer 1 y 0
has    "y: asks the question"          "$Q"
grep -qF "raw.githubusercontent.com/k4jlb/asl3-44net-tailscale/main/firewall-44net.sh" "$T/log" \
  && pass "y: downloads firewall-44net.sh from GitHub" || fail "y: download URL"
[[ -f "$T/home/firewall-44net.sh" ]] && pass "y: saved next to the setup script" || fail "y: file not saved"
[[ ! -e "$T/home/firewall-44net.sh.part" ]] && pass "y: no half file left" || fail "y: .part left"
fp=$(sha256sum "$T/home/firewall-44net.sh" | awk '{print $1}')
has    "y: shows the fingerprint"      "$fp"
has    "y: says how it will ask"       "y = do them all, s = step by step, Enter = stop and change nothing."
has    "y: runs the firewall script"   "FAKE FIREWALL SCRIPT RAN"
has    "y: setup still finishes"       "OFFER-RETURNED rc=0"

# 6. y, but the firewall script stops with an error: setup is still fine
reset; F_FW_RC=3 run_offer 1 y 0
has    "firewall stops: says so"       "The firewall script stopped (see above)."
has    "firewall stops: setup finishes" "OFFER-RETURNED rc=0"
unset F_FW_RC

# 7. y, but no internet
reset; F_CURL_FAIL=1 run_offer 1 y 0
has    "no internet: says so"          "Could not download it (no internet?). Nothing changed."
has    "no internet: prints the line"  "$ONE"
hasnot "no internet: nothing run"      "FAKE FIREWALL SCRIPT RAN"
[[ ! -e "$T/home/firewall-44net.sh" && ! -e "$T/home/firewall-44net.sh.part" ]] && pass "no internet: no file left" || fail "no internet: file left"
has    "no internet: setup finishes"   "OFFER-RETURNED rc=0"
unset F_CURL_FAIL

# 8. the firewall script was already run on this node: no question, points to --check
reset; echo "x" > "$T/state/undo-commands"; run_offer 1 y 0
hasnot "already done: no question"     "$Q"
has    "already done: points to check" "sudo bash firewall-44net.sh --check"
nocurl "already done: nothing downloaded"

# 9. only the setup run offers it: never --check, --undo or --version
calls=$(grep -n 'offer_firewall "' "$SETUP" | grep -v '^.*offer_firewall()' )
[[ $(printf '%s\n' "$calls" | grep -c .) == 1 ]] && pass "offer is called in one place only" || fail "offer called in more than one place: $calls"
line=$(printf '%s\n' "$calls" | cut -d: -f1)
start=$(grep -n '^do_setup()' "$SETUP" | cut -d: -f1)
end=$(awk -v s="$start" 'NR>s && /^}$/ {print NR; exit}' "$SETUP")
(( line > start && line < end )) && pass "offer is only inside the setup run (not --check/--undo)" || fail "offer outside do_setup"

echo
echo "firewall offer tests: $PASS passed, $FAIL failed"
(( FAIL == 0 ))
