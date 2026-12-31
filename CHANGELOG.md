# Changelog

Newest first. After you download, `sha256sum setup-44net-tailscale.sh` should match
the fingerprint in README.md.

## 2026-12-31 (2.3.2: stopping the tunnel removes only our own clock rules)
- **setup-44net-tailscale.sh 2.3.2:** when the tunnel's service stops, the systemd drop-in
  (`clock-fix.conf`) now names the whole rule when it deletes rules 5001-5003. Before, it named
  only the number, so it could delete another program's rule with the same number. On a node with no
  such program the result is the same as before.
- Known limit: if another program does keep rules at 5001 or lower, Tailscale can end up in the
  44Net tunnel after the tunnel restarts. It was already so when those rules were there at boot;
  now it is also so after `systemctl restart`, because their rules are no longer deleted.
- Already set up? Running the script again replaces the old lines.
- Tunnels made on the web page, `--undo` and the tunnel's `.conf` lines already named the whole rule.
- Tests: another program's rules at 5001-5003 survive a stop, also on a node updated from 2.3.1.

## 2026-12-25 (check-node.sh copy updated to 1.8.0)
- `check-node.sh` here is now a copy of 1.8.0 from its own page, k4jlb/asl3-check-node (fixes from
  a code review; still looks only). The setup and firewall scripts are unchanged.

## 2026-12-25 (2.3.1: safer undo and restarts; firewall-44net.sh 1.2.1)
Found in a code review. Everyday running and rebooting were not affected.
- **setup-44net-tailscale.sh 2.3.1:**
  - `--undo` no longer brings back an old tunnel. If the address, keys or server in the
    tunnel's `.conf` were changed after the first setup, it only takes this script's lines out
    (backup made first) and leaves the rest as it is now. Before, it put the first-run copy back
    over it, with no backup.
  - `--undo` leaves the live routing rules until the reboot while the tunnel is up. Before, it
    could cut the Tailscale login it was typed in. It also warns that Tailscale may not work
    after the reboot.
  - `wg-quick down` and `wg-quick up` by hand no longer send Tailscale into the tunnel: the
    tunnel's `PreDown` line now also clears the clock rules (5001-5003). Left behind, they made
    wg-quick put its own rules ahead of rule 5000.
  - A tunnel file saved with Windows line endings is named as such, with the fix.
  - Setup and `--check` warn when a second 44Net tunnel is also set to start at boot.
  - `--check` accepts AllStar's own port when it is not 4569.
- **firewall-44net.sh 1.2.1:** with AllStar not on 4569, or VOTER not on 1667, it now opens the
  port really in use (before, it opened the normal one). With your own nftables rules, it says
  that they still count and can block AllStar.
- `check-node.sh` here is now a copy of 1.7.0 from its own page, k4jlb/asl3-check-node.
- Help pages: undo by hand checks for an old tunnel first; your own `PostUp` commands are kept.
- Tests: updating a working node from 2.0.0 - 2.3.0 with real routes, undo after a tunnel change,
  restarts by hand, other ports.

## 2026-12-10 (2.3.0: offers the optional firewall at the end)
- **setup-44net-tailscale.sh 2.3.0:** at the very end of a setup run it asks one question, in
  green: "Also set up the optional firewall for your 44Net address now? (y/N)".
  - **Enter / n (default):** nothing more happens; it prints the README step 4 one-liner.
  - **y:** it downloads the separate `firewall-44net.sh` next to the setup script, shows its
    fingerprint, and runs it. The firewall script shows its list and asks before any change.
    If it stops or the download fails, the setup is still done.
  - Not asked with `-y`, when the input is not a keyboard, or when the firewall script was
    already run on this node (then it points to `firewall-44net.sh --check`).
  - Never asked on `--check`, `--undo` or `--version`.
  - The setup script itself still never changes the firewall.
  Tests: new tests/test-firewall-offer.sh (34/34); upgrade/fresh tests 196/196.
- `firewall-44net.sh` and `check-node.sh` unchanged.

## 2026-12-10 (firewall-44net.sh 1.2.0: one question instead of many; README: install Tailscale)
- **firewall-44net.sh 1.2.0: far fewer questions.** Feedback from a real run, where it took
  about ten "y" answers:
  - It finds your firewall by itself and shows it in green: "This is your firewall:
    firewalld. Continue with this one? (Enter = yes)". The number list only shows if you
    answer n. With no firewall running, Enter changes nothing.
  - It works out every change first, shows them as one numbered list in plain words, and asks
    ONCE: y = do them all, s = step by step (the old way), Enter = stop, change nothing.
  - EchoLink and VOTER: no question when what is open now already matches what the node
    uses; otherwise one question where Enter keeps it as it is now.
  - OK green, NOTE/WARN yellow, STOPPED red on a terminal (as in Check Node).
  - Dry run, backup before the first change, --undo and all safety stops work as before.
    Tests 120/120 (real firewalld, ufw, nftables, iptables in a sandbox).
- **README step 2:** how to install Tailscale (official installer), turn it on at boot and log
  in, one command per box, with plain notes (no exit node, no accept-routes).
- `setup-44net-tailscale.sh` and `check-node.sh` unchanged.

## 2026-12-10 (2.2.0: safe over older versions and hand-built nodes; Check Node 1.4.0)
Tested in a sandbox on a fake node set up by every older version (BUBBA's original, 1.0.0,
1.0.2, 1.0.3, 1.2.0, 1.2.1, 2.0.0, 2.1.0), on a node set up by hand (like a car node: its own
wg0 rules, its own firewall zone, a pasted clock fix), and on brand-new installs. Each run
twice (nothing added twice) and then `--undo`. Two gaps found and fixed:
- **setup-44net-tailscale.sh 2.2.0:** a file of your own that the script replaces (a
  hand-pasted `clock-fix.conf` or cold-boot clock add-on, for example) is now copied first to
  `/var/lib/asl3-44net-tailscale/saved/`, and `--undo` puts it back (before, `--undo` deleted
  it). A hand-made `PostUp` line that also does other things (an `iptables` command, say) now
  keeps those other commands; only the Tailscale and clock rule commands are taken out
  (before, the whole line went). The script now saves its version number in
  `/var/lib/asl3-44net-tailscale/version`. No firewall changes, as before.
- **check-node.sh 1.4.0:** the red NEWER VERSION line for the setup script now shows only
  when the setup script really set this node up. A node set up by hand, with a downloaded
  copy of the script in the home folder (for example to run `--check`), no longer gets a red
  line saying it "has" an old version. Wording is now "this node was set up with ...".
  The Clock section now also reads the cold-boot helper's record for this start-up and says
  how many seconds after the network came up the clock was set (what
  `journalctl -b -u asl3-clock-sync --no-pager` shows), or that it is still waiting. Only
  information (OK or NOTE). In the first 3 minutes after start-up an unset clock is a NOTE,
  not a PROBLEM, while the helper is still getting the time.
- New test: `tests/test-setup-upgrade.sh`.
- `firewall-44net.sh` unchanged.

## 2026-12-09 (2.1.0: clock set right after a cold boot; Check Node 1.3.0)
Found on a real car node (Raspberry Pi 5, no clock battery, phone hotspot): after a cold
boot the clock stayed 14 hours behind for over 12 minutes. The clock program
(systemd-timesyncd) asked for the time once, before the hotspot was ready, got no answer and
waited about 17 minutes to try again. With the wrong time, NodeRemote said the node was
unreachable. The power-cut clock fix (rules 5001-5003) was in place and working; it lets the
time request out, but nothing made the clock program ask again.
- **setup-44net-tailscale.sh 2.1.0:** adds a cold-boot clock helper for every kind of 44Net
  tunnel: `/usr/local/sbin/asl3-clock-sync`, started at boot by `asl3-clock-sync.service`. It
  asks the clock program to try again as soon as the network is up, then every minute, until
  the clock is synchronized, and then stops (gives up after 2 hours). It never sets the clock
  itself. Also adds backup time servers (`/etc/systemd/timesyncd.conf.d/90-asl3-clock.conf`),
  which are added to yours, not in place of them. `--check` has a new section 8 (Clock);
  `--undo` removes all three files.
- **check-node.sh 1.3.0:** new section 8, Clock: OK when synchronized; PROBLEM when not, with
  `sudo systemctl restart systemd-timesyncd` to cut and paste (changes no files). NOTE when a
  44Net node does not have the helper yet. Still looks only.
- `firewall-44net.sh` unchanged.

## 2026-12-08 (Check Node 1.2.0: red "newer version" line)
Only `check-node.sh` changed; it still looks only and changes nothing. `setup-44net-tailscale.sh`
(still 2.0.0) and `firewall-44net.sh` are unchanged.
- **Red NEWER VERSION line at the top** when GitHub has a newer Check Node, or a newer setup
  script than the one on this node (a saved `setup-44net-tailscale.sh` in your home folder or
  /root, or the helper it wrote for web-page tunnels). A reminder line is added to the summary.
  It is never counted as a PROBLEM.
- How it checks: reads the `VERSION` file and the first lines of `check-node.sh` on GitHub,
  both at once, at most 5 seconds. Downloads nothing else, saves nothing, sends nothing about
  your node. If GitHub cannot be reached it says nothing. `NO_UPDATE_CHECK=1` skips it.
- Tests: `tests/test-check-node.sh` now 44 checks.

## 2026-12-08 (Check Node 1.1.0: clearer list of listening programs)
Only `check-node.sh` changed; it still looks only and changes nothing. `setup-44net-tailscale.sh`
and `firewall-44net.sh` are unchanged.
- **Listening programs list in plain words.** Each line now says what the program is, for
  example "Allmon3 web page" (16080), "Allmon3 live status feed for one node" (16700, 16701, ...),
  "mDNS, announces this node's name on your local network" (5353). The port is no longer
  repeated as its own label (before: `16080/tcp (allmon3): 16080/tcp`).
- **Random UDP ports** (32768 and up, for example from avahi-daemon) are put together on one
  line per program and marked "random ports, normal".
- **Sorted:** SSH, Node Control (5038), Cockpit and web pages first, then other programs,
  random ports last. Programs this check does not know say "not known to this check".
- Wording: "AllStar node number on this computer" (no more "number(s)"), the summary says NOTE
  is "information only, nothing to fix", and "can not" is now "cannot".
- Tests: `tests/test-check-node.sh` now 34 checks, including a list like the one seen on a real node.

## 2026-12-08 (README: Check Node section made simpler)
No script changed. The "CHECK Node" section now starts with one "One-line cut and paste
only" box; what it checks and the fingerprint are folded under "More (optional)"; the
remove box is last, marked DO NOT RUN NOW.

## 2026-12-08 (new optional Check Node script, check-node.sh 1.0.0)
The main script `setup-44net-tailscale.sh` is **unchanged** (still 2.0.0, same fingerprint),
and so is `firewall-44net.sh`.
- **New, separate and optional:** `check-node.sh`. **Looks only, changes nothing.** Tells
  anyone whether their node is healthy: AllStar running and registered, 44Net tunnel up and
  talking, Tailscale up and logged in, the 44Net + Tailscale routing rules and clock fix,
  firewall on the public 44Net address, IPv6, DNS. Plain OK / NOTE / PROBLEM lines, each
  PROBLEM with a hint, and a summary at the end. Last line, only when every check is OK (green):
  "AllStar, 44Net and Tailscale check out: 44Net and Tailscale are working together with no
  problems." Otherwise (red) how many problems were found.
- In color on a terminal: OK green, NOTE yellow, PROBLEM red, with a FIX line under each
  PROBLEM in plain words. No color when saved to a file or with NO_COLOR=1.
- Never fixes anything itself. Only for simple things (start AllStar, start the tunnel, start
  Tailscale or log in) it shows one command to cut and paste; those change no files. Firewall
  and setup problems are reported only, pointing to README step 3 or 4 (both show their
  changes first, back up, and can be undone).
- Firewall section (report only) names every door open on the public 44Net address (SSH,
  Cockpit, Node Control 5038, web pages, mDNS, ...) and what it is, for firewalld and ufw; catches a zone
  or ufw that lets everything in; lists programs listening for outside connections; says
  plainly when there is no firewall.
- Works on nodes with 44Net + Tailscale, Tailscale only, or 44Net only: what you do not use
  is skipped, not counted as a problem. Finds the tunnel by itself (`wg0`, `44net`,
  `wg44net`); `--interface NAME` to pick it.
- Says to wait at least 3 minutes after start-up; if the node started less than 3 minutes
  ago it says how many seconds to wait.
- README: new section "CHECK Node for 44Net-Tailscale" (step 5 in the install table) with a
  one-line download-and-run command. Tests: `tests/test-check-node.sh`.

## 2026-12-07 (new optional firewall script, firewall-44net.sh 1.0.0)
The main script `setup-44net-tailscale.sh` is **unchanged** (still 2.0.0, same fingerprint).
- **New, separate and optional:** `firewall-44net.sh`. Closes the public 44Net address except
  AllStar (and EchoLink or VOTER if you use them). Works with firewalld, ufw, nftables or
  iptables; you type which one you use. Only the 44Net tunnel is touched: SSH, Tailscale,
  Wi-Fi, hotspot and home network stay as they are.
- Safety: dry run, asks before each change, backs up first, only adds, never turns a firewall
  on, stops if you are connected over the 44Net address, `--undo` takes back only what it added.
- README laid out in install order, with each step marked required or optional; the firewall
  script is step 4 (optional, last). Remove and backup for both scripts listed on the page and
  in ROLLBACK.md.

## 2026-12-07 (version 2.0.0)
- **Works with both kinds of 44Net tunnel, and finds yours by itself.** The older hand-made
  tunnel (`wg0`, or another name such as `44net`, in `/etc/wireguard/`) and the tunnel made
  by the AllStarLink web page's 44Net Connect page (`wg44net`, run by NetworkManager). Names
  checked against the web page's own source code (AllStarLink `asl-web-ui` 1.2).
- **Web page tunnel:** its settings are not touched. A small helper file
  (`/etc/NetworkManager/dispatcher.d/90-asl3-44net-tailscale`) adds the same routing rules
  and clock fix each time the tunnel comes up and removes them when it goes down.
- **More than one tunnel:** the script uses the one that is running. If it cannot tell, it
  stops and changes nothing. New option `--interface NAME` to pick it yourself.
- **The firewall is no longer changed.** Before, the script could move `tailscale0` and the
  tunnel into firewall zones. Now it leaves every firewall alone (firewalld, ufw or any
  other), says plainly that the public 44Net address should have a firewall, and `--check`
  shows what is open there. Optional examples: `docs/FIREWALL.md`. `--undo` still puts back
  what older versions did to `tailscale0`.
- `--undo` finds everything it set up by itself, whatever the tunnel is called.
- A hand-made `wg0` node gets exactly the same files and rules as with 1.2.1.

## 2026-12-06 (version 1.2.1)
Fixes to `--check` only. Setting up and undo are unchanged.
- **AllStar registration check fixed.** It used `rpt show registrations`, which does not
  exist on a normal ASL3 node ("No such command"). It now uses `iax2 show registry`, the
  ASL3 command, and also reads `rpt show registrations` on nodes that have it. The line
  says **OK** when the node is Registered and **WARN** if not (before, a failure was never
  reported).
- **New NOTE lines (information only).** If `tailscale0` is in a different firewall zone
  than `tailnet` (for example you kept it in `allstarlink` on purpose), the check now says
  NOTE instead of WARN: nothing to change. Same when `/etc/resolv.conf` is managed by
  resolvconf or systemd-resolved: that is fine as long as the DNS line says OK.

## 2026-12-06 (version 1.2.0)
Fixes from an outside code review.
- **Tailscale's own routing rule is no longer deleted.** The 44Net start/stop lines removed
  every "fwmark 0x80000 lookup main" rule, including Tailscale's own one at priority 5210.
  Tailscale puts it back by itself within about a second, but it should never be touched.
  Every delete now names its priority (4900, 5000, 5001 to 5003), so only this script's own
  rules are removed.
- **DNS is only locked when it is safe.** `/etc/resolv.conf` is locked only if every
  nameserver is a public one (1.1.1.1, 8.8.8.8, 9.9.9.9 and the like). A home router address
  (such as 192.168.1.1) is not locked in any more, because it does not exist on a phone
  hotspot. The script says why and what to do.
- Tailscale firewall zone: if firewalld has no `iax2` service, port 4569/udp is opened
  instead (the 44Net zone already did this).
- `--check` now matches each rule by its priority, so Tailscale's own 5210 rule can no
  longer make a missing 4900 rule look OK.
- `--undo` puts `tailscale0` back in the firewall zone it was in before (the script now
  remembers it), instead of always `allstarlink`.
- Docs: Tailscale install line uses `https://`; Fail2Ban check and `backend = systemd`
  tip; clearer wording on what is open on 44Net, the fingerprint, and your own
  `PostUp` lines in `wg0.conf`.

## 2026-12-06 (version 1.1.0)
- No longer BETA. The settings the script makes were tested by hand on one real node (a
  Raspberry Pi 5 running ASL3, used as a car node on an iPhone hotspot), including a cold boot
  after a full power-off. The "back up first" advice stays. No change to what the script does.

## 2026-12-06 (version 1.0.3)
- `--undo` now only removes files this script wrote. A hand-made file with the same name
  (for example a `clock-fix.conf` or IPv6 setting made by hand before the script) is left in place.
- The clock-fix file now has a "Written by" line, and the list shown before you answer y/N
  mentions the clock fix.
- `--check`: fixed the "no nameserver lines" message, which could never show.

## 2026-12-06 (version 1.0.2)
- Clock fix for power cuts now lives in its own systemd drop-in,
  `/etc/systemd/system/wg-quick@wg0.service.d/clock-fix.conf`, instead of inside `wg0.conf`.
  It adds rules 5001 to 5003 (time and DNS go straight out Wi-Fi) each time 44Net starts, and
  every line is allowed to fail without stopping 44Net. Tested on a real Raspberry Pi 5 cold
  boot with no clock battery: rules back at boot, clock synchronized, node registered.
  Re-running the script moves these rules out of `wg0.conf` if an older version put them there.
  `--undo` removes the file and the rules.
- README: tip to turn the iPhone hotspot on, with the Personal Hotspot screen open, before
  powering the node.

## 2026-12-06 (version 1.0.1)
- The script now stops, changing nothing, if 44Net (`wg0`) is not running or Tailscale is
  not installed and logged in, and says what to do.
- README: a hard-to-miss notice at the top that 44Net and Tailscale must already be working,
  with a check box for each.

## 2026-12-06 (version 1.0.0)
- No restarts: the script no longer restarts Tailscale or WireGuard, so an SSH session
  over Tailscale is not cut. Routing rules are applied right away; the rest at the next reboot.
- Undo: new `--undo` command, and one named backup (`wg0.conf.before-setup`) instead of
  a wildcard that failed when there were several. Undo also removes `mobile-resilience.conf`.
- New `--check` command that only looks, and `--version`.
- `wg0.conf`: the rules go in exactly once; the script stops without changing anything if
  the file does not have exactly one `[Interface]` line. The new file is checked before it
  replaces the old one, and backups are readable by root only.
- Endpoint: a server name is replaced with its IP address (the name is kept as a comment).
- Firewall: `wg0` in its own `44net` zone (AllStar only); `tailscale0` in its own `tailnet`
  zone with only SSH, web, Cockpit, AllStar, 5038 and 8088, instead of everything in `allstarlink`.
- IPv6 turned off. `/etc/resolv.conf` locked, and a `DNS =` line in `wg0.conf` turned off.
- Car nodes: time and DNS can reach the internet while 44Net is down, so the tunnel comes
  back in seconds after a power cut instead of up to an hour. Tailscale's own traffic no
  longer depends on 44Net.
- Boot order: removed a setting that could form a start-up loop with older hand-made fixes.
- README rewritten with a one-line install; guide moved to `docs/`, uses firewalld instead of ufw.

## Before 1.0.0
- First beta from BUBBA KD4HZN.
