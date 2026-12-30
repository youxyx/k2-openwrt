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

# ================= 编译层修复: 冷启动 Wi-Fi 超时根因 =================
# 根因: rootfs 用 xz (preset 9e) 压缩, K2 (580MHz 单核) 解压吞吐仅 ~0.5MB/s;
# 冷启动时解压 libstdc++.so / hostapd / 库文件耗时数十秒, hostapd 无法在 netifd
# 调用 `ubus call hostapd config_add` 的 30s 默认超时内就绪 -> netifd 报 setup failed,
# AP 稍后才自己起来, 导致无线状态错乱 (LuCI 显示 down)。
# 修复: (1) 改用 zstd -19 打包 squashfs (解压吞吐为 xz 的数倍, 且同样 1MB block 下
#          压缩率接近 xz, 体积可控); (2) 内核只留 zstd 解压器并裁掉 K2 用不到的内核
#          子系统 (BPF/legacy iptables/kallsyms/MPTCP 等) 把空间让给 rootfs;
#          (3) 唯一 C++ 程序 zerotier 静态链接 libstdc++, 从 rootfs 移除 2.1MB 的
#          libstdc++.so (否则 zstd 也装不下 5 个 rootfs_data erase block);
#          (4) netifd 调 hostapd 加长 ubus 超时 (60s) 作防御性兜底。

# (3) zerotier 静态链接 libstdc++ (唯一使用 C++ 的包)
ZT_MK=feeds/packages/net/zerotier/Makefile
sed -i 's/ +libstdcpp//' "${ZT_MK}"
grep -q 'libstdcpp' "${ZT_MK}" && { echo "zerotier 去除 libstdcpp 依赖失败"; exit 1; }
sed -i 's|^TARGET_LDFLAGS += -Wl,--as-needed -Wl,-z,noexecstack$|TARGET_LDFLAGS += -Wl,--as-needed -Wl,-z,noexecstack -static-libstdc++ -Wl,--gc-sections|' "${ZT_MK}"
grep -q -- '-static-libstdc++' "${ZT_MK}" || { echo "zerotier 静态链接 libstdc++ 注入失败"; exit 1; }

# (1) host 端 mksquashfs4 增加 zstd 支持 (默认未编入)
python3 - <<'PY'
p = 'tools/squashfs4/Makefile'
s = open(p).read()
if 'ZSTD_SUPPORT=1' not in s:
    old = ('\t\tXZ_EXTENDED_OPTIONS=1 \\\n'
           '\t\tEXTRA_CFLAGS="-I$(STAGING_DIR_HOST)/include" \\\n')
    new = ('\t\tXZ_EXTENDED_OPTIONS=1 \\\n'
           '\t\tZSTD_SUPPORT=1 \\\n'
           '\t\tEXTRA_CFLAGS="-I$(STAGING_DIR_HOST)/include" \\\n'
           '\t\tLDFLAGS="-L$(STAGING_DIR_HOST)/lib" \\\n')
    assert old in s, 'tools/squashfs4/Makefile 结构与预期不符'
    open(p, 'w').write(s.replace(old, new, 1))
assert 'ZSTD_SUPPORT=1' in open(p).read()
print('    mksquashfs4: 已启用 ZSTD_SUPPORT')
PY

# (1) image.mk: 内核配置了 CONFIG_SQUASHFS_ZSTD 时以 zstd -19 打包 (块大小仍 1024k)
python3 - <<'PY'
p = 'include/image.mk'
s = open(p).read()
if 'SQUASHFS_ZSTD' not in s:
    old = '  SQUASHFSCOMP := xz $(LZMA_XZ_OPTIONS) $(BCJ_FILTER)\nendif\n'
    new = old + 'ifeq ($(CONFIG_SQUASHFS_ZSTD),y)\n  SQUASHFSCOMP := zstd -Xcompression-level 19\nendif\n'
    assert old in s, 'include/image.mk 结构与预期不符'
    open(p, 'w').write(s.replace(old, new, 1))
assert 'zstd -Xcompression-level 19' in open(p).read()
print('    image.mk: SQUASHFSCOMP 已支持 zstd -19')
PY

# (2) 内核配置: 开 zstd squashfs、关 xz 解压器及 K2 用不到的大项
#     (实测有效的 6 项; 其余 KALLSYMS/MPTCP/IPV6_MROUTE 等由下面 [3/6] 的
#      CONFIG_KERNEL_* 统一关闭, 注入内核后同为 not set)
python3 - <<'PY'
import re
p = 'target/linux/generic/config-6.18'
lines = open(p).read().splitlines()
want = {
    'CONFIG_SQUASHFS_ZSTD': True,
    'CONFIG_SQUASHFS_XZ': False,
    'CONFIG_BPF_SYSCALL': False,
    'CONFIG_BPF_JIT': False,
    'CONFIG_IP_NF_IPTABLES': False,
    'CONFIG_IP6_NF_IPTABLES': False,
    # 内核与模块用 -Os 编译: 实测内核 7.81MB -> 6.67MB, zstd/lzma 后省 ~350KB,
    # 换回 6~7 个 rootfs_data erase block(384~448KB), 不裁任何功能
    'CONFIG_CC_OPTIMIZE_FOR_SIZE': True,
    'CONFIG_CC_OPTIMIZE_FOR_PERFORMANCE': False,
}
out, done = [], set()
for l in lines:
    m = re.match(r'^(?:# )?(CONFIG_[A-Za-z0-9_]+)(?:=| is not set)', l)
    k = m.group(1) if m else None
    if k in want:
        out.append(('%s=y' % k) if want[k] else ('# %s is not set' % k))
        done.add(k)
    else:
        out.append(l)
for k, v in want.items():
    if k not in done:
        out.append(('%s=y' % k) if v else ('# %s is not set' % k))
open(p, 'w').write('\n'.join(out) + '\n')
print('    kernel config-6.18: zstd 开 / xz,BPF,legacy iptables 关 / -Os 省体积')
PY

# (4) netifd 调 hostapd config_add 默认 ubus 30s 超时, 加长到 60s 兜底
sed -i 's/ubus call hostapd config_add/ubus -t 60 call hostapd config_add/' package/kernel/mac80211/files/lib/netifd/wireless/mac80211.sh
grep -q 'ubus -t 60 call hostapd config_add' package/kernel/mac80211/files/lib/netifd/wireless/mac80211.sh || { echo "netifd ubus 超时修改失败"; exit 1; }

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
  CONFIG_PACKAGE_ddns-scripts_aliyun \
  CONFIG_PACKAGE_ddns-scripts_dnspod \
  CONFIG_PACKAGE_luci-app-splash \
  CONFIG_PACKAGE_luci-app-ramfree \
  CONFIG_PACKAGE_miniupnpd \
  CONFIG_PACKAGE_miniupnpd-iptables \
  CONFIG_PACKAGE_luci-app-ssr-plus \
  CONFIG_PACKAGE_luci-app-turboacc \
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
  CONFIG_PACKAGE_procd-ujail \
  CONFIG_PACKAGE_libstdcpp \
  CONFIG_KERNEL_KALLSYMS \
  CONFIG_KERNEL_BPF_STREAM_PARSER \
  CONFIG_KERNEL_MPTCP \
  CONFIG_KERNEL_IPV6_MROUTE \
  CONFIG_KERNEL_CC_OPTIMIZE_FOR_PERFORMANCE
do
  set_cfg "$k" n
done

# 基础路由功能补齐：
#   - PPPoE: ppp + ppp-mod-pppoe + luci-proto-ppp（kmod-ppp/pppoe/pppox/mppe 由依赖自动拉入）
#   - DDNS : ddns-scripts(+services) + luci-app-ddns + 中文语言包
#   - UPnP : miniupnpd-nftables（nftables 版，luci-app-upnp 在 firewall4 下只会选它，
#            不拉 iptables/miniupnpd-iptables）+ luci-app-upnp + 中文语言包
#            （依赖 flock/libcap-ng/libmnl/libnftnl/libuuid 由 defconfig 自动带入）
#   - NAT helper: kmod-nf-nathelper + kmod-nf-nathelper-extra（FTP/SIP/H.323/IRC 等
#            conntrack helper，内网跑老协议/游戏联机穿透 NAT 需要；nftables 由
#            kmod-nft-nat 提供，不依赖 iptables）
#   DDNS 的 HTTPS 由固件已有的 uclient-fetch + libustream-mbedtls 承担，不引入 curl、
#   不装 ca-bundle（约 100KB，会使 rootfs_data 掉到 jffs2 下限 5 块）；
#   服务里把 cacert 设为 IGNORE 即可跳过证书校验（脚本自动加 --no-check-certificate），
#   要严格校验可运行期 `apk add ca-bundle` 后填 /etc/ssl/certs/ca-certificates.crt。
#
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
  CONFIG_PACKAGE_kmod-nft-fullcone \
  CONFIG_PACKAGE_ppp \
  CONFIG_PACKAGE_ppp-mod-pppoe \
  CONFIG_PACKAGE_luci-proto-ppp \
  CONFIG_PACKAGE_ddns-scripts \
  CONFIG_PACKAGE_ddns-scripts-services \
  CONFIG_PACKAGE_luci-app-ddns \
  CONFIG_PACKAGE_luci-i18n-ddns-zh-cn \
  CONFIG_PACKAGE_miniupnpd-nftables \
  CONFIG_PACKAGE_luci-app-upnp \
  CONFIG_PACKAGE_luci-i18n-upnp-zh-cn \
  CONFIG_PACKAGE_kmod-nf-nathelper \
  CONFIG_PACKAGE_kmod-nf-nathelper-extra \
  CONFIG_KERNEL_CC_OPTIMIZE_FOR_SIZE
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

# 子包符号 (如 ppp-mod-pppoe, 依赖 PACKAGE_ppp) 在主包此前未勾选时并不存在于 .config,
# 上面的 set_cfg 会因找不到符号而跳过; defconfig 之后符号才出现, 这里补勾一次,
# 再由 defconfig 沿 +kmod-pppoe -> +kmod-pppox -> kmod-ppp 拉齐依赖
for k in \
  CONFIG_PACKAGE_ppp-mod-pppoe \
  CONFIG_PACKAGE_luci-i18n-ddns-zh-cn \
  CONFIG_PACKAGE_luci-i18n-upnp-zh-cn
do
  set_cfg "$k" y
done
make defconfig >/dev/null

# 只保留已选应用的简体中文语言包, 清理其余默认 i18n
KEEP_I18N='base|firewall|zerotier|wol|arpbind|autoreboot|package-manager|ddns|upnp'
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
for k in CONFIG_TARGET_ramips_mt7620_DEVICE_phicomm_k2-v22.4 CONFIG_PACKAGE_zerotier CONFIG_PACKAGE_wireguard-tools CONFIG_PACKAGE_kmod-wireguard CONFIG_PACKAGE_luci-proto-wireguard CONFIG_PACKAGE_ip-tiny CONFIG_PACKAGE_hostapd-basic-mbedtls CONFIG_PACKAGE_dnsmasq CONFIG_PACKAGE_uclient-fetch CONFIG_PACKAGE_kmod-nft-offload CONFIG_PACKAGE_kmod-nft-fullcone CONFIG_PACKAGE_ppp CONFIG_PACKAGE_ppp-mod-pppoe CONFIG_PACKAGE_luci-proto-ppp CONFIG_PACKAGE_kmod-ppp CONFIG_PACKAGE_kmod-pppoe CONFIG_PACKAGE_kmod-pppox CONFIG_PACKAGE_ddns-scripts CONFIG_PACKAGE_ddns-scripts-services CONFIG_PACKAGE_luci-app-ddns CONFIG_PACKAGE_luci-i18n-ddns-zh-cn CONFIG_PACKAGE_miniupnpd-nftables CONFIG_PACKAGE_luci-app-upnp CONFIG_PACKAGE_luci-i18n-upnp-zh-cn CONFIG_PACKAGE_kmod-nf-nathelper CONFIG_PACKAGE_kmod-nf-nathelper-extra CONFIG_PACKAGE_luci-app-autoreboot CONFIG_PACKAGE_coremark CONFIG_PACKAGE_luci-theme-material CONFIG_PACKAGE_luci-app-package-manager CONFIG_PACKAGE_apk-mbedtls CONFIG_KERNEL_CC_OPTIMIZE_FOR_SIZE; do
  grep -q "^${k}=y" .config && echo "      OK  ${k}=y" || { echo "      [!] ${k} 未生效" >&2; BADCORE="${BADCORE} ${k}"; }
done
# 必须裁掉的大户: openssl 系(单 libopenssl 就 ~1.5MB)、Lua 栈、filetransfer、沙箱组件
# 任何一个仍在 config 里都说明依赖链没断干净(之前 procd-seccomp/luci-compat 就因此反复被拉回),
# 直接中止, 不再白跑 45 分钟全量编译
for k in CONFIG_PACKAGE_libopenssl CONFIG_PACKAGE_wget-ssl CONFIG_PACKAGE_apk-openssl CONFIG_PACKAGE_libustream-openssl CONFIG_PACKAGE_luci-lib-nixio_openssl CONFIG_PACKAGE_wpad-basic-mbedtls CONFIG_PACKAGE_hostapd-mini CONFIG_PACKAGE_block-mount CONFIG_PACKAGE_dnsmasq-full CONFIG_PACKAGE_ca-bundle CONFIG_PACKAGE_luci-app-ssr-plus CONFIG_PACKAGE_kmod-ipt-ipset CONFIG_PACKAGE_luci-app-filetransfer CONFIG_PACKAGE_luci-theme-bootstrap CONFIG_PACKAGE_luci-compat CONFIG_PACKAGE_liblua CONFIG_PACKAGE_luci-lua-runtime CONFIG_PACKAGE_luci-lib-nixio CONFIG_PACKAGE_ucode-mod-lua CONFIG_PACKAGE_procd-seccomp CONFIG_PACKAGE_procd-ujail CONFIG_PACKAGE_libstdcpp CONFIG_KERNEL_KALLSYMS CONFIG_KERNEL_BPF_STREAM_PARSER CONFIG_KERNEL_MPTCP CONFIG_KERNEL_IPV6_MROUTE CONFIG_KERNEL_CC_OPTIMIZE_FOR_PERFORMANCE; do
  grep -q "^# ${k} is not set" .config && echo "      OFF ${k}" || { echo "      [!] ${k} 仍在配置中" >&2; BADCORE="${BADCORE} ${k}"; }
done
# DDNS 走 uclient-fetch + libustream-mbedtls，不引入 curl/libcurl（否则多 200KB+）
if grep -q '^CONFIG_PACKAGE_curl=y' .config; then
  echo "      [!] curl 被意外拉入" >&2; BADCORE="${BADCORE} curl"
else
  echo "      OFF CONFIG_PACKAGE_curl"
fi
# UPnP 只允许 nftables 版，iptables 变体被拉入说明依赖链走错了
for k in CONFIG_PACKAGE_miniupnpd-iptables CONFIG_PACKAGE_iptables; do
  if grep -q "^${k}=y" .config; then
    echo "      [!] ${k} 被意外拉入" >&2; BADCORE="${BADCORE} ${k}"
  else
    echo "      OFF ${k}"
  fi
done
# 冷启动修复相关改动自检: 任何一项没落到源码里都会让 zstd/裁剪失效, 直接中止
grep -q '^CONFIG_SQUASHFS_ZSTD=y' target/linux/generic/config-6.18 && echo "      OK  SQUASHFS_ZSTD=y (kernel)" || { echo "      [!] kernel config-6.18 未启用 SQUASHFS_ZSTD" >&2; BADCORE="${BADCORE} SQUASHFS_ZSTD"; }
grep -q '^# CONFIG_SQUASHFS_XZ is not set' target/linux/generic/config-6.18 && echo "      OK  SQUASHFS_XZ off" || { echo "      [!] SQUASHFS_XZ 未关闭" >&2; BADCORE="${BADCORE} SQUASHFS_XZ"; }
grep -q '^CONFIG_CC_OPTIMIZE_FOR_SIZE=y' target/linux/generic/config-6.18 && grep -q '^# CONFIG_CC_OPTIMIZE_FOR_PERFORMANCE is not set' target/linux/generic/config-6.18 && echo "      OK  kernel -Os (config-6.18)" || { echo "      [!] kernel config-6.18 未切换为 -Os" >&2; BADCORE="${BADCORE} kernel_Os"; }
grep -q 'zstd -Xcompression-level 19' include/image.mk && echo "      OK  image.mk zstd" || { echo "      [!] image.mk 未启用 zstd" >&2; BADCORE="${BADCORE} image.mk"; }
grep -q 'ZSTD_SUPPORT=1' tools/squashfs4/Makefile && echo "      OK  mksquashfs4 zstd" || { echo "      [!] mksquashfs4 未启用 ZSTD_SUPPORT" >&2; BADCORE="${BADCORE} mksquashfs4"; }
grep -q -- '-static-libstdc++' feeds/packages/net/zerotier/Makefile && echo "      OK  zerotier static-libstdc++" || { echo "      [!] zerotier 未静态链接 libstdc++" >&2; BADCORE="${BADCORE} zerotier"; }
grep -q 'ubus -t 60 call hostapd config_add' package/kernel/mac80211/files/lib/netifd/wireless/mac80211.sh && echo "      OK  hostapd ubus timeout 60s" || { echo "      [!] mac80211.sh ubus 超时未修改" >&2; BADCORE="${BADCORE} mac80211.sh"; }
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

# 内核 jffs2 (fs/jffs2/fs.c) 要求 flash_size >= 5 * erasesize, 即 rootfs_data 至少
# 5 个 erase block (5 * 64KiB = 320KiB), 否则挂载报 "Too few erase blocks" 并退回
# tmpfs overlay, 导致重启丢配置。
# 按 squashfs 实际结束位置推算 rootfs_data 大小并强制校验。
ROOT_SQFS=$(ls -1 build_dir/target-*/linux-ramips_mt7620/root.squashfs 2>/dev/null | head -1)
python3 - "${IMG}" "${ROOT_SQFS}" <<'PY'
import os, struct, sys
img, sqfs = sys.argv[1], sys.argv[2]
data = open(img, 'rb').read()
pos = data.find(b'hsqs')
if pos < 0 or not sqfs or not os.path.exists(sqfs):
    print('    [警告] 未能定位 squashfs, 跳过 rootfs_data 校验')
    sys.exit(0)
# squashfs 超级块: s_compression (u16 LE, 偏移 20): 1=gzip 2=lzma 3=lzo 4=xz 5=lz4 6=zstd
comp = struct.unpack_from('<H', data, pos + 20)[0]
comp_names = {1: 'gzip', 2: 'lzma', 3: 'lzo', 4: 'xz', 5: 'lz4', 6: 'zstd'}
print(f'    squashfs 压缩器: {comp_names.get(comp, comp)} (id={comp})')
if comp != 6:
    print('    [失败] squashfs 不是 zstd 压缩, 冷启动解压会退回 xz 慢速路径, 检查 image.mk/kernel 配置', file=sys.stderr)
    sys.exit(1)
end = pos + os.path.getsize(sqfs)
start = (end + 0xFFFF) // 0x10000 * 0x10000
rfs_data = 0x7B0000 - start
blocks = rfs_data // 0x10000
print(f'    squashfs 结束={end} (0x{end:x}), rootfs_data 起始=0x{start:x}, 大小={rfs_data} B ({blocks} 个 erase block)')
if blocks < 5:
    print(f'    [失败] jffs2 至少需要 5 个 erase block, 当前仅 {blocks} 个, 需再裁 {5*0x10000 - rfs_data} B' , file=sys.stderr)
    sys.exit(1)
if blocks < 6:
    print('    [提示] 仅剩 5 个 erase block (320KB), 刚好达到 jffs2 下限, 建议再裁 >= %d B 回到 6 块 (384KB)' % (6*0x10000 - rfs_data))
print(f'    [通过] rootfs_data = {blocks} 个 erase block (>= 5, jffs2 overlay 可正常挂载并持久保存配置)')
PY
echo "    [通过] 可以刷入。刷机前务必备份 /etc/config/zero 与 /etc/config, 并准备 TTL 救砖"
