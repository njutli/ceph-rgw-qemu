#!/bin/bash
set -euo pipefail

# ============================================================
# Install QEMU and dependencies for Ceph RGW cluster
# Reuses packages installed by tikv-qemu if already present.
# Run: sudo bash install.sh
# ============================================================

if [ "$(id -u)" -ne 0 ]; then
    echo "This script must be run as root. Use: sudo bash install.sh"
    exit 1
fi

# sudo strips proxy env vars by default, but WSL2 often requires a local proxy
if [ -z "${https_proxy:-}" ] && [ -n "${SUDO_USER:-}" ]; then
    user_home="/home/${SUDO_USER}"
    user_proxy=""
    user_noproxy=""
    for pid in $(pgrep -u "${SUDO_USER}" bash 2>/dev/null || true); do
        [ -z "${user_proxy}" ] && user_proxy=$(tr '\0' '\n' < "/proc/${pid}/environ" 2>/dev/null | grep '^https_proxy=' | cut -d= -f2- | head -1) || true
        [ -z "${user_noproxy}" ] && user_noproxy=$(tr '\0' '\n' < "/proc/${pid}/environ" 2>/dev/null | grep '^no_proxy=' | cut -d= -f2- | head -1) || true
        [ -n "${user_proxy}" ] && [ -n "${user_noproxy}" ] && break
    done
    if [ -n "${user_proxy}" ]; then
        export https_proxy="${user_proxy}" HTTPS_PROXY="${user_proxy}"
        export http_proxy="${user_proxy/#https/http}" HTTP_PROXY="${user_proxy/#https/http}"
        user_noproxy="${user_noproxy},archive.ubuntu.com,security.ubuntu.com,*.ubuntu.com,*.launchpad.net,*.docker.com"
        export no_proxy="${user_noproxy}" NO_PROXY="${user_noproxy}"
        echo ">>> Proxy detected: ${https_proxy}"
    fi
fi

if ! curl -s --connect-timeout 3 https://tiup-mirrors.pingcap.com > /dev/null 2>&1; then
    echo "WARNING: Cannot reach external sites. Retry with: sudo -E bash install.sh"
    exit 1
fi

echo ">>> Updating package index..."
apt-get update -y

# ------------------------------------------------------------------
# Package                         | Purpose
# ------------------------------------------------------------------
# qemu-system-x86                 | x86_64 QEMU 虚拟机主程序
# qemu-utils                      | qemu-img 磁盘工具
# cloud-image-utils               | cloud-localds，将 cloud-init 打包为 ISO
# cloud-init                      | VM 首次启动自动配置
# bridge-utils                    | brctl，管理 br1 网桥
# iproute2                        | ip 命令，创建 tap 设备/网桥
# openssh-client                  | SSH 客户端
# sshpass                         | 非交互式 SSH 密码认证
# socat                           | QEMU monitor socket 优雅关机 + 代理中继
# wget                            | 下载文件
# curl                            | HTTP 客户端
# jq                              | JSON 处理
# net-tools                       | 网络诊断工具
# ------------------------------------------------------------------
apt-get install -y \
    qemu-system-x86 \
    qemu-utils \
    cloud-image-utils \
    cloud-init \
    bridge-utils \
    iproute2 \
    openssh-client \
    sshpass \
    socat \
    wget \
    curl \
    jq \
    net-tools

if [ -n "${SUDO_USER:-}" ]; then
    usermod -a -G kvm "${SUDO_USER}" 2>/dev/null || true
fi

modprobe tun 2>/dev/null || true
modprobe tap 2>/dev/null || true

echo ""
echo "=== Installation complete ==="
echo "Next steps:"
echo "  1. Run: bash download-image.sh"
echo "  2. Run: sudo bash setup-network.sh"
echo "  3. Run: bash create-vms.sh"
echo "  4. Run: sudo bash start-vms.sh"
echo "  5. Run: bash deploy-ceph.sh"
