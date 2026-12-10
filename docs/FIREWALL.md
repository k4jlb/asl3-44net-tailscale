# Firewall for your 44Net address (optional examples)

**The setup script does not do any of this.** It never sets up or changes a firewall.

**Easier way:** there is a separate, optional firewall script that does this for you, shows
the list of changes and asks once, backs up first and has a remove: see
[Step 4 (optional) in the README](../README.md#step-4-optional-firewall-for-your-44net-address).

The examples below are for doing it yourself by hand, if you prefer. Read each step before
you paste it.

Why bother: your 44Net address is **public**. Anyone on the internet can reach it, so only
AllStar (and EchoLink, if you use it) should be open there.

> [!WARNING]
> Do firewall changes **at the node or on your home network**, not over the 44Net address.
> A mistake can lock you out. Tailscale stays a safe way in, as long as you leave it open.

## Which firewall do I have?

ASL3 uses **firewalld**. Check that it is running (good: it says `running`):

```
sudo firewall-cmd --state
```

**Don't add a second firewall** (such as `ufw`) to an ASL3 node: two firewalls fight each other.

## A. Tunnel made by the AllStarLink web page (`wg44net`)

Nothing to type. Use the web page: open **44Net Connect**, set up its firewall zone
(`44NetConnect`), and open only AllStar (and EchoLink if you use it). Leave SSH, HTTP,
HTTPS, Cockpit and AMI (Node Control) **off** there.

Do **not** add `wg44net` to a firewall zone by hand: the web page does that itself each time
the tunnel starts.

## B. Tunnel made by hand (`wg0`), with firewalld

These are the steps from the AllStarLink manual (44Net Connect, advanced setup). If your
tunnel has another name, put it in place of `wg0`.

**1.** Make a zone for the 44Net address:

```
sudo firewall-cmd --permanent --new-zone=44NetConnect
```

(If it says the zone already exists, that is fine. Go on.)

**2.** Put the tunnel in that zone:

```
sudo firewall-cmd --permanent --zone=44NetConnect --add-interface=wg0
```

**3.** Open AllStar on it:

```
sudo firewall-cmd --permanent --zone=44NetConnect --add-service=iax2
```

(If it says the `iax2` service is not known, use this instead:)

```
sudo firewall-cmd --permanent --zone=44NetConnect --add-port=4569/udp
```

**4.** Only if you use EchoLink:

```
sudo firewall-cmd --permanent --zone=44NetConnect --add-service=echolink
```

(If it says the `echolink` service is not known, use this instead:)

```
sudo firewall-cmd --permanent --zone=44NetConnect --add-port=5198-5199/udp
```

**5.** Make it take effect (open connections stay up):

```
sudo firewall-cmd --reload
```

**6.** Check. Good: under `services` you see only `iax2` (and `echolink` if you added it),
and `interfaces` shows `wg0`:

```
sudo firewall-cmd --zone=44NetConnect --list-all
```

### To take it back out

> [!CAUTION]
> **🛑 DO NOT RUN NOW.** Only if you want to undo the steps above. Paste these one at a time:
>
> ```
> sudo firewall-cmd --permanent --zone=44NetConnect --remove-interface=wg0
> ```
>
> ```
> sudo firewall-cmd --reload
> ```

## Tailscale

Tailscale is only reachable from your own devices, so most people leave `tailscale0` in
the normal ASL3 zone (`allstarlink`), where SSH, web pages, Cockpit and Node Control (5038)
already work. Nothing to do.

## Check from the script

The script's check (section 4) shows which zone your 44Net address is in and warns if
anything more than AllStar, EchoLink or VOTER is open there. It only looks; it changes nothing.

```
sudo bash setup-44net-tailscale.sh --check
```
