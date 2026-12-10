# Complete Step-by-Step Setup Guide: ASL3 + 44Net + Tailscale

> **⚠️ Before you start:** back up your node first (`rpi-clone` or `image-backup`).

Follow these steps in order on a working **AllStarLink 3 (ASL3)** Raspberry Pi / Debian node.

This guide starts one step earlier than the [README](../README.md) (Step 1 here prepares the
node), so its step numbers are one higher: Step 2 here = README Step 1 (44Net), Step 3 =
README Step 2 (Tailscale), and so on.

---

## Step 1: Prepare Your ASL3 Node
1. Flash **AllStarLink 3 (ASL3)** onto your SD card or NVMe SSD and complete the initial setup (callsign, node number, node password, and audio settings) with:
   ```bash
   sudo asl-menu
   ```
2. Make sure your node is online and up to date. Paste these one at a time:
   ```bash
   sudo apt update
   ```
   ```bash
   sudo apt full-upgrade -y
   ```

---

## Step 2: Install & Configure 44Net (WireGuard) (README Step 1)

There are two ways. Use **one**, not both. The script works with either.

### Option A: the AllStarLink web page (easiest, on the ASL3 appliance)
Open your node's AllStarLink web page, go to **44Net Connect**, set up its firewall zone,
paste the WireGuard settings from the 44Net portal, and start the tunnel. It is named
`wg44net`. Then go to Step 3.

### Option B: by hand
1. Install WireGuard:
   ```bash
   sudo apt install -y wireguard-tools
   ```
   *(Do not install `resolvconf` or `systemd-resolved`: they take over `/etc/resolv.conf` and can break DNS on the node.)*
2. Place your 44Net WireGuard configuration file (from your 44Net tunnel provider / ARDC portal) into `/etc/wireguard/wg0.conf`. **Delete the `DNS =` line** from it (DNS comes from `/etc/resolv.conf`), and use the gateway's IP address on the `Endpoint =` line. Then secure its permissions:
   ```bash
   sudo chmod 600 /etc/wireguard/wg0.conf
   ```
3. Enable and start your 44Net tunnel:
   ```bash
   sudo systemctl enable --now wg-quick@wg0
   ```
   Then check that your `44.x.x.x` address appears next to `wg0`:
   ```bash
   ip -br a
   ```

---

## Step 3: Install & Log Into Tailscale (README Step 2)
1. Install Tailscale using the official installer (`https://tailscale.com`):
   ```bash
   curl -fsSL https://tailscale.com/install.sh | sh
   ```
2. Enable the Tailscale service:
   ```bash
   sudo systemctl enable --now tailscaled
   ```
   Then log your node in to Tailscale:
   ```bash
   sudo tailscale up --accept-dns=false
   ```
   *(`--accept-dns=false` stops Tailscale from rewriting `/etc/resolv.conf`.)*
   *(Open the login link printed in the terminal to approve the node in your Tailscale admin console.)*
   *(Do this at the node or over SSH from your home network, not over Tailscale.)*
   *(Do not add `--exit-node`, `--advertise-exit-node` or `--accept-routes`: the node must keep its own internet path for 44Net and AllStar.)*

---

## Step 4: Run the 44Net + Tailscale Setup Script (README Step 3)
Now that both 44Net and Tailscale work, run the setup script. It keeps the two from getting in each other's way, also on a phone hotspot. Paste this one line:

> [!TIP]
> **Copy this one line.**
>
> ```bash
> cd ~ && curl -fLO https://raw.githubusercontent.com/k4jlb/asl3-44net-tailscale/main/setup-44net-tailscale.sh && sha256sum setup-44net-tailscale.sh && sudo bash setup-44net-tailscale.sh
> ```

It prints the script's fingerprint (compare it with the one in the README), tells you which 44Net tunnel it found, shows what it will change, and asks before doing anything. It does not restart WireGuard or Tailscale. Reboot when convenient:
```bash
sudo reboot
```
Then log back in and check everything:
```bash
sudo bash setup-44net-tailscale.sh --check
```

---

## Step 5 (optional): Firewall for your 44Net address (README Step 4)
Do this **after** Step 4 works and you have rebooted and checked. The setup script
does **not** set up or change any firewall. But your 44Net address is public, so your node
should have one. On the 44Net address keep open only AllStar (`4569/udp`), plus EchoLink
if you use it.

You have a choice:

- **Let a script do it:** the separate, optional `firewall-44net.sh`. It finds your firewall by
  itself, shows the whole list of changes first and asks once, backs up, and has a remove. Steps:
  [README, Step 4 (optional)](../README.md#step-4-optional-firewall-for-your-44net-address).
- **Do it yourself by hand:** [FIREWALL.md](FIREWALL.md).
- **Skip it** if your firewall is already set up. If you used the web page (Option A), its
  44Net Connect page already sets up the firewall zone for the tunnel.

**Do not install or enable `ufw` on ASL3.** Two firewalls at once fight each other and can lock you out.

## Step 6: Test your node (README Step 5)

Wait 3 minutes after a reboot, then run Check Node. It only looks and changes nothing:
[README, Step 5](../README.md#step-5-test-your-node-check-node).

## Step 7 (optional): Fail2Ban

Optional, to slow down password guessing on SSH:
```bash
sudo apt install -y fail2ban
```
Then check that the SSH jail is running:
```bash
sudo fail2ban-client status sshd
```
If it says the jail does not exist or Fail2Ban is not running, the node probably has no
`/var/log/auth.log` (common on Debian 12 and newer). Tell Fail2Ban to read the system journal
instead by adding `backend = systemd` under `[sshd]` in `/etc/fail2ban/jail.local`, then:
```bash
sudo systemctl restart fail2ban
```

*(Bookmark your **Tailscale IP**, for example `https://100.x.x.x:9090`, for Cockpit, Allmon3 and Node Control.)*
