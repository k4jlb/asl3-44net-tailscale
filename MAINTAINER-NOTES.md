# Maintainer notes (for K4JLB): how to publish an update

Do these every time `setup-44net-tailscale.sh` changes.

1. Get the new script from Claude and try it on a test node first. Check:

   ```
   sudo bash setup-44net-tailscale.sh --check
   ```

   Run it:

   ```
   sudo bash setup-44net-tailscale.sh
   ```

   Reboot, then run the check again.

2. In the script, the line `SCRIPT_VERSION="..."` near the top must have the new number.
3. On GitHub, upload the new `setup-44net-tailscale.sh` (**Add file > Upload files**),
   write a short note in the "Commit message" box, and click **Commit changes**.
4. In `README.md` (Step 3), replace the fingerprint line with the new one and the version number
   at the top. Get the new fingerprint with:

   ```
   sha256sum setup-44net-tailscale.sh
   ```

5. In `CHANGELOG.md`, add a dated entry at the top saying what changed.
   Also update the short "What is new" list in the README's green "What is new and how to
   update" section (Check Node's NEWER VERSION line links there).
6. Check GitHub really serves the new file (the part after `?` skips GitHub's held copy).
   The line it prints must equal the fingerprint in README.md:

   ```
   curl -fsSL "https://raw.githubusercontent.com/k4jlb/asl3-44net-tailscale/main/setup-44net-tailscale.sh?x=$(date +%s)" | sha256sum
   ```

7. Run the upgrade and fresh-install tests on a throw-away Linux box (never on a node).
   They set up a fake node with every older version (and one set up by hand), run the new
   script over it twice, then `--undo`, and also try brand-new installs:

   ```
   sudo bash tests/test-setup-upgrade.sh
   ```

   And the firewall question at the end of setup (no root needed):

   ```
   bash tests/test-firewall-offer.sh
   ```

8. LAST: change `VERSION` to the new number (digits and dots only, one line, for example `1.0.1`).

Never put a node number, call sign, key, password or address of your own in any of these files.

## The optional firewall script (`firewall-44net.sh`)

It is separate from the main script and has its own version (`SCRIPT_VERSION` near its top)
and its own fingerprint line in README.md (Step 4). The `VERSION` file is for the main
script only. When `firewall-44net.sh` changes: update its fingerprint in README.md, add a
CHANGELOG entry, and run the tests on a throw-away Linux box (never on a node). They need
root, socat, and for those parts ufw and firewalld:

```
sudo bash tests/test-firewall-44net.sh
```

## The optional Check Node script (`check-node.sh`)

It now lives in its own repository, `k4jlb/asl3-check-node`. The one here is only a **copy** for older
links: make changes there, then copy `check-node.sh` and `tests/test-check-node.sh` here unchanged.

It is separate, with its own version (`SCRIPT_VERSION` near its top) and its own fingerprint
line in `docs/MORE-DETAILS.md` (the "Check Node in detail" section). It only looks; it must
never change anything. When it changes: update its fingerprint there, add a CHANGELOG entry, and run its
tests on any Linux box (they fake a node; nothing real is touched):

```
sudo bash tests/test-check-node.sh
```

Nodes see a red **NEWER VERSION** line in Check Node when the number on GitHub is higher:
the `VERSION` file (compared with the setup script on the node) and `SCRIPT_VERSION` in
`check-node.sh` (keep that line within the first lines of the file; the check reads only
the first 4 KB). So bump the number whenever a script changes, and change `VERSION` last.

## The cold-boot clock helper (`asl3-clock-sync`)

Written by `setup-44net-tailscale.sh` (function `write_clock_sync`). The same three files are
also given out as a stand-alone paste-in add-on, so keep them the same. Its tests run on any
Linux box, no root, and touch nothing real:

```
bash tests/test-clock-sync.sh
```
