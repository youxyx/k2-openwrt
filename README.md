# Phicomm K2 (PSG1218 rev.A) 自编译 Lean OpenWrt 固件

针对斐讯 K2（PSG1218 rev.A）8 MB Flash / 64 MB RAM 深度定制的 Lean OpenWrt 固件，由 GitHub Actions 自动构建并发布。

| 项目 | 数值 |
|---|---|
| 设备 | Phicomm K2 / PSG1218 rev.A（MT7620A，580 MHz 单核 MIPS 24KEc，64 MB RAM，8 MB SPI NOR） |
| 基础源码 | [coolsnowwolf/lede](https://github.com/coolsnowwolf/lede)（Lean） |
| OpenWrt / 内核 | 25.12.7 / Linux 6.18.71 |
| 包管理 | apk-tools 3.0.5（`apk`）+ firewall4 / nftables |
| 固件体积 | 约 7.34 MB（分区上限 8,069,392 字节） |
| rootfs_data | 704 KB（11 个 erase block，jffs2 持久化 overlay） |
| 下载 | [Releases](https://github.com/youxyx/k2-openwrt/releases) 页，tag 形如 `k2-25.12.7-r22` |

当前最新正式版：**`k2-25.12.7-r22`**（镜像 7,340,339 字节，SHA256 `d8a848df98317938150d108b52fc5c2c200df0126df2fb3075ff441c0ae645c7`）。

---

## 固件特点

### 1. 无线：完整 WPA3 能力，8 MB 机型少见

- 无线守护进程使用 **hostapd-basic-mbedtls** 替代默认的 `wpad-basic-mbedtls`：只保留 AP 端（去掉了纯 AP 用不到的 wpa_supplicant 客户端与 802.1x/RADIUS），但完整支持：
  - WPA2-PSK、**WPA3-SAE / sae-mixed**、OWE
  - 802.11r 快速漫游、802.11w 管理帧保护
- 2.4 GHz（MT7620 内置 `10180000.wmac`）+ 5 GHz（MT7612 PCIe EEPROM）双频 AP，支持 HT20/HT40、VHT80。
- 相比 `hostapd-mini` 仅小幅增加体积，用裁掉 `block-mount`（K2 无 USB 口）腾出的空间抵补。

### 2. 组网与远程访问

- **ZeroTier 1.16.2** + `luci-app-zerotier`（含中文语言包）：可加入 ZeroTier 虚拟局域网，异地管理路由器与内网设备。
- **WireGuard**：`kmod-wireguard` + `wireguard-tools` + `luci-proto-wireguard`，并保留 `ip-tiny`（`wireguard.sh` 硬依赖）。
- 完整 **IPv6**：`odhcp6c`、`odhcpd-ipv6only`、`luci-proto-ipv6`。

### 3. 网络与加速

- **firewall4 / nftables**（`nftables-json`、`kmod-nft-offload` 软件流量分载）。
- **全锥型 NAT**：`kmod-nft-fullcone`，改善 P2P / 游戏 / 主机联机场景。
- `dnsmasq 2.93` 作为 DHCP/DNS。

### 4. 管理界面与小工具

- **LuCI**，默认主题为 **luci-theme-material**（卡片式布局 + 左侧抽屉导航）。
- 简体中文语言包仅保留已装应用：base、firewall、zerotier、wol、arpbind、autoreboot、package-manager。
- `luci-app-package-manager`：LuCI 内在线安装/卸载 apk 包（需 Flash 余量）。
- `luci-app-autoreboot`：定时重启；`luci-app-arpbind`：ARP 绑定；`luci-app-wol` + `etherwake`：网络唤醒。
- `coremark`：CPU 跑分。
- `uclient-fetch`（mbedTLS）、`apk-mbedtls`。

### 5. 为 8 MB Flash 做的体积裁剪

8 MB SPI NOR 的固件分区只有 `0x7b0000`（8,069,392 字节），并且在 Linux jffs2 下 **`rootfs_data` 至少需要 4 个 erase block（256 KB）**，否则 overlay 会退回 tmpfs、重启丢配置。因此做了系统性裁剪：

- **彻底移除 OpenSSL**：`libustream-mbedtls`、`apk-mbedtls`、`LIBCURL_MBEDTLS` 平替，省掉约 1.5 MB 的 `libopenssl` 及其伴生包。
- **移除 Lua 栈**：去掉 `luci-compat`、`liblua`、`luci-lua-runtime`、`luci-lib-nixio` 等，以及唯一依赖它的 LuCI 应用 `luci-app-filetransfer`；主题从 bootstrap 换成 material。
- **移除沙箱组件**：`procd-seccomp`、`procd-ujail`（K2 上收益低、依赖链复杂）。
- **移除 Lean 默认捆绑但不适合 K2 的包**：`ssr-plus`、DDNS、UPnP、`turboacc`、`ipset` / iptables 系、`vsftpd`、`vlmcsd`、`nlbwmon`、design 主题、`block-mount`、`ppp` / `pppoe`（K2 仅作以太网 WAN / AP 使用）等。
- **内核裁剪**：关闭 BPF（`BPF_SYSCALL`、`BPF_JIT`、`BPF_STREAM_PARSER`）、legacy iptables（`IP_NF_IPTABLES`、`IP6_NF_IPTABLES`）、`KALLSYMS`、`MPTCP`、`IPV6_MROUTE`、`SQUASHFS_XZ`；内核从 2,924,949 字节降到 2,381,353 字节。
- **ZeroTier 静态链接 libstdc++**：它是固件里唯一使用 C++ 的程序，静态链接后从 rootfs 移除 2.1 MB 的 `libstdc++.so`。
- 最终效果：镜像 7,340,339 字节，`rootfs_data` 从 320 KB（5 块）扩大到 **704 KB（11 块）**，正常使用 overlay 占用约 35%。

### 6. 编译层根治「冷启动 Wi-Fi 超时」（r22 起）

**问题现象**：旧版固件冷启动时 hostapd 首次设置无线监管域（`COUNTRY_UPDATE`）要 60~120 秒，超过 netifd 调 `ubus call hostapd config_add` 的 30 秒超时，netifd 报 `setup failed` 而 AP 稍后才自己起来，导致 LuCI 显示无线 down、状态错乱，需要 `noscan` 或 `rc.local` 之类的运行期手段才能恢复。

**根因**：旧版 rootfs 用 xz 压缩，xz 单线程解压在 580 MHz 单核上吞吐仅约 0.5 MB/s，冷启动时解压 hostapd 及其依赖库耗时数十秒；这是解压速度问题，不是配置问题。

**修复（全部落在编译脚本里，刷入即用，无需任何二次修正）**：

1. **squashfs 改用 `zstd -19`**（1024 KB 块）：解压吞吐为 xz 的数倍，压缩率接近 xz。改 `tools/squashfs4/Makefile`（启用 `ZSTD_SUPPORT=1`）、`include/image.mk`（`CONFIG_SQUASHFS_ZSTD=y` 时用 `zstd -Xcompression-level 19` 打包）、内核开启 `SQUASHFS_ZSTD` 并关闭 `SQUASHFS_XZ`。
2. **内核裁剪**（见上）：把省出的空间让给 rootfs。
3. **ZeroTier 静态链接 libstdc++**（见上）：让 zstd 版本装得下并扩大 rootfs_data。
4. **兜底**：`mac80211.sh` 中 `ubus call hostapd config_add` 改为 `ubus -t 60 call ...`，把 netifd 的 ubus 超时从 30 秒延长到 60 秒。

**实测结果**：冷启动后 hostapd 从 `COUNTRY_UPDATE` 到 `ENABLED` 只需 2~8 秒（偶发约 25 秒），远低于 30 秒超时；两路 radio 直接 `up`，无 `setup failed`、无重试，`/etc/rc.local` 保持原生 `exit 0`，wireless 配置无 `noscan`。

---

## 自动构建与发布

仓库通过 `.github/workflows/build-k2.yml` 自动构建并发布：

- **触发**：每天 UTC 18:00（北京时间 02:00）检查一次上游版本标记：
  - OpenWrt 版本：`include/version.mk` 的 `VERSION_NUMBER`；
  - 内核小版本：`target/linux/ramips/Makefile` 的 `KERNEL_PATCHVER` + `include/kernel-<ver>` 的 `LINUX_VERSION`。
  - 仅当这两个版本标记相对 `.github/upstream-state.json`（上次成功发布的版本）**发生变化**时才编译并发布；Lean 上游的日常零散提交（日更 / 设备修复等）**不触发**。
- **发布前校验（任一不过即构建失败，不产生 Release）**：
  1. 镜像大小 ≤ 8,069,392 字节（firmware 分区上限）；
  2. squashfs 压缩器必须是 `zstd`（comp_id 6）；
  3. `rootfs_data` ≥ 4 个 erase block（jffs2 可挂载）；
  4. 关键包 / 裁剪项 / 编译层修复的自检清单全部通过。
- **发布**：校验通过后自动创建 Release，tag 为 `k2-<OpenWrt版本>-r<run号>`，附带镜像与 LF 行尾的 `SHA256SUMS.txt`，Release 说明包含 Lean commit、版本与内核、镜像大小、SHA256、rootfs_data 块数等；发布成功后回写 `.github/upstream-state.json` 并推到 `main`。若构建失败则状态不更新，下一天继续重试。
- **手动触发**（Actions → Build Lean OpenWrt for Phicomm K2 → Run workflow）：
  - `lean_commit`：留空 = 取上游 master 最新，或填写指定 commit；
  - `publish_release`：默认 `true`；设 `false` 则只产出 artifact、不发布；
  - `dry_run`：只检查上游版本并打印判定结果，不编译。

> 换内核大版本（例如 6.18 → 6.19）时，构建脚本里针对 `config-6.18` 的修改会自检失败并中止（不会误发布），需要先适配脚本中的内核配置文件名。

---

## 刷机说明

1. 从 [Releases](https://github.com/youxyx/k2-openwrt/releases) 下载 `openwrt-ramips-mt7620-phicomm_k2-v22.4-squashfs-sysupgrade.bin` 与 `SHA256SUMS.txt`，在路由器或 Linux 上校验：
   ```sh
   sha256sum -c SHA256SUMS.txt
   ```
2. 刷机前备份 `/etc/config/`（尤其 `/etc/config/network`、`/etc/config/wireless`、`/etc/config/zerotier`、`/etc/config/firewall`），并准备好 TTL 救砖手段。
3. 在路由器上执行（推荐不保留配置的干净刷机）：
   ```sh
   sysupgrade -n /tmp/openwrt-ramips-mt7620-phicomm_k2-v22.4-squashfs-sysupgrade.bin
   ```
   或在 LuCI → 系统 → 备份/升级 中上传镜像，取消勾选「保留配置」。
4. 刷机后使用 Lean 默认配置：管理地址 `http://192.168.1.1`，主机名 `LEDE`。Wi-Fi 默认开启、SSID 为 `LEDE` 且不加密（部分频段默认 OWE），请立即进入 LuCI 修改 SSID / 密码（支持 WPA2-PSK、WPA3-SAE、sae-mixed）并确认监管域（country）。
5. 8 MB Flash 空间紧张：`rootfs_data` 约 704 KB，安装额外软件时请留意 LuCI 首页的可用空间提示，避免装大包。

> 请只刷入本仓库 Releases 中的镜像（GitHub Actions 全量构建产物）；自行本地增量构建时若内核配置变化而旧 kmod 未重编，会出现模块加载失败，不保证可用。

---

## 本地编译

仓库内的 `build_k2_firmware.sh` 固化了全部裁剪与修复，可在 Debian/Ubuntu 22.04+（普通用户 + 免密 sudo、磁盘 ≥ 30 GB）上复现整个构建：

```sh
bash build_k2_firmware.sh
```

脚本流程：环境检查 → 获取 Lean 源码并应用裁剪 / 修复补丁（hostapd 替换、DEFAULT_PACKAGES 精简、feeds 修改、冷启动四项修复）→ 生成 K2 `.config` 并核对关键包与裁剪项（任一不符直接中止）→ 下载源码包 → `make -j4` → 校验镜像大小、squashfs 压缩器（必须 zstd）与 `rootfs_data` 块数（必须 ≥ 4）。仅生成配置可设 `CONFIG_ONLY=1 bash build_k2_firmware.sh`。

仓库文件：

| 文件 | 说明 |
|---|---|
| `.github/workflows/build-k2.yml` | 自动检查 / 构建 / 校验 / 发布 Release 的完整 CI |
| `.github/upstream-state.json` | 上次成功发布的 OpenWrt 版本、内核版本、Lean commit 与 tag 基线 |
| `build_k2_firmware.sh` | 本地可复现的完整构建脚本（含全部裁剪与修复） |

---

## 已知限制

- 8 MB Flash 装不下 PPPoE / USB 相关功能、Lua 版 LuCI 应用、OpenSSL 系软件；需要这些功能的场景请换机或使用其他固件。
- 硬件为 MT7620A 580 MHz 单核 + 64 MB RAM，内存余量约 7 MB，请勿同时运行过多额外服务。
- 仅适用于 **Phicomm K2 / PSG1218 rev.A**（`phicomm_k2-v22.4` 目标），请勿刷入其他机型或 K2P 等设备。
