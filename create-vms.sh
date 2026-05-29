#!/bin/bash
set -euo pipefail

# ============================================================
# Create 3 VM disk images for Ceph RGW cluster.
# Each VM has a root disk (COW from base) + 2 OSD data disks.
# ============================================================

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
BASE_IMG="${SCRIPT_DIR}/images/noble-server-cloudimg-amd64.img"
CLOUD_INIT_DIR="${SCRIPT_DIR}/cloud-init"
VM_DIR="${SCRIPT_DIR}/images"

if [ ! -f "${BASE_IMG}" ]; then
    echo "ERROR: Base image not found: ${BASE_IMG}"
    echo "       Run download-image.sh first."
    exit 1
fi

echo ">>> Creating VM disk images..."

for id in 1 2 3; do
    VM_IMG="${VM_DIR}/vm${id}.qcow2"

    if [ -f "${VM_IMG}" ]; then
        echo "[skip] VM${id} root disk already exists"
    else
        echo ">>> Creating VM${id} root disk..."
        qemu-img create -f qcow2 -b "${BASE_IMG}" -F qcow2 "${VM_IMG}" 15G
    fi

    # Two OSD data disks per VM (each 10GB, no backing file)
    for osd in 1 2; do
        DATA_IMG="${VM_DIR}/vm${id}-osd${osd}.qcow2"
        if [ -f "${DATA_IMG}" ]; then
            echo "[skip] VM${id} OSD${osd} disk already exists"
        else
            echo ">>> Creating VM${id} OSD${osd} data disk (10G)..."
            qemu-img create -f qcow2 "${DATA_IMG}" 10G
        fi
    done

    echo ">>> Creating cloud-init ISO for VM${id}..."
    cloud-localds \
        "${VM_DIR}/vm${id}-seed.img" \
        "${CLOUD_INIT_DIR}/vm${id}-user-data" \
        "${CLOUD_INIT_DIR}/vm${id}-meta-data"
done

echo ""
echo "=== VM images created ==="
ls -lh "${VM_DIR}"/vm[123].qcow2 "${VM_DIR}"/vm[123]-osd[12].qcow2 "${VM_DIR}"/vm[123]-seed.img
