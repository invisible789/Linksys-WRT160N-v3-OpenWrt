# Linksys-WRT160N-v3-OpenWrt

OpenWrt image for the **Linksys WRT160N v3** (bcm47xx/mips74k: BCM4716 @ 300 MHz, BCM5325E 10/100 switch, 4 MiB serial flash,
32 MiB RAM) on OpenWrt's default bcm47xx kernel **6.18 (6.18.67 LTS)**, built with GitHub Actions from a pinned OpenWrt main commit.

The kernel is the one OpenWrt itself uses for bcm47xx: all 15 upstream target patches, upstream `config-6.18`, PREEMPT_NONE/TINY_RCU.
An earlier Linux 7.3.8 port (git history up to `a5959fa`) was dropped: on 7.3 four bcm47xx patches had to be left out and MIPS no
longer offers PREEMPT_NONE, for no gain on this device.

**Stock OpenWrt, no Wi-Fi.** All default packages are built in (dnsmasq, firewall4/nftables, odhcpd/odhcp6c, ppp/pppoe, ustp, apk,
uclient-fetch, ca-bundle) plus LuCI (the stock `luci` collection: web UI with firewall, PPP/IPv6 protocol and package-manager pages; workflow input `luci`, on by default) and the network config is OpenWrt's own: lan/wan from the bcm47xx board detection, LAN `192.168.1.1/24`
with DHCP server, WAN as DHCP client, firewall with NAT between them. Only the Wi-Fi (`kmod-b43`, `wpad-basic-mbedtls`) is left
out: the radio is 802.11g only and the Wi-Fi stack does not fit the flash.

| File | Purpose |
|---|---|
| `pins.env` | OpenWrt main `645a53a879` (2026-12-08, bcm47xx on 6.18.66), packages/LuCI feed commits (feeds only used with `luci=true`) |
| `patches/01-*` | `kernel-6.18`: 6.18.66 → **6.18.67**; the sha256 placeholder is filled by the workflow from kernel.org's signed `sha256sums.asc` |
| `patches/02-*` | removes OpenWrt's generic `pending-6.18/791` (tg3 57766 DMA mask), which no longer applies on 6.18.67; tg3 is not built for this device. Drop once OpenWrt moves to 6.18.67+ |
| `wrt160n.diffconfig` | Wi-Fi off, and the kernel size options OpenWrt normally sets only for `small_flash` targets (`-Os`, no kallsyms/debugfs/swap/cgroups/namespaces/seccomp/keys/MPTCP/multicast routing, stripped /proc) |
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

With the full default package set the image is expected to be tight or over the limit; the dry run only measures the kernel, the
full build's `post` check gives the real number. If it does not fit, the cheapest things to drop on a device behind another router:
`apk-mbedtls` + `libustream-mbedtls` + `ca-bundle` + `uclient-fetch` (no on-device package installs anyway), then `ppp`/`ppp-mod-pppoe`.

## Flashing and first boot

- Back up DD-WRT's config and `nvram show`. OpenWrt reads nvram (MAC address, board detection) but does not erase it.
- Check that your CFE does TFTP recovery (or have a 3.3 V USB-TTL serial adapter on the board header).
- Flash the `.bin` from DD-WRT's *Administration → Firmware Upgrade*, "After flashing, reset to: **Don't reset**".
- First boot: connect a PC to a LAN port (it gets an address by DHCP), `ssh root@192.168.1.1`, run `passwd`.
- The board detection reads the `vlan*ports` nvram variables, which DD-WRT may have changed; check `swconfig dev switch0 show`
  and `/etc/config/network` after the first boot.
- Behind the E8450 the stock config gives a second NAT and DHCP server (E8450 LAN → WRT160N WAN port). To use it as a plain
  switch/AP on the E8450's subnet instead, set `network.lan` to a static address in that subnet, disable DHCP on lan
  (`uci set dhcp.lan.ignore=1`), and connect the E8450 to a LAN port.
- Failsafe (hold reset during boot) gives `192.168.1.1` on the LAN ports.
