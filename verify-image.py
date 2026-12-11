#!/usr/bin/env python3
"""Offline boot-path check of a WRT160N v3 OpenWrt .bin (Linksys pattern header + TRX), before flashing.

Mirrors what CFE and OpenWrt's bcm47xx lzma-loader (target/linux/bcm47xx/image/lzma-loader) do with the image:
  CFE: checks the TRX CRC, gunzips partition 0 (loader.gz) and jumps to it
  loader: copies itself to 0x80d00000 (stack 0x80e00000), scans flash in 64 KiB steps for HDR0, takes the kernel from
          offsets[1] if offsets[1] <= 65536 (else offsets[0]), reads lc/lp/pb + 32-bit size from the LZMA header,
          decompresses to 0x80001000 and jumps there
  kernel: bcm47xxpart parses the TRX; rootfs = squashfs at offsets[2]; rootfs_data (jffs2) starts at the deadc0de mark
Usage: verify-image.py <image.bin> [unsquashfs-dir]   Exit 0 only if every hard check passes.
"""
import lzma, os, struct, subprocess, sys, zlib

FLASH_TRX_MAX = 0x3B0000            # 0x40000..0x3F0000 (CFE below, nvram above)
ERASE = 0x10000
LOADADDR, BZ_TEXT_START, BZ_STACK_START = 0x80001000, 0x80d00000, 0x80e00000
RAM_END = 0x80000000 + 32 * 1024 * 1024
JFFS2_MIN_BLOCKS = 5
DEVICE_ID, KVER = b"N150", "6.18.67"

fails = 0
def ok(m): print(f"  ok    {m}")
def bad(m):
    global fails; fails += 1; print(f"  FAIL  {m}")
def chk(c, m): ok(m) if c else bad(m)
def info(m): print(f"  info  {m}")

img = open(sys.argv[1], "rb").read()
print(f"[image] {sys.argv[1]}: {len(img)} bytes")

print("[linksys header]")
hdr = img[:32]
chk(hdr[:4] == DEVICE_ID, f"code pattern {hdr[:4]!r} == {DEVICE_ID!r} (what CFE / DD-WRT match for WRT160N v3)")
info(f"header bytes 4..12: {hdr[4:12].hex()}")

print("[trx]")
trx = img[32:]
magic, length, crc, flags_ver = struct.unpack_from("<4sIII", trx, 0)
offs = struct.unpack_from("<3I", trx, 16)
chk(magic == b"HDR0", "TRX magic HDR0")
chk(length == len(trx), f"TRX length field {length} == bytes after the Linksys header {len(trx)}")
raw = zlib.crc32(trx[12:length]) ^ 0xFFFFFFFF
chk(crc == raw, f"TRX CRC32 0x{crc:08x} matches the data (CFE rejects the image otherwise)")
info(f"flags/version 0x{flags_ver:08x}, offsets {[hex(o) for o in offs]}")
chk(length <= FLASH_TRX_MAX, f"TRX {length} <= {FLASH_TRX_MAX} bytes")
print("[partition 0: loader.gz, run by CFE]")
p0 = trx[offs[0]:offs[1]]
chk(p0[:2] == b"\x1f\x8b", "gzip magic")
try:
    loader = zlib.decompressobj(16 + zlib.MAX_WBITS).decompress(p0)   # trailing NUL/padding after the gzip stream is ignored
except Exception as e:
    loader = b""; bad(f"loader.gz does not gunzip: {e}")
chk(0 < len(loader) < 64 * 1024, f"loader {len(loader)} bytes, fits below the stack at 0x{BZ_STACK_START:x} when copied to 0x{BZ_TEXT_START:x}")

print("[partition 1: kernel, decompressed by the loader]")
chk(offs[1] <= 65536, f"offsets[1] = 0x{offs[1]:x} <= 65536, so the loader takes the kernel from offsets[1]")
p1 = trx[offs[1]:offs[2]]
props = p1[0]; lc, rest = props % 9, props // 9; lp, pb = rest % 5, rest // 5
info(f"LZMA props 0x{props:02x} (lc={lc} lp={lp} pb={pb}), dict {struct.unpack_from('<I', p1, 1)[0]}, header size 0x{struct.unpack_from('<Q', p1, 5)[0]:x}")
chk(props < 9 * 5 * 5, "valid LZMA properties byte")
try:
    k = lzma.LZMADecompressor(format=lzma.FORMAT_ALONE).decompress(p1)
    ok(f"kernel decompresses: {len(k)} bytes")
except Exception as e:
    k = b""; bad(f"kernel does not decompress: {e}")
end = LOADADDR + len(k)
chk(end < BZ_TEXT_START, f"decompressed kernel ends at 0x{end:08x}, below the loader at 0x{BZ_TEXT_START:x} (no overwrite while decompressing)")
chk(end < RAM_END, "kernel fits in 32 MiB RAM")
vpos = k.find(b"Linux version ")
ver = k[vpos:vpos + 120].split(b"\n")[0].decode(errors="replace") if vpos >= 0 else ""
chk(f"Linux version {KVER}" in ver, f"kernel banner: {ver}")
chk(b"noinitrd console=ttyS0,115200" in k, "built-in command line 'noinitrd console=ttyS0,115200'")

print("[partition 2: rootfs]")
p2 = trx[offs[2]:]
chk(p2[:4] == b"hsqs", "squashfs magic (little endian)")
inodes, mkfs, bsize, frags, comp, blog, flags, nids, major, minor = struct.unpack_from("<IIIIHHHHHH", p2, 4)
bytes_used = struct.unpack_from("<Q", p2, 40)[0]
chk((major, minor) == (4, 0), f"squashfs {major}.{minor}")
chk(comp == 4, f"compression id {comp} (4 = xz, built into the kernel: SQUASHFS_XZ=y)")
info(f"block size {bsize}, {inodes} inodes, bytes_used {bytes_used}")
dc = trx.find(b"\xde\xad\xc0\xde", offs[2] + bytes_used)
chk(dc >= 0, f"deadc0de jffs2 marker present at TRX offset 0x{dc:x}")
if dc >= 0:
    # after the marker: padjffs2 padding (0xff, with more deadc0de marks at 4/8/16/64/128/256 KiB boundaries) and the trx 4 KiB
    # rounding; all of it lies inside rootfs_data and is erased when mount_root formats the overlay on first boot
    tail = bytearray(trx[dc + 4:length]); marks = 0
    i = tail.find(b"\xde\xad\xc0\xde")
    while i >= 0:
        chk((dc + 4 + i) % 4096 == 0, f"extra deadc0de mark at TRX 0x{dc + 4 + i:x} is 4 KiB aligned"); marks += 1
        tail[i:i + 4] = b"\xff" * 4; i = tail.find(b"\xde\xad\xc0\xde", i + 4)
    chk(set(tail) <= {0x00, 0xff}, f"{len(tail)} bytes after the marker are only padding (0xff/0x00) plus {marks} more aligned marks")
    ov_start = 0x40000 + dc; ov_end = 0x40000 + FLASH_TRX_MAX
    blocks = (ov_end - ov_start) // ERASE
    chk(blocks >= JFFS2_MIN_BLOCKS, f"rootfs_data (jffs2 overlay) 0x{ov_start:x}-0x{ov_end:x}: {blocks} erase blocks, {blocks * 64} KiB (>= {JFFS2_MIN_BLOCKS})")
if len(sys.argv) > 2:
    print("[rootfs contents]")
    open("/tmp/rootfs.sqsh", "wb").write(p2[:bytes_used])
    # as root, so device nodes / ownership / xattrs can be created (a non-root extract exits non-zero on those alone)
    r = subprocess.run(["sudo", "-n", "unsquashfs", "-n", "-d", sys.argv[2], "/tmp/rootfs.sqsh"], capture_output=True, text=True)
    chk(r.returncode == 0, f"unsquashfs extracts the rootfs (exit {r.returncode})")
    if r.returncode != 0: print("\n".join("        " + l for l in (r.stdout + r.stderr).splitlines()[-15:]))
    subprocess.run(["sudo", "-n", "chmod", "-R", "a+rX", sys.argv[2]], capture_output=True)
    R = sys.argv[2]
    for p in ["sbin/init", "sbin/procd", "etc/preinit", "lib/preinit", "bin/busybox", "sbin/mount_root", "sbin/netifd",
              "sbin/swconfig", "usr/sbin/nvram", "usr/sbin/dropbear", "etc/inittab", "etc/board.d/01_network", "lib/preinit/01_sysinfo",
              "lib/upgrade/platform.sh", "sbin/sysupgrade", "usr/bin/otrx",
              "lib/netifd/proto/dhcp.sh", "sbin/udhcpc", "usr/share/udhcpc/default.script", "usr/sbin/ntpd", "sbin/firstboot"]:
        chk(os.path.lexists(os.path.join(R, p)), f"/{p}")
    ld = [f for f in os.listdir(os.path.join(R, "lib")) if f.startswith("ld-musl")]
    chk(bool(ld), f"musl dynamic loader {ld}")
    for m in ["leds-gpio", "gpio-button-hotplug"]:
        hits = [os.path.join(dp, f) for dp, _, fs in os.walk(os.path.join(R, "lib/modules")) for f in fs if f.startswith(m)]
        chk(bool(hits), f"module {m}: {[h[len(R):] for h in hits]}")
    sw = os.path.join(R, "etc/uci-defaults/90-wrt160n-switch")
    chk(os.path.isfile(sw) and (os.stat(sw).st_mode & 0o777) == 0o755, "/etc/uci-defaults/90-wrt160n-switch present, mode 755")
    if os.path.isfile(sw):
        t = open(sw).read()
        chk("set network.vlan1.ports='0 1 2 3 4 5'" in t and "WRT160N V3" in t, "switch script: all ports 0-5 in VLAN 1, WRT160N V3 only")
    net = open(os.path.join(R, "etc/board.d/01_network")).read()
    chk("configure_by_vlanports" in net, "board.d/01_network: lan/wan from nvram vlan*ports, fallback lan=eth0 (no boot dependency)")
    for gone in ["usr/sbin/dnsmasq", "sbin/fw4", "usr/sbin/nft", "usr/sbin/odhcpd", "usr/sbin/odhcp6c", "usr/sbin/pppd", "usr/bin/apk"]:
        chk(not os.path.lexists(os.path.join(R, gone)), f"not in image: /{gone}")
    init = sorted(os.listdir(os.path.join(R, "etc/init.d")))
    info(f"init scripts: {' '.join(init)}")
    pw = open(os.path.join(R, "etc/shadow")).read().split("\n")[0] if os.path.exists(os.path.join(R, "etc/shadow")) else ""
    info(f"root shadow entry: {pw[:20]}... (empty password until passwd)")

print("ALL IMAGE CHECKS PASSED" if fails == 0 else f"{fails} IMAGE CHECK(S) FAILED - do not flash")
sys.exit(1 if fails else 0)
