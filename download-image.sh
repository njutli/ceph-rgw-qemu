#!/bin/bash
set -euo pipefail

# ============================================================
# Reuse the Ubuntu 24.04 cloud image from tikv-qemu
# ============================================================

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
IMAGE_DIR="${SCRIPT_DIR}/images"
TIKV_IMG="/home/lilingfeng/demo/tikv-qemu/images/noble-server-cloudimg-amd64.img"
BASE_IMG="${IMAGE_DIR}/noble-server-cloudimg-amd64.img"

mkdir -p "${IMAGE_DIR}"

if [ -f "${BASE_IMG}" ]; then
    echo "[skip] Base image already exists."
    exit 0
fi

if [ -f "${TIKV_IMG}" ]; then
    echo ">>> Linking base image from tikv-qemu..."
    ln "${TIKV_IMG}" "${BASE_IMG}"
    echo "Base image ready (shared with tikv-qemu)."
else
    echo "ERROR: Base image not found at ${TIKV_IMG}"
    echo "       Run tikv-qemu/download-image.sh first, or download manually:"
    echo "       wget https://cloud-images.ubuntu.com/noble/current/noble-server-cloudimg-amd64.img -O ${BASE_IMG}"
    exit 1
fi
