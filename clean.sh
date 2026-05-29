#!/bin/bash
set -euo pipefail

# ============================================================
# Clean up all VM data (images, logs, temp files)
# ============================================================

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
VM_DIR="${SCRIPT_DIR}/images"

echo ">>> This will remove ALL VM data. Are you sure? (yes/no)"
read -r confirm
[ "$confirm" = "yes" ] || { echo "Aborted."; exit 0; }

bash "${SCRIPT_DIR}/stop-vms.sh" 2>/dev/null || true

echo ">>> Removing VM disk images..."
rm -f "${VM_DIR}/vm"{1,2,3}".qcow2" "${VM_DIR}/vm"{1,2,3}"-osd"{1,2}".qcow2"
rm -f "${VM_DIR}/vm"{1,2,3}"-seed.img"
rm -f "${VM_DIR}/vm"{1,2,3}".pid"
rm -f "${VM_DIR}/SHA256SUMS"

echo ">>> Cleanup complete."
echo "Base image NOT removed: ${VM_DIR}/noble-server-cloudimg-amd64.img"
