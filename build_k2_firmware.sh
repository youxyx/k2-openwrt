#!/usr/bin/env bash
# Phicomm PSG1218 rev.A (phicomm,psg1218a) - Lean R24 自编译辅助脚本
# 适用环境: Debian/Ubuntu 22.04+, 普通用户 + 免密 sudo, 磁盘 >= 30GB
# 用法: bash build_k2_firmware.sh

set -euo pipefail

WORKDIR="${HOME}/lede"
IMAGE_SIZE_LIMIT=8069392   # mtd3 firmware = 0x7b0000 = 7872k

echo "==> [0/6] 环境检查"
if [ ! -f /etc/os-release ]; then echo "需要 Linux 环境"; exit 1; fi
. /etc/os-release
echo "    OS: ${PRETTY_NAME}"
echo "    磁盘可用: $(df -h "${HOME}" | awk 'NR==2{print $4}')"
[ -d "${WORKDIR}/.git" ] && git -C "${WORKDIR}" log -1 --format='    Lean commit: %H (%ci)'
command -v git make gcc g++ python3 perl unzip wget curl rsync gawk >/dev/null || {
  echo "缺少基础编译工具, 先执行: sudo apt update && sudo apt install -y build-essential git wget curl unzip python3 perl rsync gawk libncurses-dev gawk flex bison openssl libssl-dev zlib1g-dev"
  exit 1
}
[ "$(readlink -f "$(command -v awk)")" = "/usr/bin/gawk" ] || {
  echo "默认 awk 不是 GNU awk, 请执行: sudo apt install -y gawk && sudo update-alternatives --set awk /usr/bin/gawk"
  exit 1
}
# 如访问 GitHub 需代理, 在此取消注释并修改
# export http_proxy="http://127.0.0.1:7890"
# export https_proxy="http://127.0.0.1:7890"

echo "==> [1/6] 获取 Lean 源码"
if [ ! -d "${WORKDIR}/.git" ]; then
  git clone --depth=1 https://github.com/coolsnowwolf/lede.git "${WORKDIR}"
else
  echo "    已存在 ${WORKDIR}, 跳过 clone"
fi
cd "${WORKDIR}"

# mt7620 默认无线守护进程为 wpad-basic-mbedtls (含 wpa_supplicant 客户端, 体积偏大),
# 8M Flash 改为 hostapd-basic-mbedtls: 仅 AP 端, 但完整支持 WPA2-PSK / WPA3-SAE
# (sae-mixed) / 802.11r / 802.11w / OWE, 去掉纯 AP 用不到的 wpa_supplicant 客户端与
# 802.1x/RADIUS; 相对 hostapd-mini 仅小幅增加, 以裁掉 block-mount(K2 无 USB 口)
# 腾出的空间抵补, 既恢复 WPA3 无线能力, 又保住 128KB rootfs_data 与 WireGuard 依赖的 ip-tiny
sed -i 's/wpad-basic-mbedtls/hostapd-basic-mbedtls/g' target/linux/ramips/mt7620/target.mk

# Lean 在 include/target.mk 的 DEFAULT_PACKAGES 中强制绑定 libustream-openssl,
# 每个设备符号都会 select DEFAULT_libustream-openssl 从而拉回整套 libopenssl;
# 改为 mbedTLS 变体才能彻底去掉 OpenSSL (供 apk/libustream 使用; Wi-Fi 加密由 hostapd-mini 提供 WPA2-PSK)
sed -i 's/^	libustream-openssl \\/	libustream-mbedtls \\/' include/target.mk

# Lean 在 DEFAULT_PACKAGES.router 默认塞入 ssr-plus/DDNS/UPnP/curl/ip-full/ipset/turboacc 等,
# 这些包被每个设备符号 select DEFAULT_*, 仅改 .config 关不掉, 必须裁剪该变量本身
# 同时移除 luci-app-filetransfer: 网页传文件在 256KB overlay 上意义有限, 且它是唯一依赖
# Lua 运行时的 LuCI 应用, 裁掉它可连带释放 luci-compat/liblua/luci-lua-runtime 等约 190KB
python3 - <<'PY'
p = 'include/target.mk'
s = open(p).read()
i = s.index('DEFAULT_PACKAGES.router:=')
j = s.index('\n\n', i)
slim = ('DEFAULT_PACKAGES.router:=\\\n'
        '\tdnsmasq firewall4 nftables-json odhcp6c odhcpd-ipv6only \\\n'
        '\tcoremark kmod-tun \\\n'
        '\tdefault-settings luci luci-proto-ipv6 \\\n'
        '\tluci-app-autoreboot luci-app-arpbind luci-app-wol')
if s[i:j] != slim:
    open(p, 'w').write(s[:i] + slim + s[j:])
    print('    已重写 DEFAULT_PACKAGES.router')
PY

# 裁 procd-seccomp: Lean 在 CONFIG_SECCOMP=y 时由 DEFAULT_PACKAGES 强制加入, 仅改 .config 无效, 必须注释 target.mk 中该行
sed -i 's/^DEFAULT_PACKAGES+=procd-seccomp/# DEFAULT_PACKAGES+=procd-seccomp/' include/target.mk

echo "==> [2/6] 更新 feeds"
./scripts/feeds update -a
./scripts/feeds install -a >/dev/null

# luci-mod-admin-full 默认强拉 luci-app-oui(仅 MAC 厂商识别), 8M Flash 下裁掉以腾空间
sed -i 's/ +luci-app-oui//' feeds/luci/modules/luci-mod-admin-full/Makefile

# LuCI 默认集合 luci-light 强拉 luci-theme-bootstrap, 改为卡片式 luci-theme-material
sed -i 's/+luci-theme-bootstrap/+luci-theme-material/' feeds/luci/collections/luci-light/Makefile

# luci-lib-nixio 的 TLS 选择器默认选 openssl 变体并 select PACKAGE_libopenssl,
# 即使 luci-lib-nixio 本身未被选中, kconfig 兜底默认仍会拉回整套 libopenssl(+1.5MB);
# 直接把默认值改成 notls, 彻底断掉 openssl 回来的路
sed -i 's/default PACKAGE_luci-lib-nixio_openssl/default PACKAGE_luci-lib-nixio_notls/' feeds/luci/libs/luci-lib-nixio/Makefile
grep -q 'default PACKAGE_luci-lib-nixio_notls' feeds/luci/libs/luci-lib-nixio/Makefile || { echo "nixio TLS 默认值修改失败"; exit 1; }

# Lean 的 default-settings 无故强依赖 luci-compat(只为安装一个 .lmo 翻译文件),
# 会拉回整条 Lua 栈: luci-compat -> luci-lua-runtime -> luci-lib-nixio(默认选 openssl 变体)
# -> libopenssl + cryptodev, 凭空多出 ~1.5MB; 该包实际只需 shell 脚本, 去掉此依赖
sed -i 's/ +luci-compat//' package/lean/default-settings/Makefile
grep -q 'luci-compat' package/lean/default-settings/Makefile && { echo "default-settings 去除 luci-compat 失败"; exit 1; }

# procd-seccomp 不仅被 include/target.mk 的 CONFIG_SECCOMP 分支拉入, base-files 还有
# +USE_SECCOMP:procd-seccomp, 必须一并去掉才能真正裁掉
sed -i 's/ +USE_SECCOMP:procd-seccomp//' package/base-files/Makefile
grep -q 'USE_SECCOMP:procd-seccomp' package/base-files/Makefile && { echo "base-files 去除 procd-seccomp 失败"; exit 1; }

# config/Config-build.in 中 SECCOMP 选项默认 y 且 select PACKAGE_procd-seccomp,
# 是最后一道强制拉回 procd-seccomp 的依赖; 去掉该 select (保留内核 seccomp 支持)
sed -i 's/^\([[:space:]]*\)select PACKAGE_procd-seccomp$/\1# select PACKAGE_procd-seccomp (K2 trimmed)/' config/Config-build.in

echo "==> [3/6] 生成 K2 目标 .config 并按最终清单修改"
# 关键: 必须以最小目标配置起步, 不能直接用 make defconfig(默认会落到 x86_64)
printf 'CONFIG_TARGET_ramips=y\nCONFIG_TARGET_ramips_mt7620=y\nCONFIG_TARGET_ramips_mt7620_DEVICE_phicomm_k2-v22.4=y\n' > .config
make defconfig >/dev/null

set_cfg() {
  local key="$1" val="$2"
  if [ "${val}" = "n" ]; then
    if grep -q "^${key}=" .config; then
      sed -i "s/^${key}=.*/# ${key} is not set/" .config
    fi
  elif [ "${val}" = "y" ] || [ "${val}" = "m" ]; then
    if grep -q "^${key}=" .config; then
      sed -i "s/^${key}=.*/${key}=${val}/" .config
    elif grep -q "^# ${key} is not set" .config; then
      sed -i "s/^# ${key} is not set/${key}=${val}/" .config
    else
      echo "    [警告] .config 中未找到 ${key}, 请在 make menuconfig 中手动核对" >&2
    fi
  fi
}

# 必须取消的默认强制包 (CONFIG_DEFAULT_* 会无视 CONFIG_PACKAGE_* 的禁用而拉回依赖)
for k in \
  CONFIG_DEFAULT_curl \
  CONFIG_DEFAULT_ddns-scripts_aliyun \
  CONFIG_DEFAULT_ddns-scripts_dnspod \
  CONFIG_DEFAULT_ip-full \
  CONFIG_DEFAULT_ipset \
  CONFIG_DEFAULT_ip6tables \
  CONFIG_DEFAULT_iptables-mod-extra \
  CONFIG_DEFAULT_iptables-mod-tproxy \
  CONFIG_DEFAULT_kmod-ipt-nat6 \
  CONFIG_DEFAULT_kmod-ipt-raw \
  CONFIG_DEFAULT_kmod-nf-nathelper \
  CONFIG_DEFAULT_kmod-nf-nathelper-extra \
  CONFIG_DEFAULT_kmod-sched-bpf \
  CONFIG_DEFAULT_kmod-sched-core \
  CONFIG_DEFAULT_kmod-veth \
  CONFIG_DEFAULT_kmod-xdp-sockets-diag \
  CONFIG_DEFAULT_libustream-openssl \
  CONFIG_DEFAULT_luci-app-accesscontrol \
  CONFIG_DEFAULT_luci-app-design-config \
  CONFIG_DEFAULT_luci-app-ddns \
  CONFIG_DEFAULT_luci-app-ssr-plus \
  CONFIG_DEFAULT_luci-app-turboacc \
  CONFIG_DEFAULT_luci-app-upnp \
  CONFIG_DEFAULT_luci-app-vlmcsd \
  CONFIG_DEFAULT_luci-app-vsftpd \
  CONFIG_DEFAULT_luci-app-nlbwmon \
  CONFIG_DEFAULT_luci-theme-design \
  CONFIG_DEFAULT_ca-certificates \
  CONFIG_DEFAULT_ca-bundle \
  CONFIG_DEFAULT_dnsmasq-full \
  CONFIG_DEFAULT_ppp \
  CONFIG_DEFAULT_ppp-mod-pppoe
do
  set_cfg "$k" n
done

# 必须取消 (OpenSSL/wget 系、冗余主题、未用插件、iptables 后端/QoS/IPSet 默认不编)
for k in \
  CONFIG_PACKAGE_wget \
  CONFIG_PACKAGE_wget-ssl \
  CONFIG_PACKAGE_libopenssl \
  CONFIG_LIBCURL_OPENSSL \
  CONFIG_PACKAGE_libopenssl-conf \
  CONFIG_PACKAGE_libopenssl-devcrypto \
  CONFIG_PACKAGE_libopenssl-legacy \
  CONFIG_PACKAGE_openssl-util \
  CONFIG_PACKAGE_kmod-cryptodev \
  CONFIG_PACKAGE_apk-openssl \
  CONFIG_PACKAGE_libustream-openssl \
  CONFIG_PACKAGE_wpad-openssl \
  CONFIG_PACKAGE_wpad-basic-openssl \
  CONFIG_PACKAGE_wpad-basic-mbedtls \
  CONFIG_PACKAGE_wpad-mbedtls \
  CONFIG_PACKAGE_wpad-mini \
  CONFIG_PACKAGE_hostapd-mini \
  CONFIG_PACKAGE_block-mount \
  CONFIG_PACKAGE_luci-ssl-openssl \
  CONFIG_PACKAGE_luci-theme-netgear \
  CONFIG_PACKAGE_luci-theme-design \
  CONFIG_PACKAGE_ip-full \
  CONFIG_PACKAGE_pdnsd-alt \
  CONFIG_PACKAGE_ddns-scripts \
  CONFIG_PACKAGE_ddns-scripts-services \
  CONFIG_PACKAGE_ddns-scripts_aliyun \
  CONFIG_PACKAGE_ddns-scripts_dnspod \
  CONFIG_PACKAGE_luci-app-splash \
  CONFIG_PACKAGE_luci-app-ramfree \
  CONFIG_PACKAGE_luci-app-upnp \
  CONFIG_PACKAGE_miniupnpd \
  CONFIG_PACKAGE_luci-app-ssr-plus \
  CONFIG_PACKAGE_luci-app-turboacc \
  CONFIG_PACKAGE_luci-app-ddns \
  CONFIG_PACKAGE_luci-app-vlmcsd \
  CONFIG_PACKAGE_luci-app-vsftpd \
  CONFIG_PACKAGE_luci-app-design-config \
  CONFIG_PACKAGE_luci-app-accesscontrol \
  CONFIG_PACKAGE_luci-app-oui \
  CONFIG_PACKAGE_tc-full \
  CONFIG_PACKAGE_tc-tiny \
  CONFIG_PACKAGE_tc-bpf \
  CONFIG_PACKAGE_kmod-sched \
  CONFIG_PACKAGE_kmod-sched-core \
  CONFIG_PACKAGE_ipset \
  CONFIG_PACKAGE_libipset \
  CONFIG_PACKAGE_dnsmasq_full_ipset \
  CONFIG_PACKAGE_kmod-ipt-ipset \
  CONFIG_PACKAGE_iptables-mod-ipopt \
  CONFIG_PACKAGE_kmod-ipt-offload \
  CONFIG_PACKAGE_iptables-mod-fullconenat \
  CONFIG_PACKAGE_kmod-ipt-fullconenat \
  CONFIG_PACKAGE_luci-app-nlbwmon \
  CONFIG_PACKAGE_nlbwmon \
  CONFIG_PACKAGE_luci-app-oui \
  CONFIG_PACKAGE_ca-certificates \
  CONFIG_PACKAGE_ca-bundle \
  CONFIG_PACKAGE_dnsmasq-full \
  CONFIG_PACKAGE_ppp \
  CONFIG_PACKAGE_ppp-mod-pppoe \
  CONFIG_PACKAGE_luci-proto-ppp \
  CONFIG_PACKAGE_kmod-ppp \
  CONFIG_PACKAGE_kmod-pppoe \
  CONFIG_PACKAGE_kmod-pppox \
  CONFIG_PACKAGE_kmod-tcp-bbr \
  CONFIG_PACKAGE_luci-app-filetransfer \
  CONFIG_PACKAGE_luci-i18n-filetransfer-zh-cn \
  CONFIG_PACKAGE_luci-theme-bootstrap \
  CONFIG_PACKAGE_luci-compat \
  CONFIG_PACKAGE_luci-lua-runtime \
  CONFIG_PACKAGE_luci-lib-nixio \
  CONFIG_PACKAGE_luci-lib-nixio_openssl \
  CONFIG_PACKAGE_luci-lib-base \
  CONFIG_PACKAGE_luci-lib-ip \
  CONFIG_PACKAGE_luci-lib-jsonc \
  CONFIG_PACKAGE_liblucihttp-lua \
  CONFIG_PACKAGE_libubus-lua \
  CONFIG_PACKAGE_liblua \
  CONFIG_PACKAGE_lua \
  CONFIG_PACKAGE_ucode-mod-lua \
  CONFIG_PACKAGE_procd-seccomp \
  CONFIG_PACKAGE_procd-ujail
do
  set_cfg "$k" n
done

# 必须勾选 (mbedTLS 平替 + 基础)
for k in \
  CONFIG_PACKAGE_libmbedtls \
  CONFIG_PACKAGE_libustream-mbedtls \
  CONFIG_PACKAGE_apk-mbedtls \
  CONFIG_LIBCURL_MBEDTLS \
  CONFIG_PACKAGE_hostapd-basic-mbedtls \
  CONFIG_PACKAGE_uclient-fetch \
  CONFIG_PACKAGE_luci-theme-material \
  CONFIG_PACKAGE_ip-tiny \
  CONFIG_PACKAGE_dnsmasq \
  CONFIG_PACKAGE_kmod-nft-offload \
  CONFIG_PACKAGE_kmod-nft-fullcone
do
  set_cfg "$k" y
done

# 保留的 LuCI 应用与功能包
for k in \
  CONFIG_PACKAGE_luci \
  CONFIG_PACKAGE_luci-app-firewall \
  CONFIG_PACKAGE_luci-app-zerotier \
  CONFIG_PACKAGE_zerotier \
  CONFIG_PACKAGE_wireguard-tools \
  CONFIG_PACKAGE_kmod-wireguard \
  CONFIG_PACKAGE_luci-proto-wireguard \
  CONFIG_PACKAGE_luci-app-wol \
  CONFIG_PACKAGE_etherwake \
  CONFIG_PACKAGE_luci-app-package-manager \
  CONFIG_PACKAGE_luci-app-arpbind \
  CONFIG_PACKAGE_luci-app-autoreboot \
  CONFIG_PACKAGE_coremark \
  CONFIG_PACKAGE_luci-i18n-base-zh-cn \
  CONFIG_PACKAGE_luci-i18n-firewall-zh-cn \
  CONFIG_PACKAGE_luci-i18n-zerotier-zh-cn \
  CONFIG_PACKAGE_luci-i18n-wol-zh-cn \
  CONFIG_PACKAGE_luci-i18n-package-manager-zh-cn \
  CONFIG_PACKAGE_luci-i18n-arpbind-zh-cn \
  CONFIG_PACKAGE_luci-i18n-autoreboot-zh-cn
do
  set_cfg "$k" y
done

# 先解析一次依赖, 让新增应用对应的语言包符号出现
make defconfig >/dev/null

# 只保留已选应用的简体中文语言包, 清理其余默认 i18n
KEEP_I18N='base|firewall|zerotier|wol|arpbind|autoreboot|package-manager'
for line in $(grep -oE '^CONFIG_PACKAGE_luci-i18n-[a-z0-9-]+-zh-cn=y' .config); do
  key="${line%%=*}"
  if ! echo "${key}" | grep -Eq "luci-i18n-(${KEEP_I18N})-zh-cn"; then
    set_cfg "${key}" n
  fi
done

# 用 defconfig 解析依赖并消除配置不同步 (olddefconfig 在 OpenWrt 中不可用)
make defconfig >/dev/null

# 8M Flash 官方 SMALL_FLASH 默认值: 1024KiB squashfs 块显著提升 xz 压缩率, 无损
sed -i 's/^CONFIG_TARGET_SQUASHFS_BLOCK_SIZE=.*/CONFIG_TARGET_SQUASHFS_BLOCK_SIZE=1024/' .config

echo "    配置核对:"
BADCORE=''
for k in CONFIG_TARGET_ramips_mt7620_DEVICE_phicomm_k2-v22.4 CONFIG_PACKAGE_zerotier CONFIG_PACKAGE_wireguard-tools CONFIG_PACKAGE_kmod-wireguard CONFIG_PACKAGE_luci-proto-wireguard CONFIG_PACKAGE_ip-tiny CONFIG_PACKAGE_hostapd-basic-mbedtls CONFIG_PACKAGE_dnsmasq CONFIG_PACKAGE_uclient-fetch CONFIG_PACKAGE_kmod-nft-offload CONFIG_PACKAGE_kmod-nft-fullcone CONFIG_PACKAGE_luci-app-autoreboot CONFIG_PACKAGE_coremark CONFIG_PACKAGE_luci-theme-material CONFIG_PACKAGE_luci-app-package-manager CONFIG_PACKAGE_apk-mbedtls; do
  grep -q "^${k}=y" .config && echo "      OK  ${k}=y" || { echo "      [!] ${k} 未生效" >&2; BADCORE="${BADCORE} ${k}"; }
done
# 必须裁掉的大户: openssl 系(单 libopenssl 就 ~1.5MB)、Lua 栈、filetransfer、沙箱组件
# 任何一个仍在 config 里都说明依赖链没断干净(之前 procd-seccomp/luci-compat 就因此反复被拉回),
# 直接中止, 不再白跑 45 分钟全量编译
for k in CONFIG_PACKAGE_libopenssl CONFIG_PACKAGE_wget-ssl CONFIG_PACKAGE_apk-openssl CONFIG_PACKAGE_libustream-openssl CONFIG_PACKAGE_luci-lib-nixio_openssl CONFIG_PACKAGE_wpad-basic-mbedtls CONFIG_PACKAGE_hostapd-mini CONFIG_PACKAGE_block-mount CONFIG_PACKAGE_dnsmasq-full CONFIG_PACKAGE_ca-bundle CONFIG_PACKAGE_luci-app-upnp CONFIG_PACKAGE_luci-app-ssr-plus CONFIG_PACKAGE_kmod-ipt-ipset CONFIG_PACKAGE_luci-app-filetransfer CONFIG_PACKAGE_luci-theme-bootstrap CONFIG_PACKAGE_luci-compat CONFIG_PACKAGE_liblua CONFIG_PACKAGE_luci-lua-runtime CONFIG_PACKAGE_luci-lib-nixio CONFIG_PACKAGE_ucode-mod-lua CONFIG_PACKAGE_procd-seccomp CONFIG_PACKAGE_procd-ujail; do
  grep -q "^# ${k} is not set" .config && echo "      OFF ${k}" || { echo "      [!] ${k} 仍在配置中" >&2; BADCORE="${BADCORE} ${k}"; }
done
if [ -n "${BADCORE}" ]; then
  echo "    [失败] 配置核对未通过, 先修依赖链再编译:${BADCORE}" >&2
  exit 1
fi

if [ "${CONFIG_ONLY:-0}" = "1" ]; then
  echo "    CONFIG_ONLY=1, 仅生成配置并退出"
  exit 0
fi

echo "==> [4/6] 下载源码包"
for attempt in 1 2 3; do
  make download -j4 && break
  echo "    下载失败 (第 ${attempt} 次), 重试..."
  [ "${attempt}" -eq 3 ] && exit 1
done

echo "==> [5/6] 编译 (GitHub ubuntu-latest 4 核并行; 低配本地机可改为 -j1; 中断后可直接重跑断点续编)"
# 不用 V=s: 避免 gnulib/sed 生成百万行日志拖慢 runner 与日志上传; 失败时按需重跑加 V=s
make -j4

echo "==> [6/6] 校验镜像大小"
IMG=$(ls -1 bin/targets/ramips/mt7620/*phicomm_k2-v22.4-squashfs-sysupgrade.bin 2>/dev/null | head -1)
if [ -z "${IMG}" ]; then
  echo "未生成 sysupgrade 镜像, 多半是超出 IMAGE_SIZE 限制, 需继续裁减包后重编" >&2
  exit 1
fi
SIZE=$(stat -c %s "${IMG}")
echo "    镜像: ${IMG}"
echo "    大小: ${SIZE} 字节 / 上限 ${IMAGE_SIZE_LIMIT} 字节 / 余量 $((IMAGE_SIZE_LIMIT - SIZE)) 字节"
if [ "${SIZE}" -gt "${IMAGE_SIZE_LIMIT}" ]; then
  echo "    [失败] 超过分区上限, 不能刷入; 请回 menuconfig 裁减后重编" >&2
  exit 1
fi

# 内核 jffs2 要求分区 >= 4 个 erase block (4 * 64KiB = 256KiB), 否则 mount_root
# 报 "Too few erase blocks" 并退回 tmpfs overlay, 导致重启丢配置。
# 按 squashfs 实际结束位置推算 rootfs_data 大小并强制校验。
ROOT_SQFS=$(ls -1 build_dir/target-*/linux-ramips_mt7620/root.squashfs 2>/dev/null | head -1)
python3 - "${IMG}" "${ROOT_SQFS}" <<'PY'
import os, sys
img, sqfs = sys.argv[1], sys.argv[2]
data = open(img, 'rb').read()
pos = data.find(b'hsqs')
if pos < 0 or not sqfs or not os.path.exists(sqfs):
    print('    [警告] 未能定位 squashfs, 跳过 rootfs_data 校验')
    sys.exit(0)
end = pos + os.path.getsize(sqfs)
start = (end + 0xFFFF) // 0x10000 * 0x10000
rfs_data = 0x7B0000 - start
blocks = rfs_data // 0x10000
print(f'    squashfs 结束={end} (0x{end:x}), rootfs_data 起始=0x{start:x}, 大小={rfs_data} B ({blocks} 个 erase block)')
if blocks < 4:
    print(f'    [失败] jffs2 至少需要 4 个 erase block, 当前仅 {blocks} 个, 需再裁 {4*0x10000 - rfs_data} B' , file=sys.stderr)
    sys.exit(1)
print('    [通过] rootfs_data >= 4 erase block, jffs2 overlay 可正常挂载并持久保存配置')
PY
echo "    [通过] 可以刷入。刷机前务必备份 /etc/config/zero 与 /etc/config, 并准备 TTL 救砖"
