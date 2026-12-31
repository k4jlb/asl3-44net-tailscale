# ASL3 44Net (WireGuard) + Tailscale Coexistence Setup

**This script was brought to us by BUBBA KD4HZN.** Thank you, BUBBA.
Version 2.3.2. Maintained by K4JLB.

Lets **44Net** (the WireGuard tunnel that gives your node a public 44.x address) and
**Tailscale** (your private remote access) work side by side on an AllStarLink 3 (ASL3) node,
including a car node on a phone hotspot. Without it, 44Net can grab Tailscale's traffic and you
lose Tailscale, SSH, Cockpit or Node Control after a reboot.

> [!WARNING]
> **⚠️ Back up your SD card / SSD first. Provided as is, with no warranty; use at your own risk.
> Tested on real Raspberry Pi 5 ASL3 nodes, including a car node on an iPhone hotspot.
> Please report any problems on this page (Issues).**

## The steps

Do them in this order. Each step is short.

1. [Check that 44Net works](#step-1-check-that-44net-works) (required)
2. [Install Tailscale](#step-2-install-tailscale) (required)
3. [Run the setup script, reboot, check](#step-3-run-the-setup-script-one-line) (required, one line)
4. [Firewall script](#step-4-optional-firewall-for-your-44net-address) (optional, one line)
5. [Test your node](#step-5-test-your-node-check-node) (last step, one line; also any time later)

Already set up? See [What is new and how to update](#what-is-new-and-how-to-update).

---

## Step 1: Check that 44Net works

Paste this on your node:

```
sudo wg show
```

**Good:** it shows an `interface:` line (for example `wg0` or `wg44net`) and a
`latest handshake` less than 3 minutes ago.

**No 44Net yet?** Set it up first with [docs/STEP-BY-STEP-GUIDE.md](docs/STEP-BY-STEP-GUIDE.md).

> [!WARNING]
> **Set up 44Net at the node or on your home network, not over Tailscale.** Turning 44Net on
> can drop a Tailscale session until Step 3 is done.

---

## Step 2: Install Tailscale

First see if it is already there:

```
tailscale status
```

**Good:** your node is listed with a 100.x address. Then skip to Step 3.

**It says "command not found"?** Install it. Paste each box, one at a time.

> [!WARNING]
> **Do this at the node, or over SSH from your home network, not over Tailscale.**

Install (the official installer from tailscale.com):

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

It prints a web link. Open it on your phone or computer and log in to your Tailscale account.
Then paste the `tailscale status` box above again.

(Installed but not logged in? Only the "Log the node in" box is needed.)

---

<a name="step-3-run-the-setup-script-one-line"></a>

> [!TIP]
> ## Step 3: Run the setup script (one line)
>
> **Setup: copy this one line.** Log in to your node with SSH, paste it, and press Enter.
>
> ```
> cd ~ && curl -fLO https://raw.githubusercontent.com/k4jlb/asl3-44net-tailscale/main/setup-44net-tailscale.sh && sha256sum setup-44net-tailscale.sh && sudo bash setup-44net-tailscale.sh
> ```

It prints a fingerprint (a long line of letters and numbers). It should be exactly:
`c5b0d6d84b83961144b68771b643d98882b7e06ca24bc765a56e4dfdb5a0b34e`

Then it shows what it will change and asks **Continue? [y/N]**. Type **y** to go on
(or **n** if the fingerprint did not match).

If 44Net or Tailscale is missing, it stops and changes nothing. Go back to Step 1 or 2.

**At the very end it asks one more question, in green:**
*Also set up the optional firewall for your 44Net address now? (y/N)*

- **Enter** (or **n**) = no. It prints the Step 4 line for later. This is the usual choice:
  reboot and check first, then do Step 4.
- **y** = it downloads the separate firewall script (Step 4), shows its fingerprint, and runs
  it. The firewall script shows its list of changes and asks before it changes anything.

**Reboot:**

```
sudo reboot
```

> [!WARNING]
> **⏳ Log back in** (over Tailscale is fine) and **wait 3 minutes** before you check.
> Too soon, and you may see problems that go away on their own.

> [!TIP]
> **Then check: copy this one line.**
>
> ```
> sudo bash setup-44net-tailscale.sh --check
> ```
>
> **Good:** every line says **OK**. **NOTE** is only information. A **WARN** under Firewall
> means your public 44Net address is open more than it needs to be: see Step 4.

---

<a name="step-4-optional-firewall-for-your-44net-address"></a>

> [!WARNING]
> ## Step 4 (optional): firewall for your 44Net address
>
> **Optional firewall.** This is a separate script, `firewall-44net.sh`. You do not have to use
> it. Use it if you want only AllStar (and EchoLink or VOTER, if you use them) open on your
> public 44Net address. It does not touch Tailscale, your home network, Wi-Fi or the phone
> hotspot.
>
> **Do this only after Step 3 works and you have rebooted and checked.** Do it the same day:
> your 44Net address is public from the moment 44Net is on.
>
> (Already said **y** to the firewall question at the end of Step 3? Then this step is done.
> Run Step 5 to see the result.)

> [!TIP]
> **Firewall: copy this one line.** It downloads the firewall script and shows what it
> **would** do. This one **changes nothing.**
>
> ```
> cd ~ && curl -fLO https://raw.githubusercontent.com/k4jlb/asl3-44net-tailscale/main/firewall-44net.sh && sha256sum firewall-44net.sh && sudo bash firewall-44net.sh --dry-run
> ```

The fingerprint it prints should be exactly:
`8cc5aabc3412004979fe9c8aaff3c5444fcf0c64a8fad93bd8b5d7cbb690ab66`
If it does not match, stop here.

**If you like what it showed, run it for real.** Press **Enter** to keep the firewall it
found, then **y** to make all the changes it lists:

```
sudo bash firewall-44net.sh
```

**Check that AllStar still works.** Good: it says **Registered**:

```
sudo asterisk -rx "iax2 show registry"
```

Then run Step 5 to see the result.

> [!CAUTION]
> **🛑 DO NOT RUN NOW. Undo the firewall changes, only if you want to take back what it added.**
>
> ```
> sudo bash firewall-44net.sh --undo
> ```

Would rather do the firewall by hand? See [docs/FIREWALL.md](docs/FIREWALL.md).

---

<a name="step-5-test-your-node-check-node"></a>

> [!TIP]
> ## ✅ Step 5: Test your node (Check Node)
>
> **Check Node now has its own page:** https://github.com/k4jlb/asl3-check-node
>
> **Copy this one line.** It only looks and **changes nothing.** Works on any AllStar node, with or without 44Net or
> Tailscale. **Wait 3 minutes** after a reboot or power-up first.
>
> ```
> cd ~ && curl -fLO https://raw.githubusercontent.com/k4jlb/asl3-check-node/main/check-node.sh && sha256sum check-node.sh && sudo bash check-node.sh
> ```
>
> **Reading the result** (in color on your screen):
>
> - 🟢 **OK**: good.
> - 🟡 **NOTE**: information only. Nothing to fix.
> - 🔴 **PROBLEM**: something to look at. The **FIX** line right under it says what to do.
>
> When everything is fine, the last line is green:
> **AllStar, 44Net and Tailscale check out: 44Net and Tailscale are working together with no problems.**
> If anything is wrong, the last line is red and says how many problems it found.
>
> A red **NEWER VERSION** line at the top only means GitHub has a newer script. It is not a
> problem with your node. The line tells you what to paste to update.
>
> The fingerprint and more about Check Node are on [its own page](https://github.com/k4jlb/asl3-check-node).
> (The `check-node.sh` on this page is only a copy, for older links. New versions come out there.)

---

<a name="what-is-new-and-how-to-update"></a>
<a name="update-undo-version"></a>

> [!TIP]
> ## What is new and how to update
>
> ```
> cd ~ && curl -fLO https://raw.githubusercontent.com/k4jlb/asl3-44net-tailscale/main/setup-44net-tailscale.sh && sha256sum setup-44net-tailscale.sh && sudo bash setup-44net-tailscale.sh
> ```
>
> **That one line updates it.** Copy it, paste it on your node, press Enter. It is the same line
> as Step 3, and safe over any older version or a node set up by hand: it adds nothing twice
> and leaves your firewall alone. Then reboot, wait 3 minutes, and run
> [Step 5: Test your node](#step-5-test-your-node-check-node).
>
> **What is new in 2.3.2** (one small fix; a node that works now keeps working the same way):
>
> - When the 44Net tunnel stops, the script's clean-up now removes only its own clock rules. Before,
>   it could also remove another program's rule that used the same number (5001-5003).
>
> **New in 2.3.1:**
>
> - **Undo is safer.** It keeps your present 44Net address, keys and server if you changed them
>   after the first setup, and it no longer cuts a Tailscale login.
> - Stopping and starting the tunnel by hand (`wg-quick down`, then `up`) no longer sends
>   Tailscale into the 44Net tunnel.
> - The firewall script (1.2.1) opens the right port when AllStar is not on 4569.
>
> Earlier: 2.3.0 asks at the very end if you also want the optional firewall. 2.2.0 is safe over any older version or a node set up by hand. 2.1.0 added the
> clock helper that sets the clock right after power-up. Full list:
> [CHANGELOG.md](CHANGELOG.md).
>
> **See the version you have:**
>
> ```
> bash setup-44net-tailscale.sh --version
> ```

<a name="undo"></a>

> [!CAUTION]
> ## Undo (DO NOT RUN NOW)
>
> **🛑 DO NOT RUN NOW. Undo everything the setup script did, only if you want to undo.**
>
> **After the reboot, Tailscale may not work while 44Net is on.** First make sure you can reach
> the node another way (at the node, or over your home network). If your copy of the script is
> older than 2.3.1, download it again first (last box below).
>
> **Paste these one at a time:**
>
> ```
> sudo bash setup-44net-tailscale.sh --undo
> ```
>
> ```
> sudo reboot
> ```
>
> If the script is no longer in your home folder, download it again first:
>
> ```
> cd ~ && curl -fLO https://raw.githubusercontent.com/k4jlb/asl3-44net-tailscale/main/setup-44net-tailscale.sh
> ```
>
> (The firewall script has its own undo, in Step 4. Undo by hand and backups:
> [ROLLBACK.md](ROLLBACK.md).)

---

## Good to know

- **Tailscale key expiry:** Tailscale logs a device out after 180 days unless you turn that
  off. In the Tailscale admin page, open the node and choose **Disable key expiry**.
- **iPhone hotspot:** turn the hotspot on first and leave the **Personal Hotspot** screen open
  on the iPhone, then power up the node. Otherwise the node may not join it.
- **Car nodes:** shut down with this when you can. Pulling power on a running Pi can damage
  the SD card or SSD.

  ```
  sudo shutdown -h now
  ```
- **Don't add `ufw` to ASL3.** ASL3 already uses firewalld; two firewalls fight.
- **Tailscale options:** don't use the exit node options (`--exit-node`,
  `--advertise-exit-node`) or `--accept-routes`. `--accept-dns=false` keeps Tailscale from
  changing the node's DNS.

---

## More details

Extra reading, not needed to install: what the scripts change, the firewall and Check Node in
detail, more than one tunnel, git: [docs/MORE-DETAILS.md](docs/MORE-DETAILS.md).
Undo by hand and backups: [ROLLBACK.md](ROLLBACK.md). Version history: [CHANGELOG.md](CHANGELOG.md).

## Contact

K4JLB: [k4jlb@outlook.com](mailto:k4jlb@outlook.com)

## More ham radio tools by K4JLB

- [StumpyWare (Connect Lookup)](https://github.com/k4jlb/stumpyware): a live web page that shows who is connected to your AllStarLink node, now and in the last 24 hours.
- [ASL3 Net Logger](https://github.com/k4jlb/asl3-net-logger): logs AllStar, EchoLink and RF check-ins while you run a net, then prints the roster.
- [ASL3 Check Node](https://github.com/k4jlb/asl3-check-node): one line that checks your AllStar node (and 44Net and Tailscale, if you have them) and changes nothing.
