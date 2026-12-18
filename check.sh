#!/usr/bin/env bash
# Checks for the Linksys WRT160N v3 (bcm47xx/mips74k) OpenWrt build on the default bcm47xx kernel 6.18 (wired only, stock port layout).
#   check.sh pre  <openwrt-dir>   after patches + feeds + make defconfig
#   check.sh src  <openwrt-dir>   after "make target/linux/prepare": the prepared kernel source
#   check.sh cfg  <openwrt-dir>   after the kernel configure step: the final kernel .config
#   check.sh post <openwrt-dir>   after the build (image size against the flash, manifest, rootfs)
# LUCI=1 in the environment means the build includes LuCI. Exit code 0 only if every hard check passed.
set -u
STAGE="${1:?usage: check.sh pre|src|cfg|post <openwrt-dir>}"
DIR="${2:?usage: check.sh pre|src|cfg|post <openwrt-dir>}"
LUCI="${LUCI:-0}"
DEVICE=linksys_wrt160n-v3
cd "$DIR" || { echo "no such dir: $DIR"; exit 2; }

KSERIES=6.18
KVER=6.18.68   # must match target/linux/generic/kernel-6.18 (OpenWrt upstream)

# Flash: 4 MiB serial flash, 64 KiB erase blocks. CFE 0x000000-0x03FFFF, nvram in the last block 0x3F0000-0x3FFFFF.
# The TRX (Linksys .bin minus its 32-byte addpattern header) lives at 0x040000 and must end by 0x3F0000.
TRX_MAX=$((0x3B0000))   # 3866624 bytes = 3776 KiB
ERASE=$((0x10000))
JFFS2_MIN_BLOCKS=5      # below this the jffs2 overlay is not usable and OpenWrt falls back to a RAM overlay (settings not kept)

WANT="base-files busybox dropbear netifd uci procd fstools logd mtd swconfig nvram otrx kmod-gpio-button-hotplug kmod-leds-gpio"
NOT_WANTED="kmod-b43 kmod-mac80211 kmod-cfg80211 wpad-basic-mbedtls hostapd-common dnsmasq firewall4 nftables-json kmod-nft-core kmod-nft-offload odhcp6c odhcpd-ipv6only ppp ppp-mod-pppoe ustp apk-mbedtls uclient-fetch libustream-mbedtls ca-bundle libmbedtls"
LUCI_WANT="luci luci-light luci-base luci-mod-admin-full luci-mod-network luci-mod-status luci-mod-system luci-theme-bootstrap luci-app-firewall luci-app-package-manager luci-proto-ppp luci-proto-ipv6 rpcd rpcd-mod-rrdns uhttpd uhttpd-mod-ubus"
# Hardware/boot kernel options the WRT160N v3 needs (bcm47xx config-6.18 + mips74k/config-default); must be =y in the final kernel .config.
KCRIT="BCM47XX BCM47XX_BCMA BCM47XX_NVRAM BCM47XX_SPROM BCM47XX_WDT BCMA BCMA_HOST_SOC BCMA_DRIVER_MIPS BCMA_DRIVER_GPIO BCMA_DRIVER_GMAC_CMN
 BCMA_SFLASH BGMAC BGMAC_BCMA MTD_BCM47XXSFLASH MTD_BCM47XX_PARTS MTD_PARSER_TRX SWCONFIG SWCONFIG_B53 SWCONFIG_B53_PHY_DRIVER
 CPU_MIPS32_R2 CPU_LITTLE_ENDIAN SERIAL_8250 SQUASHFS JFFS2_FS MTD_SPLIT_SQUASHFS_ROOT"

fail=0
ok()   { echo "  ok    $*"; }
bad()  { echo "  FAIL  $*"; fail=1; }
warn() { echo "  warn  $*"; }
chk()  { local d="$1"; shift; if "$@" >/dev/null 2>&1; then ok "$d"; else bad "$d"; fi; }
soft() { local d="$1"; shift; if "$@" >/dev/null 2>&1; then ok "$d"; else warn "$d"; fi; }
has_glob() { compgen -G "$1" >/dev/null; }

kdir() { ls -d build_dir/target-*/linux-bcm47xx_mips74k/linux-$KSERIES.* 2>/dev/null | head -1; }

kernel_src_checks() {
  local ksrc
  ksrc=$(kdir)
  if [ -z "$ksrc" ]; then bad "prepared kernel source not found (run target/linux/prepare first)"; return; fi
  echo "[src] prepared kernel source ($ksrc)"
  chk "kernel source is $KVER" bash -c '[ "$(sed -n "s/^VERSION = //p;s/^PATCHLEVEL = //p;s/^SUBLEVEL = //p" "$1/Makefile" | head -3 | paste -sd.)" = "$2" ]' _ "$ksrc" "$KVER"
  chk "arch/mips/bcm47xx platform code" test -f "$ksrc/arch/mips/bcm47xx/setup.c"
  chk "bcma bus driver" test -f "$ksrc/drivers/bcma/main.c"
  chk "bcma serial flash (with the OpenWrt small-block table, patch 800)" grep -q 'bcma_sflash_st_tbl\|bcma_sflash_sst_tbl' "$ksrc/drivers/bcma/driver_chipcommon_sflash.c"
  chk "bgmac (BCM4716 GMAC) driver" test -f "$ksrc/drivers/net/ethernet/broadcom/bgmac-bcma.c"
  chk "bcm47xxpart MTD parser" test -f "$ksrc/drivers/mtd/parsers/bcm47xxpart.c"
  chk "bcm47xxsflash MTD driver" test -f "$ksrc/drivers/mtd/devices/bcm47xxsflash.c"
  chk "bcm47xx nvram driver" test -f "$ksrc/drivers/firmware/broadcom/bcm47xx_nvram.c"
  chk "b53 swconfig driver (BCM5325E)" test -f "$ksrc/drivers/net/phy/b53/b53_common.c"
  chk "swconfig core" test -f "$ksrc/drivers/net/phy/swconfig.c"
  chk "mtdsplit (rootfs_data split)" test -d "$ksrc/drivers/mtd/mtdsplit"
}

kernel_cfg_checks() {
  local ksrc cfg s
  ksrc=$(kdir)
  cfg="$ksrc/.config"
  if [ -z "$ksrc" ] || [ ! -f "$cfg" ]; then bad "kernel .config not found (run the kernel configure step first)"; return; fi
  echo "[cfg] final kernel .config ($cfg)"
  chk "kernel .config is for $KVER (mips)" grep -q "^# Linux/mips $KVER Kernel Configuration" "$cfg"
  for s in $KCRIT; do chk "CONFIG_$s=y" grep -q "^CONFIG_$s=y" "$cfg"; done
  chk "SSB off on mips74k (BCM4716 is bcma only)" bash -c '! grep -q "^CONFIG_SSB=y" "$1"' _ "$cfg"
  chk "no MPTCP in the kernel (OpenWrt small-flash default)" bash -c '! grep -qE "^CONFIG_MPTCP=y" "$1"' _ "$cfg"
  chk "CGROUPS, NAMESPACES, SECCOMP on (OpenWrt defaults kept for procd)" bash -c 'grep -q "^CONFIG_CGROUPS=y" "$1" && grep -q "^CONFIG_NAMESPACES=y" "$1" && grep -q "^CONFIG_SECCOMP=y" "$1"' _ "$cfg"
  chk "no kallsyms (size)" bash -c '! grep -q "^CONFIG_KALLSYMS=y" "$1"' _ "$cfg"
  chk "optimized for size (-Os)" grep -q '^CONFIG_CC_OPTIMIZE_FOR_SIZE=y' "$cfg"
  chk "non-preemptible kernel as upstream bcm47xx (PREEMPT_NONE=y, TINY_RCU=y)" bash -c 'grep -q "^CONFIG_PREEMPT_NONE=y" "$1" && grep -q "^CONFIG_TINY_RCU=y" "$1" && ! grep -qE "^CONFIG_(PREEMPT|PREEMPTION)=y" "$1"' _ "$cfg"
  chk "no wireless stack in the kernel" bash -c '! grep -qE "^CONFIG_(CFG80211|MAC80211|B43)=(y|m)" "$1"' _ "$cfg"
}

case "$STAGE" in
pre)
  echo "[pre] source tree"
  chk "bcm47xx default kernel is 6.18" grep -q '^KERNEL_PATCHVER:=6.18$' target/linux/bcm47xx/Makefile
  chk "bcm47xx config-6.18 and patches-6.18 (15 patches, all upstream)" bash -c 'test -f target/linux/bcm47xx/config-6.18 && [ "$(ls target/linux/bcm47xx/patches-6.18 | wc -l)" = 15 ]'
  chk "generic pending-6.18/791 (tg3) gone (upstream since 6.18.67)" test ! -e target/linux/generic/pending-6.18/791-tg3-Fix-DMA-allocations-on-57766-devices.patch
  chk "backport 786-01 carries the 6.18.68 phy_detach fix (upstream since a543300255)" grep -q "lockdep_rtnl_is_held() ||" target/linux/generic/backport-6.18/786-01-v7.4-net-phy-add-phy_detach_internal-helper.patch
  chk "kernel-6.18 is $KVER" grep -qx "LINUX_VERSION-6.18 = .${KVER##*.}" target/linux/generic/kernel-6.18
  chk "linux-$KVER hash resolved (no placeholder left)" grep -qE "^LINUX_KERNEL_HASH-${KVER//./\\.} = [0-9a-f]{64}$" target/linux/generic/kernel-6.18
  chk "device profile $DEVICE exists" grep -q "^TARGET_DEVICES += $DEVICE\$" target/linux/bcm47xx/image/mips74k.mk
  chk "files/ overlay: uci-defaults/90-wrt160n-switch present, mode 755" bash -c 'test "$(stat -c %a files/etc/uci-defaults/90-wrt160n-switch 2>/dev/null)" = 755'
  chk "files/ overlay holds only that script" bash -c '[ "$(find files -type f | wc -l)" = 1 ]'
  chk "90-wrt160n-switch is valid sh" sh -n files/etc/uci-defaults/90-wrt160n-switch
  if [ -f .config ]; then
    echo "[pre] .config after defconfig"
    chk "default kernel (no testing kernel)" bash -c '! grep -q "^CONFIG_TESTING_KERNEL=y" .config'
    chk "target bcm47xx/mips74k, device $DEVICE" grep -q "^CONFIG_TARGET_bcm47xx_mips74k_DEVICE_${DEVICE}=y" .config
    chk "small-flash kernel extras off (MPTCP, SEG6, L3 master)" bash -c '! grep -qE "^CONFIG_KERNEL_(MPTCP|IPV6_SEG6_LWTUNNEL|NET_L3_MASTER_DEV)=y" .config'
    chk "OpenWrt defaults kept: KERNEL_CGROUPS, KERNEL_NAMESPACES, KERNEL_SECCOMP" bash -c 'grep -q "^CONFIG_KERNEL_CGROUPS=y" .config && grep -q "^CONFIG_KERNEL_NAMESPACES=y" .config && grep -q "^CONFIG_KERNEL_SECCOMP=y" .config'
    for p in $WANT; do chk "package $p selected" grep -q "^CONFIG_PACKAGE_${p}=y" .config; done
    for p in $NOT_WANTED; do chk "package $p NOT selected" bash -c '! grep -q "^CONFIG_PACKAGE_$1=y" .config' _ "$p"; done
    if [ "$LUCI" = 1 ]; then for p in $LUCI_WANT; do chk "LuCI: $p selected" grep -q "^CONFIG_PACKAGE_${p}=y" .config; done; fi
    echo "  info  selected packages: $(grep -c '^CONFIG_PACKAGE_.*=y' .config)"
  else
    bad ".config missing (run make defconfig first)"
  fi
  ;;
src)
  kernel_src_checks
  ;;
cfg)
  kernel_cfg_checks
  ;;
post)
  echo "[post] build output"
  t=bin/targets/bcm47xx/mips74k
  img=$(ls $t/*"${DEVICE}"*squashfs*.bin 2>/dev/null | head -1)
  # component sizes first, so they are in the log even when the image is missing or too big
  k=$(ls build_dir/target-*/linux-bcm47xx_mips74k/vmlinux.lzma 2>/dev/null | head -1)
  r=$(ls build_dir/target-*/linux-bcm47xx_mips74k/root.squashfs* 2>/dev/null | head -1)
  [ -n "$k" ] && echo "  info  kernel vmlinux.lzma: $(stat -c %s "$k") bytes"
  [ -n "$r" ] && echo "  info  $(basename "$r"): $(stat -c %s "$r") bytes"
  if [ -n "$img" ]; then
    ok "image: $img"
    sz=$(stat -c %s "$img"); trx=$((sz - 32))
    chk "TRX magic HDR0 after the 32-byte Linksys header" bash -c '[ "$(dd if="$1" bs=1 skip=32 count=4 2>/dev/null)" = HDR0 ]' _ "$img"
    chk "TRX fits the flash: $trx <= $TRX_MAX bytes ($(( (TRX_MAX - trx) / 1024 )) KiB left)" test "$trx" -le "$TRX_MAX"
    # overlay size / boot path: verify-image.py (rootfs_data starts at the deadc0de mark right after the squashfs; the padjffs2
    # padding behind it is inside the TRX but becomes overlay space)
    vi="$(dirname "$0")/verify-image.py"
    if [ -f "$vi" ]; then
      if python3 "$vi" "$img" | sed 's/^/  /' | tee ../verify-image.log | grep -E 'FAIL|rootfs_data|decompressed kernel ends|IMAGE CHECK'; then :; fi
      chk "verify-image.py: boot path and overlay checks" grep -q 'ALL IMAGE CHECKS PASSED' ../verify-image.log
    fi
    (cd "$t" && sha256sum "$(basename "$img")" > SHA256SUMS.wrt160n && echo "  info  $(cat SHA256SUMS.wrt160n)")
  else
    bad "no *${DEVICE}*squashfs*.bin in $t"
  fi
  man=$(ls $t/*"${DEVICE}"*.manifest 2>/dev/null | head -1)
  if [ -n "$man" ]; then
    echo "[post] package manifest ($man)"
    for p in $WANT; do chk "manifest has $p" grep -qE "^${p}[0-9]* - " "$man"; done
    for p in $NOT_WANTED; do chk "manifest has NO $p" bash -c '! grep -qE "^$1[0-9]* - " "$2"' _ "$p" "$man"; done
    if [ "$LUCI" = 1 ]; then for p in $LUCI_WANT; do chk "manifest has $p" grep -qE "^${p}[0-9]* - " "$man"; done; fi
    chk "kernel in manifest is $KVER" grep -q "^kernel - $KVER" "$man"
    echo "  info  $(grep '^kernel - ' "$man")"
    echo "  info  $(grep -c ' - ' "$man") packages in image"
    # per-package size: the packed .apk of every manifest entry (compressed, close to what it adds to the squashfs)
    echo "[post] package sizes (packed .apk bytes, largest first)"
    tot=0; miss=""
    while read -r n _ v; do
      f=$(find bin/packages bin/targets/bcm47xx/mips74k/packages -name "${n}-${v}.apk" 2>/dev/null | head -1)
      if [ -n "$f" ]; then b=$(stat -c %s "$f"); tot=$((tot + b)); printf '%9d  %s\n' "$b" "$n"; else miss="$miss $n"; fi
    done < <(grep ' - ' "$man") | sort -rn > ../package-sizes.txt
    sed 's/^/  size  /' ../package-sizes.txt
    echo "  info  sum of packed packages: $(awk '{s+=$1} END {print s}' ../package-sizes.txt) bytes"
    [ -z "$miss" ] || echo "  info  no .apk found for:$miss"
  else
    bad "no manifest file found"
  fi
  kernel_src_checks
  kernel_cfg_checks
  root=$(ls -d build_dir/target-*/root-bcm47xx 2>/dev/null | head -1)
  if [ -n "$root" ]; then
    echo "[post] rootfs contents ($root) - warnings only"
    chk "rootfs: /etc/uci-defaults/90-wrt160n-switch, mode 755" bash -c 'test "$(stat -c %a "$1/etc/uci-defaults/90-wrt160n-switch" 2>/dev/null)" = 755' _ "$root"
    soft "swconfig"                 test -x "$root/sbin/swconfig"
    soft "nvram tool"               test -x "$root/usr/sbin/nvram"
    soft "otrx (sysupgrade)"        test -x "$root/usr/bin/otrx"
    soft "dropbear"                 test -x "$root/usr/sbin/dropbear"
    soft "NO dnsmasq"               bash -c '! test -e "$1/usr/sbin/dnsmasq"' _ "$root"
    soft "NO nft/fw4"               bash -c '! test -e "$1/usr/sbin/nft" && ! test -e "$1/sbin/fw4"' _ "$root"
    soft "NO hostapd/wpad"          bash -c '! test -e "$1/usr/sbin/wpad" && ! test -e "$1/usr/sbin/hostapd"' _ "$root"
    soft "NO b43 firmware"          bash -c '! test -d "$1/lib/firmware/b43"' _ "$root"
    if [ "$LUCI" = 1 ]; then soft "uhttpd" test -x "$root/usr/sbin/uhttpd"; fi
  else
    warn "rootfs dir not found (not fatal; manifest checks above still apply)"
  fi
  ;;
*)
  echo "usage: check.sh pre|src|cfg|post <openwrt-dir>"; exit 2 ;;
esac

echo
if [ "$fail" -eq 0 ]; then echo "ALL CHECKS PASSED ($STAGE)"; else echo "CHECKS FAILED ($STAGE) - do not flash"; fi
exit "$fail"
