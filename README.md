# asl3-44net-tailscale
Make 44Net (WireGuard) and Tailscale work together seamlessly on AllStarLink 3 / Raspberry Pi mobile nodes.

# ASL3 44Net (WireGuard) + Tailscale Coexistence Setup (BETA)

> **⚠️ BETA NOTICE — USE AT YOUR OWN RISK**  
> This script is currently a **BETA** release under active field testing on mobile AllStarLink 3 (ASL3) nodes. While it has been tested on Raspberry Pi / Debian Trixie setups, network configurations vary and there may still be bugs or edge cases.  
> **Always back up your SD card / SSD before running this script.** If you run into any issues or screw-ups, please open an Issue on this repository!

Fixes routing conflicts and mobile cellular drops when running **44Net (WireGuard `wg0`)** alongside **Tailscale** on AllStarLink 3 / Raspberry Pi nodes.

## What It Fixes
1. **Routing Isolation:** Keeps Tailscale traffic (`100.64.0.0/10`) in Tailscale's routing table (`52`) at priority `5000` so a `0.0.0.0/0` 44Net tunnel never swallows Tailscale traffic.
2. **Mobile & Cellular Resilience:** Waits for network/DNS at boot without hanging if offline, and sets infinite endpoint resolution retries so cell tower handoffs and dead zones recover automatically.
3. **Automatic Config Backup:** Automatically saves a timestamped backup copy of `/etc/wireguard/wg0.conf` before making any edits.

## Usage
1. Configure your working 44Net tunnel in `/etc/wireguard/wg0.conf` and log into Tailscale (`sudo tailscale up`).
2. Download and run this script:
   ```bash
   curl -fsSL https://githubusercontent.com -o setup-44net-tailscale.sh
   sudo bash setup-44net-tailscale.sh
   ```

## How to Undo / Roll Back
If anything goes wrong, restore the automatic backup created in `/etc/wireguard/` and restart WireGuard:
```bash
sudo cp /etc/wireguard/wg0.conf.bak.* /etc/wireguard/wg0.conf
sudo systemctl restart wg-quick@wg0
```
