# Ceph RGW Cluster on WSL with QEMU VMs

在 WSL2 上通过 3 个 QEMU 虚拟机部署 Ceph 对象存储网关（RGW），为 JuiceFS 提供数据存储。

## 架构

```
br1 Bridge (172.16.1.0/24)
  │
  ├─ VM1: ceph-vm1 (172.16.1.101)  3GB RAM, podman + cephadm
  │    └─ 容器:  MON + MGR + RGW + 2 × OSD (10G each, xfs)
  │
  ├─ VM2: ceph-vm2 (172.16.1.102)  3GB RAM, podman + cephadm
  │    └─ 容器:  MON + MGR + RGW + 2 × OSD (10G each, xfs)
  │
  └─ VM3: ceph-vm3 (172.16.1.103)  3GB RAM, podman + cephadm
       └─ 容器:  MON + MGR + 2 × OSD (10G each, xfs)

所有 Ceph 服务均以 podman 容器运行，cephadm 统一管理。
VM 上仅安装 podman + cephadm 两个工具，无 Ceph 系统包。
```

## 存储规格

| 指标 | 值 |
|------|---|
| 冗余模式 | EC 4+2（4 数据 + 2 校验） |
| 故障域 | OSD 级别（任意 2 个 OSD 故障不丢数据） |
| 裸容量 | 3VM × 2 OSD × 10G = 60G |
| 可用容量 | 60G × 4/6 = 40G（66.7%） |
| 部署工具 | cephadm（Reef 版本，容器化） |
| 容器引擎 | podman |

## 前置要求

- WSL2 (kernel 5.x+)
- 至少 12GB 可用内存（仅 Ceph VM 占 9GB）
- sudo 权限，KVM 加速可用
- 已部署 tikv-qemu（基础镜像共享）

## 快速开始

### 1. 安装依赖

```bash
cd ceph-rgw-qemu
sudo bash install.sh
```

如果已按 tikv-qemu 部署过，大部分依赖已存在，本步可跳过。

### 2. 获取基础镜像

```bash
bash download-image.sh
```

从 tikv-qemu 硬链接 Ubuntu 24.04 cloud image，不额外占用磁盘。

### 3. 设置网络

```bash
sudo bash setup-network.sh
```

创建网桥 br1 (172.16.1.1/24)、3 个 tap 设备、socat 代理中继。

### 4. 创建虚拟机

```bash
bash create-vms.sh
```

创建 3 台 VM（各含 1 个根盘 + 2 个 OSD 数据盘），cloud-init 预装 podman 和 cephadm。

### 5. 启动虚拟机

```bash
sudo bash start-vms.sh
```

启动 3 台 VM，等待约 2 分钟 cloud-init 完成 podman/cephadm 安装。

### 6. 部署 Ceph 集群

```bash
bash deploy-ceph.sh
```

执行 cephadm bootstrap → 加节点 → 部署 OSD → 创建 EC 4+2 池 → 部署 RGW → 创建 JuiceFS 用户。

### 7. 验证

```bash
ssh ubuntu@172.16.1.101
sudo ceph status
sudo ceph osd tree
sudo radosgw-admin user info --uid=juicefs
```

## SSH 连接

```bash
ssh ubuntu@172.16.1.101   # VM1 (MON + MGR + RGW + OSD)
ssh ubuntu@172.16.1.102   # VM2 (MON + MGR + RGW + OSD)
ssh ubuntu@172.16.1.103   # VM3 (MON + MGR + OSD)
# 默认密码: ubuntu
```

## 停止 / 清理

```bash
sudo bash stop-vms.sh     # 停止所有 VM
bash clean.sh             # 删除 VM 镜像（保留基础镜像）
```

## 文件结构

```
ceph-rgw-qemu/
├── install.sh              # 安装 QEMU 和系统依赖
├── download-image.sh       # 从 tikv-qemu 链接基础镜像
├── setup-network.sh        # 创建 br1/tap + socat 代理中继
├── create-vms.sh           # 创建 VM 磁盘（root + 2 OSD）和 cloud-init
├── start-vms.sh            # 启动 3 个 QEMU VM
├── stop-vms.sh             # 停止所有 VM
├── deploy-ceph.sh          # cephadm 部署 Ceph 集群
├── clean.sh                # 删除所有 VM 镜像
├── cloud-init/             # cloud-init 配置文件
│   ├── vm{1,2,3}-user-data     # 网络、podman、cephadm、OSD 盘格式化
│   └── vm{1,2,3}-meta-data     # 主机名
├── docs/                   # 文档
├── images/                 # VM 磁盘镜像 (自动生成)
└── downloads/              # 下载缓存 (自动生成)
```

## 注意事项

1. **WSL2 重启后**需重新执行 `sudo bash setup-network.sh` 重建网桥和 socat 中继
2. **与 TiKV 网络隔离**：Ceph 使用 br1 (172.16.1.0/24)，TiKV 使用 br0 (172.16.0.0/24)
3. **内存限制**：Ceph VM（9GB）+ TiKV VM（6GB）= 15GB，刚好占满 WSL2 内存，建议不同时运行
4. **cephadm 依赖 podman**：cloud-init 预装了 podman，首次部署 Ceph 会拉取容器镜像（需外网）
5. **OSD 盘使用 xfs**：cloud-init 自动格式化并挂载到 /srv/osd1、/srv/osd2
6. **RGW 端口**：默认 8000（HTTP），JuiceFS 连接格式为 `http://172.16.1.101:8000`
