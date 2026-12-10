# ASL3 44Net (WireGuard) + Tailscale Coexistence Setup

**This script was brought to us by BUBBA KD4HZN.** Thank you, BUBBA.
Version 2.2.0. Maintained by K4JLB.

Lets **44Net** (the WireGuard tunnel that gives your node a public 44.x address) and
**Tailscale** (your private remote access) run side by side on an ASL3 / Raspberry Pi
node, including a car node on a phone hotspot. Without it, 44Net can grab Tailscale's
traffic and you lose remote access after a reboot.

In plain words: if you turned on 44Net Connect (ARDC's free WireGuard tunnel) on your
AllStarLink node and then lost Tailscale, SSH, Cockpit or Node Control, especially after
a reboot or on a phone hotspot, this is the fix.

> **⚠️ Back up your SD card / SSD before running.** This script is provided as is, with no
> warranty; use it at your own risk. The settings it makes were tested by hand on one real node:
> a Raspberry Pi 5 running AllStarLink 3 (ASL3), used as a car node on an iPhone hotspot.
> Please report any problems on this page (Issues).

## Quick install (one line)

> [!CAUTION]
> **🛑 STOP: 44Net AND Tailscale must ALREADY be working on your node.**  
> **This script does not install 44Net or Tailscale.** It only makes the two work together.
> If either one is missing, the script stops and changes nothing.
>
> New to either one? Do **[docs/STEP-BY-STEP-GUIDE.md](docs/STEP-BY-STEP-GUIDE.md)** first, or the
> [Steps 1 and 2](#steps-1-and-2-required-check-44net-and-tailscale-work) checks below.

> [!TIP]
> **Install: copy this one line.** Log in to your node with SSH, paste it, and press Enter.
>
> ```
> cd ~ && curl -fLO https://raw.githubusercontent.com/k4jlb/asl3-44net-tailscale/main/setup-44net-tailscale.sh && sha256sum setup-44net-tailscale.sh && sudo bash setup-44net-tailscale.sh
> ```

This is **Step 3** in the [install order](#install-in-this-order) below.

What it does, in order:

1. Downloads the script into your home folder (it stays there for the check and undo).
2. Prints its fingerprint (the long line of letters and numbers). It should be exactly
   the line below. This catches a download that got cut off or damaged. It is not a
   security seal: the fingerprint lives on this same page.
   `8150c8efafdf92b82c4a5dc603e072f70ceb9f5c039ad344621c9802772aad7c`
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
[Step 4 (optional)](#step-4-optional-firewall-for-your-44net-address). This script itself never changes it.

### Install in this order

| Step | What | Needed? |
|---|---|---|
| 1 | **44Net.** Get the tunnel working on its own. | Required |
| 2 | **Tailscale.** Install it and log in. | Required |
| 3 | **This script** (`setup-44net-tailscale.sh`). Fixes how the two share the node's routing. | Required |
| 4 | **Firewall script** (`firewall-44net.sh`). Closes your public 44Net address except AllStar. | **Optional**, your choice |
| 5 | **Check Node** (`check-node.sh`). Looks only: tells you if your node is healthy. Run it anytime. | **Optional**, recommended |

Why this order: turning 44Net on sends all the node's internet traffic into the tunnel.
If you are logged in over Tailscale at that moment, your session can drop until this script
is run. So set up 44Net while you are at the node or on your home network (not over
Tailscale), then add Tailscale, then run the script.

The firewall script goes **last** (step 4), after 44Net, Tailscale and step 3 all work and
you have rebooted and checked. It needs the 44Net tunnel to already exist, and doing it last
means that if anything stops working, you know which step did it. Do it the same day: your
44Net address is public from the moment 44Net is on.

## Steps 1 and 2 (required): check 44Net and Tailscale work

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

**Tailscale not installed yet?** (the status box says "command not found") Do this at
the node, or over SSH from your home network, not over Tailscale. Paste each box, one at a
time.

Install it (the official installer from tailscale.com):

```
curl -fsSL https://tailscale.com/install.sh | sh
```

Turn it on at every boot:

```
sudo systemctl enable --now tailscaled
```

Log the node in:

```
sudo tailscale up --accept-dns=false
```

It prints a web link. Open it on your phone or computer and log in to your Tailscale
account to add the node. Then paste the status box above again: your node should be
listed with a 100.x address.

Keep it plain:
- Do **not** use the exit node options (`--exit-node`, `--advertise-exit-node`): the node
  keeps its own internet path, which 44Net and AllStar need.
- Do **not** add `--accept-routes`.
- `--accept-dns=false` keeps Tailscale from changing the node's DNS settings.

If Tailscale is already installed but not logged in, only the "Log the node in" box is
needed.

Other ways to install, and the Tailscale apps for your phone and computer:
https://tailscale.com/download

## Step 3 (required): run this script (one line)

Paste the one line from [Quick install](#quick-install-one-line) at the top of this page,
then reboot and run the check, as shown there.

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

**Works with both kinds of 44Net tunnel, and finds yours by itself:**

- made **by hand** (the older way), usually named `wg0`, sometimes `44net` or another name
- made by the **AllStarLink web page** (its 44Net Connect page), named `wg44net`

**It does not set up or change your firewall.** It only makes 44Net and Tailscale get along.
Your firewall stays the way you have it. If you want help with the firewall, there is a
**separate, optional** firewall script on this page: see
[Step 4 (optional): firewall for your 44Net address](#step-4-optional-firewall-for-your-44net-address).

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
- **Clock set right after power-up** (new in 2.1.0): a Pi with no clock battery starts with
  the wrong time, and the clock program may ask for the time once, before Wi-Fi or the phone
  hotspot is ready, then wait about 17 minutes before asking again. Until the clock is right,
  AllStar, 44Net and remote apps such as NodeRemote may not reach the node. A small helper
  (`asl3-clock-sync`) now runs at every boot, asks again as soon as the network is up, and
  stops once the clock is right. It also adds backup time servers in case one does not answer.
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
(the Quick install line at the top). It finds `wg44net` and sets that up. The old `wg0` settings it
made are harmless and are removed by `--undo`.

## Step 4 (optional): firewall for your 44Net address

**You do not have to do this.** It is a **separate script**, `firewall-44net.sh`. It does not
change the main script, and the main script does not need it. Skip this whole step if you
already have a firewall you are happy with, or if you would rather do it yourself
([docs/FIREWALL.md](docs/FIREWALL.md) has examples to follow by hand).

**Why you might want it:** your 44Net address is **public**. Anyone on the internet can reach
it. Only AllStar (and EchoLink or VOTER, if you use them) should be open there.

**What it does, in plain words:**

- It only looks at traffic coming **in over the 44Net tunnel** (`wg0`, `44net`, `wg44net`;
  it finds yours by itself).
- There it lets in **AllStar** (UDP 4569), plus **EchoLink** (UDP 5198-5199) and **VOTER**
  only if you say you use them. Everything else coming in over 44Net is blocked: SSH, web
  pages, Cockpit, Node Control (5038).
- **Not touched:** SSH, web pages, Cockpit and Node Control over **Tailscale**, your **home
  network**, **Wi-Fi** and the **phone hotspot**. They keep working exactly as now.
- Replies to your node's own traffic still come back in, so outgoing AllStar connections,
  registration and updates keep working.

**How it keeps you safe** (people run this on car and portable nodes far from home):

- It **finds your firewall by itself** (firewalld is normal on ASL3) and shows it in green:
  "This is your firewall". Press **Enter** to continue with it. Only if you answer **n** does
  it show a list to choose another. If no firewall is running and you are not sure, press
  Enter: it only tells you what it found, changing nothing.
- If what you typed is not what is really running, it **stops**. It **never turns on** a
  firewall that is off.
- If you are connected to the node **over the 44Net address itself**, it **stops**, so you
  can't cut yourself off. (Connect over Tailscale or your home network instead.)
- It **shows the whole list of changes first**, in plain words, and asks **once**:
  **y** = do them all, **s** = step by step (asks about each one), **Enter** = stop and change
  nothing.
- EchoLink and VOTER: it only asks when what is open now does not match what your node
  uses. Enter keeps it the way it is now.
- It **backs up** your firewall settings before the first change, to
  `/var/backups/asl3-44net-firewall/`.
- It **only adds**. It never wipes or replaces your own rules.
- **Remove** takes back exactly what it added (box below).

**1.** Download it and see what it **would** do. This changes nothing:

```
cd ~ && curl -fLO https://raw.githubusercontent.com/k4jlb/asl3-44net-tailscale/main/firewall-44net.sh && sha256sum firewall-44net.sh && sudo bash firewall-44net.sh --dry-run
```

The fingerprint it prints should be exactly:
`450870fe74e093007afa7d0af1f51b81d0185592244e3755641fd7e18cd13260`
If it does not match, stop here.

**2.** If you like what it showed, run it for real. Press **Enter** to keep your firewall,
then answer **y** to make all the changes it lists:

```
sudo bash firewall-44net.sh
```

**3.** Check that AllStar still works. Good: it says **Registered**:

```
sudo asterisk -rx "iax2 show registry"
```

**4.** See what is open on your 44Net address (looks only):

```
sudo bash firewall-44net.sh --check
```

### Remove the firewall script's changes

**DO NOT RUN NOW.** Only if you want to take back what the firewall script added. It shows
the list first and asks:

```
sudo bash firewall-44net.sh --undo
```

Your backup from before stays in `/var/backups/asl3-44net-firewall/`. More detail in
[ROLLBACK.md](ROLLBACK.md#firewall-script-firewall-44netsh).

**Using the AllStarLink web page's 44Net Connect (`wg44net`) with firewalld?** The web page
manages that tunnel's firewall zone (`44NetConnect`). Set the zone up on the web page first.
After that the firewall script only checks that zone: it adds AllStar if it is missing and
offers to close anything extra.

**Good to know:** don't add a second firewall to a node that already has one (for example
`ufw` on ASL3, which already uses firewalld). Two firewalls fight each other.

# ✅ **CHECK** Node for 44Net-Tailscale

**Optional. Looks only, changes nothing.** It tells you if your node is working the way it
should: AllStar, 44Net and Tailscale. Works on any AllStar node, with or without 44Net or
Tailscale. Anything you do not use is skipped.

**Wait at least 3 minutes** after the node starts up (reboot, power-up, or running the setup
script) before you run it. Too soon, and you may see problems that go away on their own.

**One-line cut and paste only:**

```
cd ~ && curl -fLO https://raw.githubusercontent.com/k4jlb/asl3-44net-tailscale/main/check-node.sh && sudo bash check-node.sh
```

That's it. It downloads the check and runs it.

**Reading the result** (in color on your screen):

- 🟢 **OK**: good.
- 🟡 **NOTE**: information only. Nothing to fix.
- 🔴 **PROBLEM**: something to look at. The **FIX** line right under it says what to do.

When everything is OK, the very last line is green and says
**AllStar, 44Net and Tailscale check out: 44Net and Tailscale are working together with no problems.**
If anything is wrong, the last line is red and says how many problems it found.

**Newer version?** If GitHub has a newer Check Node, or a newer setup script than the one
on your node, a red **NEWER VERSION** line shows at the top (and a reminder at the bottom).
It is not a problem with your node. It only reads two small version numbers from GitHub,
sends nothing about your node, and says nothing if GitHub cannot be reached.

The check never changes anything by itself. For a few simple things (AllStar, the 44Net
tunnel or Tailscale stopped, or Tailscale logged out) it shows one command to cut and paste
that only starts it again. Firewall and setup problems are only reported, with the step on
this page that fixes them (step 3 or step 4). Whether to fix them is your choice.

<details>
<summary><b>More (optional): what it checks, and the fingerprint</b></summary>

What it checks:

1. **AllStar** is running and your node is registered.
2. **44Net** tunnel is up and talking to the 44Net server (if you have 44Net).
3. **Tailscale** is up and logged in (if you have Tailscale).
4. **44Net and Tailscale together:** Tailscale is kept out of the 44Net tunnel, and the
   power-cut clock fix is in place (only on nodes with both).
5. **Firewall and open doors:** your public 44Net address only lets in AllStar (and
   EchoLink or VOTER). Anything else open there, such as SSH, Cockpit, Node Control (5038)
   or web pages, shows in **red**, because anyone on the internet could reach it. Works
   with firewalld and ufw, and says plainly if no firewall is running.
6. **IPv6** is off (only matters with 44Net).
7. **Name lookups (DNS)** work.
8. **Clock** is set from the internet (synchronized), and the cold-boot clock helper is
   installed (only noted on nodes with 44Net). It also reads the helper's own record for
   this start-up and says how many seconds after the network came up the clock was set
   (the same as `journalctl -b -u asl3-clock-sync --no-pager`, so you no longer need to
   type that). If the clock is wrong 3 minutes after start-up it shows a command to cut
   and paste that asks for the time again (changes no files).

To check the download was not damaged, this should print exactly
`cf9570bda0fd8c712ea89bdb8095d8ad69b33b9d890a747dd4c99ed7cb85a47e`:

```
sha256sum check-node.sh
```

</details>

### Remove the check

**DO NOT RUN NOW.** The check changes nothing on your node, so there is nothing to undo.
Only if you want to delete the downloaded check file from your home folder:

```
rm ~/check-node.sh
```

## Check, undo, update

**Check everything** (changes nothing). Either the main script's own check:

```
sudo bash setup-44net-tailscale.sh --check
```

or the separate [Check Node](#-check-node-for-44net-tailscale) (the one-line cut and paste in that section), which also works on nodes without 44Net or without Tailscale.

**Undo it all** (removes what the main script did; the firewall script has its own remove,
in step 4). **DO NOT RUN NOW** unless you want to undo:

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

**Update:** paste the one line under [Step 3](#quick-install-one-line) again.
It is safe to run over any older version of this script, or over a node you set up by
hand: it adds nothing twice, leaves your firewall alone, keeps a copy of any file of your
own that it replaces, and `--undo` puts those back.

If the script is no longer in your home folder, download it again first:

```
cd ~ && curl -fLO https://raw.githubusercontent.com/k4jlb/asl3-44net-tailscale/main/setup-44net-tailscale.sh
```

**Backups:** the main script backs up your tunnel's file before it changes it (for example
`/etc/wireguard/wg0.conf.before-setup`, kept forever, plus a dated copy each time). The web
page's tunnel settings are never changed, so nothing to back up there. The firewall script
keeps its own backup in `/var/backups/asl3-44net-firewall/`.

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
- **Don't add `ufw` to ASL3.** ASL3 already uses firewalld; two firewalls fight.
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
