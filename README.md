This was brought to us from BUBBA KD4HZN
# ASL3 44Net (WireGuard) + Tailscale Coexistence Setup (BETA)

> **⚠️ BETA NOTICE — USE AT YOUR OWN RISK**  
> This script is in **BETA** for AllStarLink 3 (ASL3) nodes. **Always back up your SD card / SSD before running.** Please report any issues on this repository.

Lets **44Net (WireGuard `wg0`)** and **Tailscale** run together on an ASL3 / Raspberry Pi node, including mobile nodes on a phone hotspot.

What the script does:

| Area | Change |
|---|---|
| Routing | Adds rules to `wg0.conf` (PostUp/PreDown) so Tailscale addresses (`100.64.0.0/10`) always use Tailscale, Tailscale's own traffic goes straight out Wi-Fi, and time (NTP) and DNS work even while the tunnel is down. |
| Endpoint | If `Endpoint =` is a name, replaces it with the IP address (the name is kept as a comment), so the tunnel can come up at boot before DNS works. |
| Boot | systemd drop-in `mobile-resilience.conf`: wait for the network, keep retrying. |
| Firewall (firewalld) | `wg0` in zone `44net`: only AllStar (IAX2, UDP 4569) is open on your public 44Net address. `tailscale0` in zone `tailnet`: only SSH, web (Allmon/Supermon), Cockpit, IAX2 (AllStar), 5038 (Asterisk Manager for NodeRemote / Node Control) and 8088. |
| IPv6 | Turned off (44Net Connect is IPv4 only; a hotspot's IPv6 would go around it). |
| DNS | Locks a working `/etc/resolv.conf` so Tailscale, NetworkManager or a hotspot cannot overwrite it, and turns off any `DNS =` line in `wg0.conf` (it would fail against a locked file). |

It **never restarts WireGuard or Tailscale**, so an SSH session over Tailscale is not cut. Routing rules take effect right away; the rest takes effect at the next reboot. It is safe to run again (for example after adding a new Wi-Fi network).

## Usage
1. Set up `wg0.conf` (no `DNS =` line) and bring up Tailscale with `sudo tailscale up --accept-dns=false`.
2. Get and run the script:

       git clone https://github.com/k4jlb/asl3-44net-tailscale.git
       cd asl3-44net-tailscale
       sudo bash setup-44net-tailscale.sh

   It shows what it will change and asks `Continue? [y/N]`.
3. Reboot when convenient: `sudo reboot`
4. Check everything: `sudo bash setup-44net-tailscale.sh --check`

To change which ports are open over Tailscale, edit `TS_SERVICES` and `TS_PORTS` near the top of the script and run it again.

## Rollback

Easiest:

    sudo bash setup-44net-tailscale.sh --undo
    sudo reboot

`--undo` restores the `wg0.conf` you had before the first run, removes the systemd drop-in, the IPv6 setting file and the DNS lock (only if the script added it), and moves `tailscale0` back to the `allstarlink` zone. It leaves `wg0` in the `44net` firewall zone on purpose, so SSH and web pages stay closed on your public 44Net address.

By hand, the same thing (each line on its own):

    sudo cp -a /etc/wireguard/wg0.conf.before-setup /etc/wireguard/wg0.conf
    sudo rm -f /etc/systemd/system/wg-quick@wg0.service.d/mobile-resilience.conf
    sudo systemctl daemon-reload
    sudo rm -f /etc/sysctl.d/90-asl3-disable-ipv6.conf
    sudo chattr -i /etc/resolv.conf
    sudo rm -f /etc/NetworkManager/conf.d/90-asl3-dns-none.conf
    sudo firewall-cmd --permanent --zone=allstarlink --change-interface=tailscale0
    sudo firewall-cmd --reload
    sudo reboot

`wg0.conf.before-setup` is written once, on the first run, and never overwritten. Each run that changes `wg0.conf` also keeps a dated copy; to see them (the folder is root-only, so `sudo` is needed even to list it):

    sudo ls -l /etc/wireguard/

To turn IPv6 back on for a saved connection: `sudo nmcli connection modify "NAME" ipv6.method auto` (see names with `nmcli connection show`).

## DNS

To edit `/etc/resolv.conf` later, unlock it first, then lock it again:

    sudo chattr -i /etc/resolv.conf
    sudo nano /etc/resolv.conf
    sudo chattr +i /etc/resolv.conf

The script only locks the file when it is a real file with real nameservers in it (for example `nameserver 1.1.1.1` and `nameserver 8.8.8.8`). If it is a link to `systemd-resolved`, or points at `127.0.0.53` or `100.100.100.100`, the script leaves it alone and tells you.

## Notes
- **Older hand-made fix:** if you earlier installed `/usr/local/sbin/ts-route-fix.sh` with drop-ins under `/etc/systemd/system/tailscaled.service.d/`, it is no longer needed. Leaving it is harmless.
- **Tailscale key expiry:** by default Tailscale logs a device out after 180 days. For a remote or car node, open the Tailscale admin console, find the node, and choose **Disable key expiry**.
- **44Net gateway address:** the Endpoint is now a fixed IP. If the 44Net portal ever shows a different gateway IP, update `Endpoint =` in `wg0.conf`.
- **Power cuts (car nodes):** shut down with `sudo shutdown -h now` when you can. Pulling power on a running Pi can damage the SD card or SSD.
