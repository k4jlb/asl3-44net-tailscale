# Undo, backups and DNS

## Undo (the easy way)

```
sudo bash setup-44net-tailscale.sh --undo
```

```
sudo reboot
```

It puts back every hand-made tunnel file (for example `wg0.conf`) as it was before the first
run, removes the boot setting files (`mobile-resilience.conf` and the clock fix
`clock-fix.conf`), the web page tunnel helper (`90-asl3-44net-tailscale`) and its routing
rules, the IPv6 setting file and the DNS lock. It only removes files and locks the script
itself made; anything you made by hand is left alone. It does not need to know the tunnel's
name: it finds what it set up.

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
  overwritten. This is the one to go back to.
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
