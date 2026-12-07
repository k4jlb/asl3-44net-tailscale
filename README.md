# ASL3 44Net (WireGuard) + Tailscale Coexistence Setup

**This script was brought to us by BUBBA KD4HZN.** Thank you, BUBBA.

Version 2.0.0. Maintained by K4JLB.

> **⚠️ Back up your SD card / SSD before running.** This script is provided as is, with no
> warranty; use it at your own risk. The settings it makes were tested by hand on one real node:
> a Raspberry Pi 5 running AllStarLink 3 (ASL3), used as a car node on an iPhone hotspot.
> Please report any problems on this page (Issues).

Lets **44Net** (the WireGuard tunnel that gives your node a public 44.x address)
and **Tailscale** (your private remote access) run side by side on an ASL3 /
Raspberry Pi node, including a car node on a phone hotspot. Without it, 44Net can
grab Tailscale's traffic and you lose remote access after a reboot.

**Works with both kinds of 44Net tunnel, and finds yours by itself:**

- made **by hand** (the older way), usually named `wg0`, sometimes `44net` or another name
- made by the **AllStarLink web page** (its 44Net Connect page), named `wg44net`

**It does not set up or change your firewall.** It only makes 44Net and Tailscale get along.
Your firewall stays the way you have it. See [Firewall: please read](#firewall-please-read).

In plain words: if you turned on 44Net Connect (ARDC's free WireGuard tunnel) on your
AllStarLink node and then lost Tailscale, SSH, Cockpit or Node Control, especially after
a reboot or on a phone hotspot, this is the fix.

> [!CAUTION]
> ## 🛑 STOP: 44Net AND Tailscale must ALREADY be working on your node
> **This script does not install 44Net or Tailscale.** It only makes the two work together.
> If either one is missing, the script stops and changes nothing.
>
> New to either one? Do **[docs/STEP-BY-STEP-GUIDE.md](docs/STEP-BY-STEP-GUIDE.md)** first.

### Install in this order

1. **44Net first.** Get the tunnel working on its own.
2. **Tailscale second.** Install it and log in.
3. **This script last.** It fixes how the two share the node's routing.

Why this order: turning 44Net on sends all the node's internet traffic into the tunnel.
If you are logged in over Tailscale at that moment, your session can drop until this script
is run. So set up 44Net while you are at the node or on your home network (not over
Tailscale), then add Tailscale, then run the script.

## Before you install

Check both are working. Paste each box on your node.

**1. 44Net is up.** Good: it shows an `interface:` line (for example `wg0` or `wg44net`)
and a `latest handshake` less than 3 minutes ago.

```
sudo wg show
```

If you made the tunnel by hand, its file in `/etc/wireguard/` (from the 44Net portal)
should have no `DNS =` line.

**2. Tailscale is installed and logged in.** Good: your node is listed with a 100.x address.

```
tailscale status
```

If Tailscale is installed but not logged in, log in with:

```
sudo tailscale up --accept-dns=false
```

## Quick install (one line)

Log in to your node with SSH, then paste this single line and press Enter:

```
cd ~ && curl -fLO https://raw.githubusercontent.com/k4jlb/asl3-44net-tailscale/main/setup-44net-tailscale.sh && sha256sum setup-44net-tailscale.sh && sudo bash setup-44net-tailscale.sh
```

What it does, in order:

1. Downloads the script into your home folder (it stays there for the check and undo).
2. Prints its fingerprint (the long line of letters and numbers). It should be exactly
   the line below. This catches a download that got cut off or damaged. It is not a
   security seal: the fingerprint lives on this same page.
   `59d5dba8a1ebe0524b1e9416c4e10632dc3086aef11ab1e08ead028433010ef0`
3. Tells you which 44Net tunnel it found, shows the list of what it will change and asks
   **Continue? [y/N]**.
   If the fingerprint did not match, answer **n**. Type **y** to go on.

Nothing is restarted, so your SSH session stays up. When it is done:

```
sudo reboot
```

Log back in (over Tailscale is fine) and check everything:

```
sudo bash setup-44net-tailscale.sh --check
```

Every line should say **OK**. A **NOTE** line is only information: nothing to fix.
A **WARN** in section 4 (Firewall) means your 44Net address needs a firewall: see
[Firewall: please read](#firewall-please-read). The script itself never changes it.

Prefer git? Run these one at a time:

```
git clone https://github.com/k4jlb/asl3-44net-tailscale.git
```

```
cd asl3-44net-tailscale
```

```
sudo bash setup-44net-tailscale.sh
```

## What it changes, in plain words

- **Tailscale always wins:** Tailscale traffic never gets pulled into the 44Net tunnel
  (it uses its own routing table, 52), and Tailscale keeps working even if 44Net is down.
- **IPv6 is turned off** so a phone hotspot's IPv6 can't go around 44Net.
- **DNS stays put:** if `/etc/resolv.conf` lists only public DNS servers (such as 1.1.1.1
  and 8.8.8.8), it is locked so Tailscale, Wi-Fi or a hotspot can't overwrite it. If it lists
  a home router (such as 192.168.1.1), it is **not** locked and the script tells you why: that
  address does not exist on a phone hotspot.
- **After a power cut** (car nodes), the clock and DNS can fix themselves even before
  44Net is back, so the tunnel reconnects in seconds instead of up to an hour. No clock
  battery needed. Tested on a real Raspberry Pi 5 cold boot with no clock battery.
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

### More than one 44Net tunnel?

The script picks the one that is running. If it cannot tell (for example two are running,
which they should not be, or none is), it stops, changes nothing, and tells you. Then you
can name the tunnel yourself. Put your tunnel's name in place of `wg0`:

```
sudo bash setup-44net-tailscale.sh --interface wg0
```

Moved from a hand-made `wg0` to the web page's 44Net Connect? Just run the script again
(the Quick install line). It finds `wg44net` and sets that up. The old `wg0` settings it
made are harmless and are removed by `--undo`.

## Firewall: please read

**This script does not set up or change any firewall.** The 44Net and Tailscale fix works
with any firewall, or none.

But your **44Net address is public**: anyone on the internet can reach it. So your node
**should have a firewall**, set up by you:

- On the 44Net address, keep open **only AllStar (UDP 4569)**, plus EchoLink (UDP 5198-5199)
  if you use it. Close everything else there: SSH, web pages, Cockpit, Node Control (5038).
- Over Tailscale (only your own devices) SSH, web pages, Cockpit and Node Control can stay open.
- If your node has the AllStarLink web page, its **44Net Connect** page sets up the firewall
  zone for its tunnel for you.

Optional examples you can follow yourself: **[docs/FIREWALL.md](docs/FIREWALL.md)**.
`--check` (section 4) shows what is open on your 44Net address.

## Check, undo, update

**Check everything** (changes nothing):

```
sudo bash setup-44net-tailscale.sh --check
```

**Undo it all**, then reboot:

```
sudo bash setup-44net-tailscale.sh --undo
```

```
sudo reboot
```

**See the version:**

```
bash setup-44net-tailscale.sh --version
```

**Update:** paste the one line under Quick install again.

If the script is no longer in your home folder, download it again first:

```
cd ~ && curl -fLO https://raw.githubusercontent.com/k4jlb/asl3-44net-tailscale/main/setup-44net-tailscale.sh
```

Undoing by hand, the backup files, and DNS: **[ROLLBACK.md](ROLLBACK.md)**.
What changed in each version: **[CHANGELOG.md](CHANGELOG.md)**.

## Good to know

- **Tailscale key expiry:** Tailscale logs a device out after 180 days unless you turn
  that off. In the Tailscale admin page, open the node and choose **Disable key expiry**.
- **If the 44Net portal ever shows a new gateway address,** update the `Endpoint =`
  line in your tunnel's file (for example `/etc/wireguard/wg0.conf`), or set the tunnel up
  again on the web page if you use the web page's 44Net Connect.
- **iPhone hotspot:** turn the hotspot on first and leave the **Personal Hotspot** screen
  open on the iPhone, then power up the node. Otherwise the node may not see the hotspot
  and won't join it.
- **Car nodes:** shut down with this when you can. Pulling power on a running Pi can
  damage the SD card or SSD.

  ```
  sudo shutdown -h now
  ```
- **Don't use `ufw` on ASL3.** ASL3 already uses firewalld; two firewalls fight.
- **Older hand-made fix:** if you earlier made `/usr/local/sbin/ts-route-fix.sh` by hand,
  it is no longer needed. Leaving it is harmless.
- **Your own lines in a hand-made tunnel's file (`wg0.conf`):** the script replaces any `PostUp`/`PreDown` line that has its
  routing rules in it. If you added your own commands to that same line, put them on a separate
  `PostUp =` line instead, or they will be removed.
- **Ran an older version (before 2.0.0)?** Those could move `tailscale0` into a firewall zone
  called `tailnet`. Version 2.0.0 leaves your firewall alone; `--undo` still puts `tailscale0`
  back where it was.

The script contains no passwords, keys, node numbers or addresses of anyone's node.
You can read it in any text editor before running it.

## More ham radio tools by K4JLB

- [StumpyWare (Connect Lookup)](https://github.com/k4jlb/stumpyware): a live web page that shows who is connected to your AllStarLink node, now and in the last 24 hours.
- [ASL3 Net Logger](https://github.com/k4jlb/asl3-net-logger): logs AllStar, EchoLink and RF check-ins while you run a net, then prints the roster.
