# Complete Step-by-Step Setup Guide: ASL3 + 44Net + Tailscale [BETA]

> **⚠️ BETA NOTICE:** Test on a spare SD card or back up your node first (`rpi-clone` or `image-backup`).

Follow these steps in order on a working **AllStarLink 3 (ASL3)** Raspberry Pi / Debian node.

---

## Step 1: Prepare Your ASL3 Node
1. Flash **AllStarLink 3 (ASL3)** onto your SD card or NVMe SSD and complete the initial `sudo asl-menu` setup (callsign, node number, node password, and audio settings).
2. Make sure your node is online and up to date:
   ```bash
   sudo apt update && sudo apt full-upgrade -y
   ```

---

## Step 2: Install & Configure 44Net (WireGuard)
1. Install WireGuard:
   ```bash
   sudo apt install -y wireguard resolvconf
   ```
2. Place your 44Net WireGuard configuration file (from your 44Net tunnel provider / ARDC portal) into `/etc/wireguard/wg0.conf` and secure its permissions:
   ```bash
   sudo chmod 600 /etc/wireguard/wg0.conf
   ```
3. Enable and start your 44Net tunnel, then verify your `44.x.x.x` IP appears:
   ```bash
   sudo systemctl enable --now wg-quick@wg0
   ip -br a
   ```

---

## Step 3: Install & Log Into Tailscale
1. Install Tailscale using the official installer (`https://tailscale.com`):
   ```bash
   curl -fsSL tailscale.com/install.sh | sh
   ```
2. Enable the Tailscale service and authenticate your node:
   ```bash
   sudo systemctl enable --now tailscaled
   sudo tailscale up
   ```
   *(Open the login link printed in the terminal to approve the node in your Tailscale admin console.)*

---

## Step 4: Run the 44Net + Tailscale Coexistence Script
Now that both 44Net (`wg0`) and Tailscale (`tailscale0`) are installed, run the coexistence script so they do not conflict over routing tables or drop on cellular/Wi-Fi hotspots:

```bash
git clone git@github.com:k4jlb/asl3-44net-tailscale.git
cd asl3-44net-tailscale
sudo bash setup-44net-tailscale.sh
```

Verify both tunnels are active at the same time:
```bash
tailscale status
sudo asterisk -rx "iax2 show registry"
```

---

## Step 5 (Recommended): Lock Down Firewall & Fail2Ban
Because your 44Net IP (`44.x.x.x`) is publicly routable on the internet, lock down your firewall so **only AllStarLink (`4569/udp`)** is open on 44Net, while **Tailscale** and your local LAN have full access to Cockpit (`9090`), SSH (`22`), AMI (`5038`), and web dashboards:

```bash
sudo apt install -y ufw fail2ban
sudo ufw default deny incoming
sudo ufw default allow outgoing
sudo ufw allow in on tailscale0
sudo ufw allow from 192.168.0.0/16
sudo ufw allow in on wg0 to any port 4569 proto udp
sudo ufw enable
```

*(Once `ufw` is enabled, bookmark your **Tailscale IP**—for example `https://100.x.x.x:9090`—for Cockpit, Allmon3, and Node Control!)*
