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
the DNS lock, and moves Tailscale back to the firewall zone it was in before (or to
`allstarlink` if the script did not record one). It only removes
files and locks the script itself made; anything you made by hand is left alone.

It leaves these in place on purpose, because they protect the node:

- `wg0` stays in its own firewall zone (`44net`, or the one it already had). To see what is
  open there (put your zone name in place of `44net` if it is different):

  ```
  sudo firewall-cmd --zone=44net --list-all
  ```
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

The script only locks the file when it is a real file and every nameserver in it is a
public DNS server (1.1.1.1, 1.0.0.1, 8.8.8.8, 8.8.4.4, 9.9.9.9, 149.112.112.112,
208.67.222.222 or 208.67.220.220). If it is a link, or lists anything else (a home router
such as 192.168.1.1, `127.0.0.53` or `100.100.100.100`), the script leaves it alone and
tells you. A home router address does not exist on a phone hotspot, so locking it in would
leave a car node with no DNS. To have it locked, put only public servers in the file
(for example `nameserver 1.1.1.1` and `nameserver 8.8.8.8`) and run the script again.
