#!/bin/bash
set -euo pipefail

# ============================================================
# Deploy Ceph RGW cluster using cephadm
# Prerequisites: VMs running (sudo bash start-vms.sh)
# ============================================================

declare -A VM_IP
VM_IP[1]="172.16.1.101"
VM_IP[2]="172.16.1.102"
VM_IP[3]="172.16.1.103"

SSH_USER="ubuntu"
SSH_PASS="ubuntu"

ssh_vm() {
    local ip=$1; shift
    sshpass -p "${SSH_PASS}" ssh -o StrictHostKeyChecking=no -o ConnectTimeout=10 "${SSH_USER}@${ip}" "$@"
}

# ============================================================
# Pre-flight checks
# ============================================================

echo "========================================"
echo "Ceph RGW Cluster Deployment (cephadm)"
echo "========================================"

for id in 1 2 3; do
    pgrep -f "qemu-system.*ceph-vm${id}" > /dev/null 2>&1 || {
        echo "ERROR: VM${id} not running. Run: sudo bash start-vms.sh"; exit 1; }
done

for ip in 172.16.1.101 172.16.1.102 172.16.1.103; do
    for i in $(seq 1 30); do
        if sshpass -p "${SSH_PASS}" ssh -o StrictHostKeyChecking=no -o ConnectTimeout=3 "${SSH_USER}@${ip}" "echo ok" 2>/dev/null; then
            echo "  ${ip}: ready"; break
        fi
        sleep 2
    done
done

# ============================================================
# Step 1: Bootstrap Ceph on VM1
# ============================================================

echo ""
echo ">>> Step 1: Installing cephadm and bootstrapping on VM1..."

ssh_vm "${VM_IP[1]}" "
    source /etc/profile.d/ceph-proxy.sh 2>/dev/null || true

    # Install cephadm + podman from Ubuntu repos (pulls Squid 19.x)
    if ! command -v cephadm &>/dev/null; then
        sudo rm -f /etc/apt/sources.list.d/devel:kubic:libcontainers:stable.list 2>/dev/null || true
        sudo -E apt-get update -qq 2>/dev/null || true
        for attempt in 1 2 3; do
            sudo -E apt-get install -y --fix-missing cephadm ceph-common podman && break
            sleep 3
        done
        sudo -E apt-get --fix-broken install -y || true
        command -v cephadm &>/dev/null || { echo 'ERROR: cephadm install failed'; exit 1; }
    fi

    # Use podman, not docker
    sudo systemctl stop docker docker.socket 2>/dev/null || true
    sudo systemctl disable docker docker.socket 2>/dev/null || true

    # Fix cephadm 19.2.3 bug on Ubuntu 24.04
    sudo sed -i 's/raise RuntimeError.*get_version.*first/return (0, 0, 0)/' /usr/lib/python3/dist-packages/cephadmlib/container_engines.py 2>/dev/null || true

    # DNS via bridge gateway (podman containers need it to resolve quay.io)
    echo 'nameserver 172.16.1.1' | sudo tee /etc/resolv.conf
    sudo chattr +i /etc/resolv.conf 2>/dev/null || true

    # Proxy for podman to pull container images
    export HTTPS_PROXY=http://172.16.1.1:8889 https_proxy=http://172.16.1.1:8889
    export HTTP_PROXY=http://172.16.1.1:8889 http_proxy=http://172.16.1.1:8889

    # Pre-pull Ceph image (cephadm bootstrap needs it)
    if ! sudo podman image exists quay.io/ceph/ceph:v19 2>/dev/null; then
        echo 'Pulling Ceph container image...'
        sudo -E podman pull quay.io/ceph/ceph:v19 || { echo 'ERROR: image pull failed'; exit 1; }
    fi

    # Enable root SSH (cephadm SSHs as root to manage other nodes)
    sudo sed -i 's/^#*PermitRootLogin.*/PermitRootLogin yes/' /etc/ssh/sshd_config
    sudo systemctl restart ssh

    if [ -d /etc/ceph ] && [ -f /etc/ceph/ceph.conf ]; then
        echo 'Ceph already bootstrapped, skipping.'
    else
        sudo -E cephadm bootstrap \
            --mon-ip ${VM_IP[1]} \
            --allow-fqdn-hostname \
            --skip-prepare-host \
            --skip-dashboard \
            --skip-monitoring-stack 2>&1 | grep -v 'Inferring\|Using ceph\|quay.io' || true
        echo 'Bootstrap complete.'
    fi
"

# Copy admin config to host (via sudo cat since files are root-owned)
ssh_vm "${VM_IP[1]}" "sudo cat /etc/ceph/ceph.conf" > /tmp/ceph.conf 2>/dev/null || true
ssh_vm "${VM_IP[1]}" "sudo cat /etc/ceph/ceph.client.admin.keyring" > /tmp/ceph.client.admin.keyring 2>/dev/null || true
ssh_vm "${VM_IP[1]}" "sudo cat /etc/ceph/ceph.pub" > /tmp/ceph.pub 2>/dev/null || true

echo "Bootstrap done."

# ============================================================
# Step 2: Prepare VM2 + VM3 (DNS, podman, root SSH)
# ============================================================

echo ""
echo ">>> Step 2: Preparing VM2 and VM3..."

for id in 2 3; do
    ip="${VM_IP[$id]}"
    echo ">>> Configuring ${ip}..."
    ssh_vm "${ip}" "
        source /etc/profile.d/ceph-proxy.sh 2>/dev/null || true

        # Podman (if not already installed)
        if ! command -v podman &>/dev/null; then
            sudo -E apt-get update -qq 2>/dev/null || true
            sudo -E apt-get install -y podman 2>/dev/null || true
        fi
        sudo systemctl stop docker docker.socket 2>/dev/null || true
        sudo systemctl disable docker docker.socket 2>/dev/null || true

        # Cephadm bug fix
        sudo sed -i 's/raise RuntimeError.*get_version.*first/return (0, 0, 0)/' /usr/lib/python3/dist-packages/cephadmlib/container_engines.py 2>/dev/null || true

        # DNS
        echo 'nameserver 172.16.1.1' | sudo tee /etc/resolv.conf
        sudo chattr +i /etc/resolv.conf 2>/dev/null || true

        # Proxy for podman
        export HTTPS_PROXY=http://172.16.1.1:8889 https_proxy=http://172.16.1.1:8889
        export HTTP_PROXY=http://172.16.1.1:8889 http_proxy=http://172.16.1.1:8889

        # Pre-pull Ceph image
        if ! sudo podman image exists quay.io/ceph/ceph:v19 2>/dev/null; then
            echo '  Pulling Ceph image...'
            sudo -E podman pull quay.io/ceph/ceph:v19 2>&1 | tail -1
        fi

        # Root SSH (cephadm needs root access)
        sudo sed -i 's/^#*PermitRootLogin.*/PermitRootLogin yes/' /etc/ssh/sshd_config
        sudo systemctl restart ssh
    "
    echo "  ${ip} configured."
done

# ============================================================
# Step 3: Distribute cephadm SSH key and add hosts
# ============================================================

echo ""
echo ">>> Step 3: Adding VM2 and VM3 as Ceph hosts..."

# Install cephadm SSH pubkey to root@VM2 and root@VM3
for id in 2 3; do
    ip="${VM_IP[$id]}"
    ssh_vm "${ip}" "
        sudo mkdir -p /root/.ssh
        sudo chmod 700 /root/.ssh /root
    " 2>/dev/null
    sshpass -p "${SSH_PASS}" scp -o StrictHostKeyChecking=no /tmp/ceph.pub "${SSH_USER}@${ip}:/tmp/ceph.pub" 2>/dev/null || true
    ssh_vm "${ip}" "
        sudo cp /tmp/ceph.pub /root/.ssh/authorized_keys
        sudo chmod 600 /root/.ssh/authorized_keys
        sudo chown root:root /root/.ssh /root/.ssh/authorized_keys /root
    " 2>/dev/null
done

# Add hosts to Ceph cluster
for id in 2 3; do
    ip="${VM_IP[$id]}"
    hostname="ceph-vm${id}"
    ssh_vm "${VM_IP[1]}" "
        source /etc/profile.d/ceph-proxy.sh 2>/dev/null || true
        sudo cephadm shell -- ceph orch host add ${hostname} ${ip} 2>/dev/null || true
        sudo cephadm shell -- ceph orch host label add ${hostname} _admin 2>/dev/null || true
    "
    echo "  ${hostname} added."
done

echo "Waiting for MON+MGR on VM2/VM3 to start (30s)..."
sleep 30

# ============================================================
# Step 4: Deploy OSDs
# ============================================================

echo ""
echo ">>> Step 4: Deploying OSDs (6 total, EC 4+2)..."

ssh_vm "${VM_IP[1]}" "
    source /etc/profile.d/ceph-proxy.sh 2>/dev/null || true

    # Wait for all hosts to be online
    for i in 1 2 3 4 5; do
        online=\$(sudo cephadm shell -- ceph orch host ls 2>/dev/null | grep -c '172.16')
        [ \$online -eq 3 ] && break
        echo '  Waiting for hosts...'
        sleep 10
    done

    # Zap existing partitions on OSD disks
    for host in ceph-vm1 ceph-vm2 ceph-vm3; do
        for dev in /dev/vdb /dev/vdc; do
            sudo cephadm shell -- ceph orch device zap \${host} \${dev} --force 2>/dev/null || true
        done
    done

    # Deploy 2 OSDs per host (6 total)
    created=0
    for host in ceph-vm1 ceph-vm2 ceph-vm3; do
        for dev in /dev/vdb /dev/vdc; do
            echo \"  Deploying OSD on \${host}:\${dev}...\"
            if sudo cephadm shell -- ceph orch daemon add osd \${host}:\${dev} 2>/dev/null; then
                created=\$((created + 1))
            fi
        done
    done
    echo \"  Total OSDs created: \$created\"
"

echo "Waiting for OSDs to come up (90s)..."
sleep 90

ssh_vm "${VM_IP[1]}" "
    source /etc/profile.d/ceph-proxy.sh 2>/dev/null || true
    echo 'OSD status:'
    sudo cephadm shell -- ceph osd stat 2>/dev/null
    sudo cephadm shell -- ceph osd tree 2>/dev/null
"

# ============================================================
# Step 5: Create EC 4+2 pool
# ============================================================

echo ""
echo ">>> Step 5: Creating EC 4+2 pool..."

ssh_vm "${VM_IP[1]}" "
    source /etc/profile.d/ceph-proxy.sh 2>/dev/null || true
    # EC profile: k=4 data chunks + m=2 parity chunks, OSD-level failure domain
    sudo cephadm shell -- ceph osd erasure-code-profile set ec42-profile k=4 m=2 crush-failure-domain=osd 2>/dev/null || true
    # Create pool using the EC profile
    sudo cephadm shell -- ceph osd pool create default.rgw.buckets.data erasure ec42-profile 2>/dev/null || true
    # RGW needs this to write to the pool
    sudo cephadm shell -- ceph osd pool application enable default.rgw.buckets.data rgw 2>/dev/null || true
    echo 'EC pool created.'
    sudo cephadm shell -- ceph osd pool ls detail 2>/dev/null
"

# ============================================================
# Step 6: Deploy RGW
# ============================================================

echo ""
echo ">>> Step 6: Deploying RGW service..."

ssh_vm "${VM_IP[1]}" "
    source /etc/profile.d/ceph-proxy.sh 2>/dev/null || true
    sudo cephadm shell -- ceph orch apply rgw myrgw --placement='ceph-vm1 ceph-vm2' 2>/dev/null || true
"

echo "Waiting for RGW to start (30s)..."
sleep 30

ssh_vm "${VM_IP[1]}" "
    source /etc/profile.d/ceph-proxy.sh 2>/dev/null || true
    sudo cephadm shell -- ceph orch ps --daemon-type rgw 2>/dev/null
"

# ============================================================
# Step 7: Create RGW user for JuiceFS
# ============================================================

echo ""
echo ">>> Step 7: Creating RGW user for JuiceFS..."

USER_INFO=$(ssh_vm "${VM_IP[1]}" "
    source /etc/profile.d/ceph-proxy.sh 2>/dev/null || true
    sudo radosgw-admin user create --uid=juicefs --display-name='JuiceFS' 2>/dev/null || \
    sudo radosgw-admin user info --uid=juicefs 2>/dev/null
" 2>/dev/null)

ACCESS_KEY=$(echo "${USER_INFO}" | grep -o '"access_key": *"[^"]*"' | cut -d'"' -f4)
SECRET_KEY=$(echo "${USER_INFO}" | grep -o '"secret_key": *"[^"]*"' | cut -d'"' -f4)

echo ""
echo "========================================"
echo "Ceph RGW Deployment Complete!"
echo "========================================"
echo ""
echo "RGW Endpoint: http://${VM_IP[1]}:8000"
echo "              http://${VM_IP[2]}:8000"
echo ""
if [ -n "${ACCESS_KEY:-}" ] && [ -n "${SECRET_KEY:-}" ]; then
    echo "JuiceFS credentials:"
    echo "  Access Key: ${ACCESS_KEY}"
    echo "  Secret Key: ${SECRET_KEY}"
else
    echo "RGW user info (run on VM1 to check):"
    echo "  ssh ubuntu@${VM_IP[1]}"
    echo "  sudo radosgw-admin user info --uid=juicefs"
fi
echo ""
echo "Ceph status: ssh ubuntu@${VM_IP[1]} 'sudo ceph status'"
