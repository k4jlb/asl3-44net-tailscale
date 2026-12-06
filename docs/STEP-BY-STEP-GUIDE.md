# Complete Step-by-Step Setup Guide: ASL3 + 44Net + Tailscale

> **⚠️ Before you start:** back up your node first (`rpi-clone` or `image-backup`).

Follow these steps in order on a working **AllStarLink 3 (ASL3)** Raspberry Pi / Debian node.

---

## Step 1: Prepare Your ASL3 Node
1. Flash **AllStarLink 3 (ASL3)** onto your SD card or NVMe SSD and complete the initial setup (callsign, node number, node password, and audio settings) with:
   ```bash
   sudo asl-menu
   ```
2. Make sure your node is online and up to date:
   ```bash
   sudo apt update && sudo apt full-upgrade -y
   ```

---

## Step 2: Install & Configure 44Net (WireGuard)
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

## Step 3: Install & Log Into Tailscale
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

---

## Step 4: Run the 44Net + Tailscale Coexistence Script
Now that both 44Net (`wg0`) and Tailscale (`tailscale0`) are installed, run the coexistence script so they do not conflict over routing tables or drop on cellular/Wi-Fi hotspots:

```bash
cd ~ && curl -fLO https://raw.githubusercontent.com/k4jlb/asl3-44net-tailscale/main/setup-44net-tailscale.sh && sha256sum setup-44net-tailscale.sh && sudo bash setup-44net-tailscale.sh
```

It prints the script's fingerprint (compare it with the one in the README), shows what it will change, and asks before doing anything. It does not restart WireGuard or Tailscale. Reboot when convenient:
```bash
sudo reboot
```
Then log back in and check everything:
```bash
sudo bash setup-44net-tailscale.sh --check
```

---

## Step 5: Firewall (done by the script) & Fail2Ban (optional)
ASL3 uses **firewalld**. The script puts `wg0` in its own `44net` zone so **only AllStarLink (`4569/udp`)** is open on your public 44Net IP (if `wg0` already has a zone of its own, such as `44NetConnect`, the script keeps it and warns you about anything else open there), and puts `tailscale0` in a `tailnet` zone with only SSH (`22`), web dashboards (`80`/`443`), Cockpit (`9090`), IAX2 (`4569`), AMI (`5038`) and `8088`.

**Do not install or enable `ufw` on ASL3.** Two firewalls at once fight each other and can lock you out.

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
