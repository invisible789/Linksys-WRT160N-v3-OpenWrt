# Linksys-WRT160N-v3-OpenWrt

OpenWrt image for the **Linksys WRT160N v3** (bcm47xx/mips74k: BCM4716 @ 300 MHz, BCM5325E 10/100 switch, 4 MiB serial flash,
32 MiB RAM) on OpenWrt's default bcm47xx kernel **6.18 (6.18.68 LTS)**, built with GitHub Actions from a pinned OpenWrt main commit.

The kernel is the one OpenWrt itself uses for bcm47xx: all 15 upstream target patches, upstream `config-6.18`, PREEMPT_NONE/TINY_RCU.
An earlier Linux 7.3.8 port (git history up to `a5959fa`) was dropped: on 7.3 four bcm47xx patches had to be left out and MIPS no
longer offers PREEMPT_NONE, for no gain on this device.

**Minimal wired image.** The network config is OpenWrt's stock one (lan/wan from the bcm47xx board detection, LAN `192.168.1.1/24`
static, WAN as DHCP client), but the package set is cut to what a wired switch behind the E8450 needs: no Wi-Fi, LuCI, firewall,
DHCP/DNS server, PPP, STP daemon or package manager. Managed over SSH with `uci`.

Why: the full OpenWrt default set was built and measured on this kernel. Without LuCI the image was 4,788,224 bytes, 900 KiB over
the flash (run 48639100062); with LuCI 5,246,976 bytes, 1348 KiB over (run 48612900368; LuCI alone is +448 KiB). Largest groups
(packed): firewall/nftables ~668 KB, apk + mbedtls + ca-bundle ~597 KB, PPP ~182 KB, dnsmasq ~150 KB, odhcpd/odhcp6c/ustp ~123 KB.

| File | Purpose |
|---|---|
| `pins.env` | OpenWrt main `14d187f4a3` (2026-12-14, bcm47xx on 6.18.67), packages/LuCI feed commits (feeds only used with `luci=true`) |
| `patches/01-*` | `kernel-6.18`: 6.18.67 → **6.18.68**; the sha256 placeholder is filled by the workflow from kernel.org's signed `sha256sums.asc`. Drop once OpenWrt main moves to 6.18.68+ (then the build is pure upstream) |
| `patches/02-*` | Refreshes OpenWrt's generic `backport-6.18/786-01` (phy_detach_internal() helper, v7.4) for 6.18.68, which carries the stable fix "don't require RTNL to detach a PHY from an unregistered netdev" into the moved code. Drop once OpenWrt refreshes it |
| `files/etc/uci-defaults/90-wrt160n-switch` | First boot only: puts switch ports 0–5 (WAN, LAN 1–4, CPU) in one untagged VLAN 1 (PVID 1), because DD-WRT's leftover NVRAM `vlan1ports=4 3 2 1 5*` makes `01_network` skip the switch setup and the BCM5325 then forwards only port↔CPU. `br-lan` stays on plain `eth0` (no 8021q needed). No-op on other boards or if a switch section exists |
| `wrt160n.diffconfig` | Minimal package set (Wi-Fi, router services and package manager off), and the kernel size options OpenWrt normally sets only for `small_flash` targets (`-Os`, no kallsyms/debugfs/swap/cgroups/namespaces/seccomp/keys/MPTCP/multicast routing, stripped /proc) |
| `check.sh` | pre / src / cfg / post checks; `post` fails if the TRX is larger than the flash (0x3B0000 bytes) and reports the room left for the jffs2 overlay |
| `.github/workflows/build-wrt160n.yml` | `dry_run=true`: patch, defconfig, source download, kernel prepare, config checks, real kernel compile (Debian mipsel gcc) and kernel LZMA size estimate; `false`: full build |

Logs of each run are pushed to branches `ci-logs-dry` / `ci-logs-build`.

## Flash budget

```
0x000000  CFE (256 KiB)
0x040000  TRX: lzma-loader + LZMA kernel + squashfs, then jffs2 overlay (rootfs_data) up to 0x3F0000
0x3F0000  nvram (64 KiB)
```
The TRX must be at most **0x3B0000 bytes (3776 KiB)**; the jffs2 overlay needs about 5 free 64 KiB blocks after it, otherwise
OpenWrt runs with a RAM overlay and settings are lost at reboot.

The post-build check prints every package's packed size (`package-sizes.txt` in the logs), and an image that fails the size
check is never uploaded.

## Flashing and first boot

- Back up DD-WRT's config and `nvram show`. OpenWrt reads nvram (MAC address, board detection) but does not erase it.
- Check that your CFE does TFTP recovery (or have a 3.3 V USB-TTL serial adapter on the board header).
- Flash the `.bin` from DD-WRT's *Administration → Firmware Upgrade*, "After flashing, reset to: **Don't reset**".
- First boot: there is no DHCP server. Give a PC a static address (e.g. `192.168.1.2/24`), connect it to a LAN port,
  `ssh root@192.168.1.1`, run `passwd`, then set the LAN address for the office network:
  ```
  uci set network.lan.ipaddr='<free address in the E8450 subnet>'
  uci set network.lan.gateway='<E8450 LAN address>'
  uci add_list network.lan.dns='<E8450 LAN address>'
  uci commit network && reload_config
  ```
  and connect the E8450 to one of the WRT160N's LAN ports.
- The board detection reads the `vlan*ports` nvram variables, which DD-WRT may have changed; check `swconfig dev switch0 show`
  and `/etc/config/network` after the first boot.
- Failsafe (hold reset during boot) gives `192.168.1.1` on the LAN ports.
