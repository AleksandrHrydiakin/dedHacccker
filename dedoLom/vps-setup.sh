#!/bin/bash
# Run this on your VPS to configure SSH for reverse tunnel access
# Usage: bash vps-setup.sh [remote_port]

REMOTE_PORT=${1:-8443}

echo "=== VPS Setup for Remote File Access ==="

# Enable GatewayPorts so the tunnel is accessible from outside
SSHD_CONFIG="/etc/ssh/sshd_config"

if ! grep -q "^GatewayPorts yes" "$SSHD_CONFIG" 2>/dev/null; then
    echo "Enabling GatewayPorts in sshd_config..."
    # Remove any existing GatewayPorts line
    sudo sed -i '/^#\?GatewayPorts/d' "$SSHD_CONFIG"
    echo "GatewayPorts yes" | sudo tee -a "$SSHD_CONFIG" > /dev/null
    echo "[OK] GatewayPorts enabled"
    echo "Restarting sshd..."
    sudo systemctl restart sshd
    echo "[OK] sshd restarted"
else
    echo "[OK] GatewayPorts already enabled"
fi

# Firewall: allow the remote port
if command -v ufw &>/dev/null; then
    sudo ufw allow "$REMOTE_PORT/tcp"
    echo "[OK] UFW: port $REMOTE_PORT opened"
elif command -v firewall-cmd &>/dev/null; then
    sudo firewall-cmd --permanent --add-port="$REMOTE_PORT/tcp"
    sudo firewall-cmd --reload
    echo "[OK] firewalld: port $REMOTE_PORT opened"
else
    echo "[!] No firewall tool found. Make sure port $REMOTE_PORT is open."
fi

echo ""
echo "=== Done ==="
echo "Port $REMOTE_PORT will be used for the reverse tunnel."
echo ""
echo "Next steps:"
echo "1. Add the Windows machine's public key to ~/.ssh/authorized_keys"
echo "2. Edit config.json on the Windows machine with this VPS's IP/domain"
echo "3. Run install.ps1 as Administrator on the Windows machine"
