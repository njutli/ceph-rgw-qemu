#!/bin/bash
set -euo pipefail

# ============================================================
# Start 3 QEMU VMs for Ceph RGW cluster
# Network: br1 bridge (172.16.1.0/24)
# Run: sudo bash start-vms.sh
# ============================================================

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
VM_DIR="${SCRIPT_DIR}/images"
BRIDGE="br1"

declare -A VM_IP
VM_IP[1]="172.16.1.101"
VM_IP[2]="172.16.1.102"
VM_IP[3]="172.16.1.103"

declare -A VM_MAC
VM_MAC[1]="52:54:00:12:35:01"
VM_MAC[2]="52:54:00:12:35:02"
VM_MAC[3]="52:54:00:12:35:03"

QEMU_MEM="3072"
QEMU_SMP="2"
QEMU_VNC_BASE=10

# ============================================================
# Pre-flight checks
# ============================================================

if ! command -v qemu-system-x86_64 &>/dev/null; then
    echo "ERROR: qemu-system-x86_64 not found. Run: sudo bash install.sh"
    exit 1
fi

if ! ip link show "${BRIDGE}" &>/dev/null; then
    echo "ERROR: Bridge ${BRIDGE} not found. Run: sudo bash setup-network.sh"
    exit 1
fi

for id in 1 2 3; do
    VM_IMG="${VM_DIR}/vm${id}.qcow2"
    VM_SEED="${VM_DIR}/vm${id}-seed.img"
    [ -f "${VM_IMG}" ] || { echo "ERROR: VM${id} image not found. Run: bash create-vms.sh"; exit 1; }
    [ -f "${VM_SEED}" ] || { echo "ERROR: VM${id} seed not found. Run: bash create-vms.sh"; exit 1; }
done

# ============================================================
# Restart bridge
# ============================================================
ip link set "${BRIDGE}" up 2>/dev/null || true
for tap in tap3 tap4 tap5; do
    ip link set "${tap}" up 2>/dev/null || true
done

# ============================================================
# Start VMs
# ============================================================

start_vm() {
    local id=$1
    local vm_img="${VM_DIR}/vm${id}.qcow2"
    local vm_seed="${VM_DIR}/vm${id}-seed.img"
    local tap="tap$((id + 2))"
    local vnc=$((QEMU_VNC_BASE + id - 1))
    local pidfile="${VM_DIR}/vm${id}.pid"
    local ssh_hp=$((2200 + id + 10))

    # Check if already running
    local oldpid
    oldpid=$(sudo cat "${pidfile}" 2>/dev/null) || true
    if [ -n "${oldpid}" ] && kill -0 "${oldpid}" 2>/dev/null; then
        echo "[warn] VM${id} is already running (pid ${oldpid})"
        return
    fi
    sudo rm -f "${pidfile}"

    echo ">>> Starting VM${id} (IP: ${VM_IP[$id]}, SSH: ${VM_IP[$id]}:22)..."

    sudo qemu-system-x86_64 \
        -name "ceph-vm${id}" \
        -machine type=q35,accel=kvm \
        -cpu host \
        -smp "${QEMU_SMP}" \
        -m "${QEMU_MEM}" \
        -drive file="${vm_img}",if=virtio,format=qcow2,discard=unmap \
        -drive file="${VM_DIR}/vm${id}-osd1.qcow2",if=virtio,format=qcow2 \
        -drive file="${VM_DIR}/vm${id}-osd2.qcow2",if=virtio,format=qcow2 \
        -drive file="${vm_seed}",if=virtio,format=raw,readonly=on \
        -netdev tap,id=net0,ifname="${tap}",script=no,downscript=no \
        -device virtio-net-pci,netdev=net0,mac="${VM_MAC[$id]}" \
        -netdev "user,id=net1,hostfwd=tcp::${ssh_hp}-:22" \
        -device virtio-net-pci,netdev=net1 \
        -audiodev none,id=audio0 \
        -display none \
        -vnc "127.0.0.1:${vnc}" \
        -pidfile "${pidfile}" \
        -daemonize \
        -monitor "unix:/tmp/ceph-vm${id}-monitor.sock,server,nowait" \
        -serial "file:/tmp/ceph-vm${id}-serial.log" 2>/dev/null

    sudo chown "${SUDO_USER:-$USER}:${SUDO_USER:-$USER}" "${pidfile}" 2>/dev/null || true
    echo "VM${id} started (pid $(sudo cat "${pidfile}" 2>/dev/null))"
}

echo "========================================"
echo "Starting Ceph RGW QEMU Cluster"
echo "========================================"
echo "VM1: ${VM_IP[1]} (MON+MGR+RGW+OSD) | SSH: ${VM_IP[1]}:22"
echo "VM2: ${VM_IP[2]} (MON+MGR+RGW+OSD) | SSH: ${VM_IP[2]}:22"
echo "VM3: ${VM_IP[3]} (MON+MGR+OSD)     | SSH: ${VM_IP[3]}:22"
echo "========================================"
echo ""

start_vm 1
start_vm 2
start_vm 3

echo ""
echo "=== All VMs launched ==="
echo "Waiting 120s for cloud-init (podman + cephadm install)..."
for ((i = 120; i > 0; i -= 10)); do
    printf "\r  %3ds remaining" "$i"
    sleep 10
done
printf "\r  done!                     \n"

echo ""
echo "=== VMs Status ==="
for id in 1 2 3; do
    if pgrep -f "qemu-system.*ceph-vm${id}" > /dev/null 2>&1; then
        echo "VM${id}: RUNNING"
    else
        echo "VM${id}: FAILED"
    fi
done

echo ""
echo "=== SSH Access (via bridge) ==="
echo "  ssh ubuntu@172.16.1.101  # VM1"
echo "  ssh ubuntu@172.16.1.102  # VM2"
echo "  ssh ubuntu@172.16.1.103  # VM3"
echo ""
echo "Default password: ubuntu"
echo ""
echo "=== Next Steps ==="
echo "  bash deploy-ceph.sh   # Deploy Ceph cluster"
