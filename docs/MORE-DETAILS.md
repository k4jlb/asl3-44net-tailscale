# More details: ASL3 44Net + Tailscale

Extra reading. You do not need any of this to install: the [README](../README.md) steps are enough.

## What the setup script changes, in plain words

**Works with both kinds of 44Net tunnel, and finds yours by itself:**

- made **by hand** (the older way), usually named `wg0`, sometimes `44net` or another name
- made by the **AllStarLink web page** (its 44Net Connect page), named `wg44net`

**It does not set up or change your firewall.** That is the separate Step 4. At the very end it asks (y/N, Enter = no) whether to download and run that separate firewall script now.

- **Tailscale always wins:** Tailscale traffic never gets pulled into the 44Net tunnel
  (it uses its own routing table, 52), and Tailscale keeps working even if 44Net is down.
- **IPv6 is turned off** so a phone hotspot's IPv6 can't go around 44Net.
- **DNS stays put:** if `/etc/resolv.conf` lists only public DNS servers (such as 1.1.1.1
  and 8.8.8.8), it is locked so Tailscale, Wi-Fi or a hotspot can't overwrite it. If it lists
  a home router (such as 192.168.1.1), it is **not** locked and the script tells you why: that
  address does not exist on a phone hotspot.
- **After a power cut** (car nodes), the clock and DNS can fix themselves even before
  44Net is back, so the tunnel reconnects in seconds instead of up to an hour. No clock
  battery needed.
- **Clock set right after power-up** (new in 2.1.0): a Pi with no clock battery starts with
  the wrong time, and the clock program may ask for the time once, before Wi-Fi or the phone
  hotspot is ready, then wait about 17 minutes before asking again. A small helper
  (`asl3-clock-sync`) runs at every boot, asks again as soon as the network is up, and
  stops once the clock is right. It also adds backup time servers.
- **Hand-made tunnel (`wg0` or other name):** the routing rules go in the tunnel's own file
  (for example `/etc/wireguard/wg0.conf`), which is backed up first, and the clock fix goes
  in its own small file (`clock-fix.conf`). If the file names the 44Net server, the name is
  swapped for its IP address so the tunnel can start before DNS works.
- **Web page tunnel (`wg44net`):** the web page's own tunnel settings are **not** touched.
  The script adds one small helper file,
  `/etc/NetworkManager/dispatcher.d/90-asl3-44net-tailscale`, that puts the same routing
  rules and clock fix in place each time the tunnel comes up, and takes them away when it
  goes down.

Running it again is safe (for example after you add a new Wi-Fi network); it only changes
what is missing.

**Backups:** the setup script backs up your tunnel's file before it changes it (for example
`/etc/wireguard/wg0.conf.before-setup`, kept forever, plus a dated copy each time). The web
page's tunnel settings are never changed. Undoing by hand, the backup files, and DNS:
[ROLLBACK.md](../ROLLBACK.md).

## More than one 44Net tunnel, or moved to the web page's 44Net Connect

The script picks the one that is running. If it cannot tell (two are running, or none is), it
stops, changes nothing, and tells you. Then name the tunnel yourself. Put your tunnel's name in
place of `wg0`:

```
sudo bash setup-44net-tailscale.sh --interface wg0
```

Moved from a hand-made `wg0` to the web page's 44Net Connect? Paste the Step 3 line on the README page again.
It finds `wg44net` and sets that up. The old `wg0` settings it made are harmless and are
removed by `--undo`.

If you made the tunnel by hand, its file in `/etc/wireguard/` (from the 44Net portal) should
have no `DNS =` line.

## The firewall script in detail (Step 4)

- It only looks at traffic coming **in over the 44Net tunnel** (`wg0`, `44net`, `wg44net`;
  it finds yours by itself).
- There it lets in **AllStar** (UDP 4569), plus **EchoLink** (UDP 5198-5199) and **VOTER**
  only if you say you use them. Everything else coming in over 44Net is blocked: SSH, web
  pages, Cockpit, Node Control (5038).
- **Not touched:** SSH, web pages, Cockpit and Node Control over **Tailscale**, your **home
  network**, **Wi-Fi** and the **phone hotspot**.
- Replies to your node's own traffic still come back in, so outgoing AllStar connections,
  registration and updates keep working.

**How it keeps you safe:**

- It **finds your firewall by itself** (firewalld is normal on ASL3) and shows it in green.
  Press **Enter** to continue with it. Only if you answer **n** does it show a list to choose
  another. It **never turns on** a firewall that is off.
- If you are connected to the node **over the 44Net address itself**, it **stops**, so you
  can't cut yourself off. (Connect over Tailscale or your home network instead.)
- It **shows the whole list of changes first** and asks **once**: **y** = do them all,
  **s** = step by step, **Enter** = stop and change nothing.
- EchoLink and VOTER: it only asks when what is open now does not match what your node uses.
- It **backs up** your firewall settings first, to `/var/backups/asl3-44net-firewall/`.
- It **only adds**. It never wipes or replaces your own rules. Its undo takes back exactly
  what it added ([ROLLBACK.md](../ROLLBACK.md#firewall-script-firewall-44netsh)).

See what is open on your 44Net address (looks only):

```
sudo bash firewall-44net.sh --check
```

**Using the AllStarLink web page's 44Net Connect (`wg44net`) with firewalld?** The web page
manages that tunnel's firewall zone (`44NetConnect`). Set the zone up on the web page first.
After that the firewall script only checks that zone: it adds AllStar if it is missing and
offers to close anything extra.

## Check Node in detail (Step 5): what it checks, and the fingerprint

1. **AllStar** is running and your node is registered.
2. **44Net** tunnel is up and talking to the 44Net server (if you have 44Net).
3. **Tailscale** is up and logged in (if you have Tailscale).
4. **44Net and Tailscale together:** Tailscale is kept out of the 44Net tunnel, and the
   power-cut clock fix is in place (only on nodes with both).
5. **Firewall and open doors:** your public 44Net address only lets in AllStar (and
   EchoLink or VOTER). Anything else open there shows in **red**. Works with firewalld and
   ufw, and says plainly if no firewall is running.
6. **IPv6** is off (only matters with 44Net).
7. **Name lookups (DNS)** work.
8. **Clock** is set from the internet, and the cold-boot clock helper is installed (only on
   nodes with 44Net). It also says how many seconds after the network came up the clock was
   set.

The check never changes anything by itself. For a few simple things (AllStar, the 44Net
tunnel or Tailscale stopped, or Tailscale logged out) it shows one command to cut and paste
that only starts it again. Firewall and setup problems are only reported, with the step on
this page that fixes them (Step 3 or Step 4).

The NEWER VERSION line reads two small version numbers from GitHub, sends nothing about your
node, and says nothing if GitHub cannot be reached.

The copy of Check Node 1.8.0 on this page should print exactly the line below (a newer one from
[its own page](https://github.com/k4jlb/asl3-check-node) has its own fingerprint there):
`fed0adba5d8605b409afb9996e126bec411ae718519a866ff24790bbb301ef94`:

```
sha256sum check-node.sh
```

The check changes nothing, so there is nothing to undo.

> [!CAUTION]
> **🛑 DO NOT RUN NOW. Only if you want to delete the downloaded check file:**
>
> ```
> rm ~/check-node.sh
> ```

## Other notes (portal gateway, older hand-made fixes, git)

- **If the 44Net portal ever shows a new gateway address,** update the `Endpoint =` line in
  your tunnel's file (for example `/etc/wireguard/wg0.conf`), or set the tunnel up again on
  the web page if you use the web page's 44Net Connect.
- **Older hand-made fix:** if you earlier made `/usr/local/sbin/ts-route-fix.sh` by hand, it is
  no longer needed. Leaving it is harmless.
- **Your own lines in a hand-made tunnel's file (`wg0.conf`):** the script takes only
  its own routing rule commands out of a `PostUp`/`PreDown` line and puts fresh ones in. Your
  own commands on that same line are kept.
- **Restarting a hand-made tunnel:** `sudo systemctl restart wg-quick@wg0` is the best way. With
  `wg-quick down` and `wg-quick up` by hand, the power-cut clock fix is off until the next
  reboot (the check shows rules 5001-5003 missing); Tailscale keeps working.
- **Ran an older version (before 2.0.0)?** Those could move `tailscale0` into a firewall zone
  called `tailnet`. Version 2.0.0 and newer leave your firewall alone; `--undo` still puts
  `tailscale0` back where it was.
- **The fingerprint** catches a download that got cut off or damaged. It is not a security
  seal: the fingerprint lives on this same page.
- **Why this order:** turning 44Net on sends all the node's internet traffic into the tunnel.
  If you are logged in over Tailscale at that moment, your session can drop until the setup
  script is run. So set up 44Net at the node or on your home network, then Tailscale, then
  the script. The firewall goes last so that if anything stops working, you know which step
  did it.

Prefer git instead of the Step 3 line on the README page? Run these one at a time:

```
git clone https://github.com/k4jlb/asl3-44net-tailscale.git
```

```
cd asl3-44net-tailscale
```

```
sudo bash setup-44net-tailscale.sh
```

The scripts contain no passwords, keys, node numbers or addresses of anyone's node. You can
read them in any text editor before running them. What changed in each version:
[CHANGELOG.md](../CHANGELOG.md).
