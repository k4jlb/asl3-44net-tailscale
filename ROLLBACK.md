# Undo, backups and DNS

## Undo (the easy way)

```
sudo bash setup-44net-tailscale.sh --undo
```

```
sudo reboot
```

It puts back the `wg0.conf` you had before the first run, removes the boot setting
files (`mobile-resilience.conf` and the clock fix `clock-fix.conf`), the IPv6 setting file and
the DNS lock, and moves Tailscale back to the `allstarlink` firewall zone. It only removes
files and locks the script itself made; anything you made by hand is left alone.

It leaves these in place on purpose, because they protect the node:

- `wg0` stays in the `44net` firewall zone (only AllStar open on your public 44Net address).
- IPv6 stays off on your saved Wi-Fi / Ethernet connections.
- Tailscale keeps `--accept-dns=false`.

## Undo by hand

The same thing, each line on its own:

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

```
sudo rm -f /etc/sysctl.d/90-asl3-disable-ipv6.conf
```

```
sudo chattr -i /etc/resolv.conf
```

```
sudo rm -f /etc/NetworkManager/conf.d/90-asl3-dns-none.conf
```

```
sudo firewall-cmd --permanent --zone=allstarlink --change-interface=tailscale0
```

```
sudo firewall-cmd --reload
```

```
sudo reboot
```

## Backup files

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

The script only locks the file when it is a real file with real nameservers in it
(for example `nameserver 1.1.1.1` and `nameserver 8.8.8.8`). If it is a link to
`systemd-resolved`, or points at `127.0.0.53` or `100.100.100.100`, the script leaves
it alone and tells you.
