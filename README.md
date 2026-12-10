# Linksys-WRT160N-v3-OpenWrt

Experimental OpenWrt image for the **Linksys WRT160N v3** (bcm47xx/mips74k: BCM4716 @ 300 MHz, BCM5325E 10/100 switch,
4 MiB serial flash, 32 MiB RAM) on **Linux 7.3.8**, built the same way as `Z240_Kernel7`, `Mt6000_Kernel7` and `E8450_Kernel7`:
a pinned OpenWrt commit, vendored patches, `CONFIG_TESTING_KERNEL=y`, GitHub Actions.

**Use case: wired-only managed switch behind the E8450.** No Wi-Fi (the BCM4716 radio only has the `b43` driver, which is not
built), no routing, firewall, DHCP/DNS server or package manager. IPv6 stays in the kernel (OpenWrt no longer lets it be turned off), without MPTCP, multicast routing, SEG6 or L3 master devices. All five front ports (4x LAN + Internet) are one bridge.
LAN-to-LAN traffic stays inside the BCM5325E; the uplink is 100 Mbit/s by hardware.

| File | Purpose |
|---|---|
| `pins.env` | OpenWrt `899e928` (same base as the other 7.3 builds), packages/LuCI feed commits (feeds only used with `luci=true`) |
| `patches/01-*` | Linux 7.3 testing kernel for OpenWrt, the shared patch of the other 7.3 builds (7.3.8, sha256 placeholder filled by the workflow from kernel.org's signed `sha256sums.asc`). It already carries every MIPS-specific generic patch (102, 300-350, hack 300/301-02/301-03/960) |
| `patches/02-*` | bcm47xx 7.3 port: `patches-7.3` (the 15 target patches of 6.18), `config-7.3` (from `config-6.18`), `KERNEL_TESTING_PATCHVER:=7.3`, and the `kernel-build.mk` change the other 7.3 builds use (new 7.3 symbols take their Kconfig default) |
| `wrt160n.diffconfig` | Wired-only package set and the kernel size options OpenWrt normally sets only for `small_flash` targets (`-Os`, no kallsyms/debugfs/swap/cgroups/namespaces/seccomp/keys, stripped /proc) |
| `files/etc/uci-defaults/99-wrt160n-switch` | First boot: switch VLAN 1 = ports `0 1 2 3 4` + CPU port tagged (CPU port read from b53), `br-lan` on `eth0.1`, `wan`/`wan6` removed, management address DHCP or static from the workflow inputs |
| `check.sh` | pre / src / cfg / post checks; `post` fails if the TRX is larger than the flash (0x3B0000 bytes) and reports the room left for the jffs2 overlay |
| `.github/workflows/build-wrt160n-kernel7.yml` | `dry_run=true`: patches, defconfig, source download, kernel prepare, config checks, real kernel compile (Debian mipsel gcc) and kernel LZMA size estimate; `false`: full build |

Logs of each run are pushed to branches `ci-logs-dry` / `ci-logs-build`.

## Flash budget

```
0x000000  CFE (256 KiB)
0x040000  TRX: lzma-loader + LZMA kernel + squashfs, then jffs2 overlay (rootfs_data) up to 0x3F0000
0x3F0000  nvram (64 KiB)
```
The TRX must be at most **0x3B0000 bytes (3776 KiB)**; the jffs2 overlay needs about 5 free 64 KiB blocks after it, otherwise
OpenWrt runs with a RAM overlay and settings made after boot are lost at reboot. The management config is baked in as a
uci-defaults script, so the box comes up the same way on every boot either way.

## Before flashing

- Back up DD-WRT's config and nvram. OpenWrt reads nvram (MAC address, board detection) but does not erase it.
- Check that your CFE does TFTP recovery (or have a 3.3 V USB-TTL serial adapter on the board header): this kernel has not been
  booted on bcm47xx by anyone before.
- Flash the `.bin` from DD-WRT's *Administration → Firmware Upgrade* page (Linksys header + TRX, the same format as a stock image).
- After first boot: `ssh root@<address>`, then set a root password with `passwd` (dropbear accepts an empty password until you do).
- Failsafe (hold reset during boot) gives `192.168.1.1` on the LAN ports as usual.
