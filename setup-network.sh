#!/bin/bash
set -euo pipefail

# ============================================================
# Set up bridge + tap devices for Ceph inter-VM networking
# Creates: br1 (172.16.1.1/24) + tap3, tap4, tap5
# Also starts socat proxy relay for VM internet access.
# Run: sudo bash setup-network.sh
# ============================================================

if [ "$(id -u)" -ne 0 ]; then
    echo "This script must be run as root. Use: sudo bash setup-network.sh"
    exit 1
fi

BRIDGE="br1"
BRIDGE_IP="172.16.1.1"
SUBNET_MASK="24"
TAP_DEVICES=("tap3" "tap4" "tap5")

if [ -z "${SUDO_USER:-}" ]; then
    echo "ERROR: SUDO_USER not set. Run with: sudo bash setup-network.sh"
    exit 1
fi

# --- Load kernel modules ---
modprobe tun 2>/dev/null || true
modprobe tap 2>/dev/null || true
modprobe bridge 2>/dev/null || true

# --- Enable IP forwarding (make host a router) ---
sysctl -w net.ipv4.ip_forward=1 > /dev/null
sysctl -w net.ipv4.conf.all.forwarding=1 > /dev/null

# --- Create bridge ---
if ip link show "${BRIDGE}" &>/dev/null; then
    echo "[skip] Bridge ${BRIDGE} already exists."
else
    echo ">>> Creating bridge ${BRIDGE}..."
    ip link add name "${BRIDGE}" type bridge
    ip addr add "${BRIDGE_IP}/${SUBNET_MASK}" dev "${BRIDGE}"
    ip link set "${BRIDGE}" up
    echo "Bridge ${BRIDGE} created with IP ${BRIDGE_IP}/${SUBNET_MASK}"
fi

# --- Allow bridge traffic through iptables FORWARD ---
iptables -C FORWARD -i "${BRIDGE}" -j ACCEPT 2>/dev/null || \
    iptables -I FORWARD 1 -i "${BRIDGE}" -j ACCEPT
iptables -C FORWARD -o "${BRIDGE}" -j ACCEPT 2>/dev/null || \
    iptables -I FORWARD 1 -o "${BRIDGE}" -j ACCEPT

# --- Create tap devices ---
for tap in "${TAP_DEVICES[@]}"; do
    if ip link show "${tap}" &>/dev/null; then
        echo "[skip] Tap device ${tap} already exists."
    else
        echo ">>> Creating tap device ${tap}..."
        ip tuntap add dev "${tap}" mode tap user "${SUDO_USER}"
        ip link set "${tap}" up
    fi

    if ! bridge link show "${BRIDGE}" | grep -q "${tap}"; then
        echo ">>> Adding ${tap} to ${BRIDGE}..."
        ip link set "${tap}" master "${BRIDGE}"
    fi
done

# --- Proxy relay: socat on bridge IP forwards to host proxy ---
PROXY_RELAY_PORT=8889
PROXY_TARGET="127.0.0.1:7897"
pkill -f "socat.*${BRIDGE_IP}:${PROXY_RELAY_PORT}" 2>/dev/null || true
# Check if port already in use on bridge IP (maybe from tikv-qemu)
if ss -tlnp | grep -q "${BRIDGE_IP}:${PROXY_RELAY_PORT}"; then
    echo "[skip] Proxy relay already running on ${BRIDGE_IP}:${PROXY_RELAY_PORT}"
else
    if curl -s --connect-timeout 2 -x "${PROXY_TARGET}" http://httpbin.org/ip > /dev/null 2>&1; then
        nohup socat "TCP-LISTEN:${PROXY_RELAY_PORT},bind=${BRIDGE_IP},fork,reuseaddr" \
            "TCP:${PROXY_TARGET}" > /dev/null 2>&1 &
        echo "Proxy relay started: ${BRIDGE_IP}:${PROXY_RELAY_PORT} -> ${PROXY_TARGET}"
    else
        echo "[warn] Host proxy not reachable, skipping relay"
    fi
fi

# --- Enable systemd-resolved DNS on bridge for VM podman containers ---
# VM's podman sends DNS queries to the bridge gateway (172.16.1.1).
# Configure host's systemd-resolved to listen on that IP.
mkdir -p /etc/systemd/resolved.conf.d
cat > /etc/systemd/resolved.conf.d/ceph-bridge.conf << EOF
[Resolve]
DNSStubListenerExtra=${BRIDGE_IP}
EOF
systemctl restart systemd-resolved 2>/dev/null || true

echo ""
echo "=== Network setup complete ==="
echo "Bridge: ${BRIDGE} (${BRIDGE_IP}/${SUBNET_MASK})"
bridge link show "${BRIDGE}"
