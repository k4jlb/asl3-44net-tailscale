# Undo, backups and DNS

> [!CAUTION]
> **🛑 DO NOT RUN NOW. Most commands on this page undo or change something. Use them only
> when you really want to undo. To install, go back to the [README](README.md).**

## Undo (the easy way)

```
sudo bash setup-44net-tailscale.sh --undo
```

```
sudo reboot
```

> [!WARNING]
> **After the reboot, Tailscale may not work while 44Net is on.** Before you reboot, make sure you
> can reach the node another way (at the node, or over your home network).

It puts back every hand-made tunnel file (for example `wg0.conf`) as it was before the first
run. **If you changed the tunnel since then** (new address, keys or server), it does not bring
the old one back: it only takes the script's own lines out and keeps your present tunnel
(version 2.3.1 and newer). The routing rules stay active until you reboot, so a Tailscale login
is not cut while you undo. It also removes the boot setting files (`mobile-resilience.conf` and the clock fix
`clock-fix.conf`), the web page tunnel helper (`90-asl3-44net-tailscale`) and its routing
rules, the cold-boot clock helper (`asl3-clock-sync`, its boot file and the extra time
servers), the IPv6 setting file and the DNS lock. It only removes files and locks the script
itself made; anything you made by hand is left alone. If the script replaced a file of your
own (for example a clock fix you pasted in by hand), it kept a copy in
`/var/lib/asl3-44net-tailscale/saved/` first, and undo puts your copy back (version 2.2.0 and
newer). It does not need to know the tunnel's name: it finds what it set up.

Your firewall is not touched (version 2.0.0 and newer never change it). If an older version
moved `tailscale0` into a zone called `tailnet`, undo moves it back to where it was before.

It leaves these in place on purpose:

- Your firewall, whatever it is.
- IPv6 stays off on your saved Wi-Fi / Ethernet connections.
- Tailscale keeps `--accept-dns=false`.

## Undo by hand

Do only the part for your kind of tunnel, then the part for everyone.

### Hand-made tunnel

Put your tunnel's name in place of `wg0` if it is different.

First see if the saved file is still the same tunnel:

```
sudo grep -E "^(Address|Endpoint)" /etc/wireguard/wg0.conf /etc/wireguard/wg0.conf.before-setup
```

**The `Address` lines are different?** Then the saved file is an **old tunnel**. Do **not** copy it
back. Skip the next box, and use the script's own `--undo` above.

```
sudo cp -a /etc/wireguard/wg0.conf.before-setup /etc/wireguard/wg0.conf
```

```
sudo rm -f /etc/systemd/system/wg-quick@wg0.service.d/mobile-resilience.conf
```

```
sudo rm -f /etc/systemd/system/wg-quick@wg0.service.d/clock-fix.conf
```

```
sudo systemctl daemon-reload
```

### Web page tunnel (wg44net)

```
sudo rm -f /etc/NetworkManager/dispatcher.d/90-asl3-44net-tailscale
```

(The routing rules go away at the reboot below.)

### Everyone

```
sudo systemctl disable asl3-clock-sync
```

```
sudo rm -f /usr/local/sbin/asl3-clock-sync /etc/systemd/system/asl3-clock-sync.service /etc/systemd/timesyncd.conf.d/90-asl3-clock.conf
```

```
sudo systemctl daemon-reload
```

```
sudo rm -f /etc/sysctl.d/90-asl3-disable-ipv6.conf
```

```
sudo chattr -i /etc/resolv.conf
```

```
sudo rm -f /etc/NetworkManager/conf.d/90-asl3-dns-none.conf
```

Only if an older version (before 2.0.0) moved `tailscale0` to the `tailnet` zone:

```
sudo firewall-cmd --permanent --zone=allstarlink --change-interface=tailscale0
```

```
sudo firewall-cmd --reload
```

Then:

```
sudo reboot
```

## Backup files

Hand-made tunnels only (the web page tunnel's settings are never changed, so there is
nothing to back up). The names below are for `wg0`; another tunnel name works the same way.

- `/etc/wireguard/wg0.conf.before-setup` is written once, on the first run, and never
  overwritten. If you changed your 44Net tunnel after that run, this is still the **old** tunnel.
- Each run that changes `wg0.conf` also keeps a dated copy, `wg0.conf.bak.DATE-TIME`.

The folder is for root only, so `sudo` is needed even to list it:

```
sudo ls -l /etc/wireguard/
```

## IPv6 back on

First see the names of your saved connections:

```
nmcli connection show
```

Then, for each one, put its name in place of NAME:

```
sudo nmcli connection modify "NAME" ipv6.method auto
```

## DNS

To edit `/etc/resolv.conf` later, unlock it, edit, and lock it again:

```
sudo chattr -i /etc/resolv.conf
```

```
sudo nano /etc/resolv.conf
```

```
sudo chattr +i /etc/resolv.conf
```

The script only locks the file when it is a real file and every nameserver in it is a
public DNS server (1.1.1.1, 1.0.0.1, 8.8.8.8, 8.8.4.4, 9.9.9.9, 149.112.112.112,
208.67.222.222 or 208.67.220.220). If it is a link, or lists anything else (a home router
such as 192.168.1.1, `127.0.0.53` or `100.100.100.100`), the script leaves it alone and
tells you. A home router address does not exist on a phone hotspot, so locking it in would
leave a car node with no DNS. To have it locked, put only public servers in the file
(for example `nameserver 1.1.1.1` and `nameserver 8.8.8.8`) and run the script again.

## Firewall script (`firewall-44net.sh`)

The optional firewall script is separate from the main script and has its own backup and
remove. The main script's `--undo` does **not** touch it, and this does not touch the main
script's changes.

> [!CAUTION]
> **🛑 DO NOT RUN NOW. Only if you want to take back what the firewall script added. It shows
> the list of what it will undo and asks first:**
>
> ```
> sudo bash firewall-44net.sh --undo
> ```

It takes back only what the firewall script itself added (each change is written down in
`/var/lib/asl3-44net-firewall/undo-commands` as it is made). Your own rules are not touched.

**Backup:** before its first change it saves your firewall settings to a dated folder in
`/var/backups/asl3-44net-firewall/`. Root only, so `sudo` is needed to list it:

```
sudo ls -l /var/backups/asl3-44net-firewall/
```

What is in it, depending on your firewall: `etc-firewalld.tgz` (a copy of `/etc/firewalld`),
`etc-ufw.tgz` (a copy of `/etc/ufw`), `nft-ruleset.txt` and `iptables-save.txt` (the rules
that were loaded at that moment).

What the firewall script can add, so you know what to look for:

- **firewalld:** a zone `44NetConnect` with the tunnel in it, and AllStar (plus EchoLink or
  VOTER if you chose them) let in there. Anything extra it closed on that zone is put back.
- **ufw:** rules marked `asl3-44net-firewall` for the tunnel.
- **nftables / iptables:** its own table `asl3_44net_fw` or chain `ASL3_44NET`, the helper
  `/usr/local/sbin/asl3-44net-firewall-rules` and the boot service
  `asl3-44net-firewall.service`.
