#!/usr/bin/env bash
# ==============================================================================
# 44Net (WireGuard) + Tailscale Coexistence & Mobile Resilience Setup [BETA]
# Designed for AllStarLink 3 (ASL3) / Debian / Raspberry Pi Nodes
# ==============================================================================

set -euo pipefail

WG_CONF="/etc/wireguard/wg0.conf"
OVERRIDE_DIR="/etc/systemd/system/wg-quick@wg0.service.d"
OVERRIDE_FILE="${OVERRIDE_DIR}/mobile-resilience.conf"

POSTUP_RULE="PostUp = ip rule del to 100.64.0.0/10 lookup 52 2>/dev/null || true; ip rule add to 100.64.0.0/10 lookup 52 priority 5000; ip rule del fwmark 0x80000/0xff0000 lookup main 2>/dev/null || true; ip rule add fwmark 0x80000/0xff0000 lookup main priority 4900"
PREDOWN_RULE="PreDown = ip rule del to 100.64.0.0/10 lookup 52 2>/dev/null || true; ip rule del fwmark 0x80000/0xff0000 lookup main 2>/dev/null || true"

if [[ $EUID -ne 0 ]]; then
  echo "Error: Please run this script with sudo (e.g., sudo bash $0)"
  exit 1
fi

echo "=== 44Net (WireGuard) + Tailscale Coexistence Setup [BETA] ==="
echo "NOTE: Beta test script - automatic backup of wg0.conf will be created first."

# 1. Verify WireGuard config exists (or create a generic template)
if [[ ! -f "$WG_CONF" ]]; then
  echo "No existing $WG_CONF found. Creating a blank template..."
  mkdir -p /etc/wireguard
  chmod 700 /etc/wireguard
  cat > "$WG_CONF" << 'EOF'
[Interface]
PrivateKey = YOUR_44NET_PRIVATE_KEY_HERE
Address = 44.x.x.x/24
MTU = 1280

[Peer]
PublicKey = YOUR_44NET_GATEWAY_PUBLIC_KEY_HERE
Endpoint = YOUR_44NET_GATEWAY_IP:44000
PersistentKeepalive = 15
AllowedIPs = 0.0.0.0/0
EOF
  chmod 600 "$WG_CONF"
  echo "Created template at $WG_CONF. Fill in your keys/IP and re-run this script."
  exit 0
fi

# 2. Backup existing wg0.conf
BACKUP_FILE="${WG_CONF}.bak.$(date +%Y%m%d-%H%M%S)"
cp -a "$WG_CONF" "$BACKUP_FILE"
echo "[1/4] Backed up existing config to $BACKUP_FILE"

# 3. Cleanly insert Tailscale routing & fwmark bypass rules under [Interface]
sed -i '/ip rule .* 100\.64\.0\.0\/10 lookup 52/d' "$WG_CONF"
sed -i '/ip rule .* 0x80000\/0xff0000 lookup main/d' "$WG_CONF"
awk -v postup="$POSTUP_RULE" -v predown="$PREDOWN_RULE" '
  /^\[Interface\]/ {
    print
    print postup
    print predown
    next
  }
  { print }
' "$WG_CONF" > "${WG_CONF}.tmp" && mv "${WG_CONF}.tmp" "$WG_CONF"
chmod 600 "$WG_CONF"
echo "[2/4] Added Tailscale routing & fwmark bypass rules to $WG_CONF"

# 4. Configure systemd drop-in for mobile hotspot / cellular resilience
mkdir -p "$OVERRIDE_DIR"
cat > "$OVERRIDE_FILE" << 'EOF'
[Unit]
After=network-online.target nss-lookup.target tailscaled.service
Wants=network-online.target nss-lookup.target

[Service]
Environment=WG_ENDPOINT_RESOLUTION_RETRIES=infinity
EOF
echo "[3/4] Configured systemd boot-order and infinite endpoint retry override"

# 5. Reload systemd, enable tailscaled & WireGuard, and restart cleanly
systemctl daemon-reload
systemctl enable tailscaled >/dev/null 2>&1 || true
systemctl enable wg-quick@wg0 >/dev/null 2>&1 || true

if systemctl is-active --quiet wg-quick@wg0; then
  systemctl restart wg-quick@wg0
  echo "[4/4] Restarted wg-quick@wg0 with updated routing rules"
else
  echo "[4/4] Enabled wg-quick@wg0 (start with: sudo systemctl start wg-quick@wg0)"
fi

if systemctl is-active --quiet tailscaled; then
  systemctl restart tailscaled
fi

echo ""
echo "Done! Verify routing rules with: ip rule show | grep -E '100\.64\.0\.0|0x80000'"
