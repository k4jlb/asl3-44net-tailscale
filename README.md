This was brought to us from BUBBA KD4HZN
# ASL3 44Net (WireGuard) + Tailscale Coexistence Setup (BETA)

> **⚠️ BETA NOTICE — USE AT YOUR OWN RISK**  
> This script is in **BETA** for AllStarLink 3 (ASL3) nodes. **Always back up your SD card / SSD before running.** Please report any issues on this repository.

Resolves routing conflicts and cellular drops when running **44Net (WireGuard `wg0`)** and **Tailscale** together on ASL3 / Raspberry Pi nodes by isolating Tailscale traffic (`100.64.0.0/10` in table `52`), adding cellular/mobile persistence, and auto-backing up `/etc/wireguard/wg0.conf`.

## Usage
1. Configure `wg0.conf` and bring up Tailscale (`sudo tailscale up`).
2. Clone and run the setup script:
   git clone https://github.com/k4jlb/asl3-44net-tailscale.git
   cd asl3-44net-tailscale
   sudo bash setup-44net-tailscale.sh

## Rollback
To undo changes, restore your timestamped backup and restart WireGuard:
   sudo cp /etc/wireguard/wg0.conf.bak.* /etc/wireguard/wg0.conf
   sudo systemctl restart wg-quick@wg0
