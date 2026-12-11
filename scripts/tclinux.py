#!/usr/bin/env python3
"""Read, check and rebuild a Skyworth GN630V stock firmware bank image (tclinux).

Layout: a 256-byte little-endian HDR2 header, then a FIT (flattened device tree)
holding fdt@1, kernel@1 and filesystem@1 (a squashfs rootfs), each with a sha1.
filesystem@1 is the last image in the FIT, so replacing it leaves everything in
front of it, including the rootfs offset, unchanged.

  tclinux.py info IMAGE
  tclinux.py verify IMAGE [--mod]          checks the stock web UI and U-Boot make
  tclinux.py extract-rootfs IMAGE OUT.sqfs
  tclinux.py replace-rootfs IMAGE NEW.sqfs OUT.bin
"""
import hashlib
import struct
import sys
import zlib

BANK_SIZE = 32 << 20
MODEL = b"EN7523,GN630"


def jamcrc(data):
    return zlib.crc32(data) ^ 0xFFFFFFFF


def load(path):
    img = bytearray(open(path, "rb").read())
    if img[:4] != b"HDR2":
        sys.exit(f"{path}: no HDR2 header")
    total = struct.unpack_from("<I", img, 8)[0]
    if total > len(img):
        sys.exit(f"{path}: header length 0x{total:x} is past the end of the file")
    return img[:total]


def walk_fit(fit):
    """Return {path:name: (len_field_offset, data_offset, length)}, offsets into fit."""
    ostruct, ostr = struct.unpack(">II", fit[8:16])
    props, path, p = {}, [], ostruct
    while True:
        tok = struct.unpack(">I", fit[p:p + 4])[0]
        p += 4
        if tok == 1:  # FDT_BEGIN_NODE
            e = fit.index(b"\0", p)
            path.append(bytes(fit[p:e]).decode())
            p = (e + 4) & ~3
        elif tok == 2:  # FDT_END_NODE
            path.pop()
        elif tok == 3:  # FDT_PROP
            ln, no = struct.unpack(">II", fit[p:p + 8])
            p += 8
            name = bytes(fit[ostr + no:fit.index(b"\0", ostr + no)]).decode()
            props["/".join(path[1:]) + ":" + name] = (p - 8, p, ln)
            p = (p + ln + 3) & ~3
        elif tok == 4:  # FDT_NOP
            pass
        elif tok == 9:  # FDT_END
            return props
        else:
            sys.exit(f"bad FDT token {tok} at 0x{p - 4:x}")


def prop(fit, props, key):
    _, off, ln = props[key]
    return bytes(fit[off:off + ln])


def squashfs_info(sq):
    comp, flags = struct.unpack_from("<HH", sq, 20)[0], struct.unpack_from("<H", sq, 24)[0]
    lzma = None
    if comp == 2:  # legacy LZMA: first metadata/data block starts after the 96-byte superblock
        p = sq[96]
        lzma = (p % 9, (p // 9) % 5, p // 45, struct.unpack_from("<I", sq, 97)[0])
    return comp, flags, lzma


def info(path):
    img = load(path)
    fit = img[0x100:]
    props = walk_fit(fit)
    version = img[0x10:0x30].split(b"\0")[0].strip().decode()
    customer = img[0x30:0x50].split(b"\0")[0].strip().decode()
    model = img[0x5C:0x7C].split(b"\0")[0].strip().decode()
    _, fs_off, fs_len = props["images/filesystem@1:data"]
    print(f"version {version}, customer version {customer}, model {model}")
    print(f"image 0x{len(img):x} bytes, rootfs 0x{fs_len:x} bytes at 0x{0x100 + fs_off:x}")
    return version, customer


def verify(path, mod=False):
    img = load(path)
    failed = []

    def check(cond, msg):
        print(("  ok   " if cond else "  FAIL ") + msg)
        if not cond:
            failed.append(msg)

    hlen, total, crc = struct.unpack_from("<III", img, 4)
    check(hlen == 0x100, "HDR2 header length 0x100")
    check(total <= BANK_SIZE, "image fits the 32 MiB bank")
    check(jamcrc(bytes(img[0x100:])) == crc, "HDR2 CRC (JAMCRC of the FIT)")
    check(img[0x5C:0x5C + len(MODEL)] == MODEL, "model EN7523,GN630")
    cv = img[0x30:0x50].split(b"\0")[0]
    check(len(cv) > 1 and cv.endswith(b"\n"), "customer version non-empty and newline-terminated")
    fit = img[0x100:]
    check(fit[:4] == b"\xd0\x0d\xfe\xed", "FIT at 0x100")
    check(struct.unpack(">I", fit[4:8])[0] == len(fit), "FIT size matches the HDR2 length")
    props = walk_fit(fit)
    check(0 <= fit.find(b"fdt@1\0", struct.unpack(">I", fit[8:12])[0]) < 0x800,
          "fdt@1 within the first 0x800 bytes U-Boot reads")
    for n in ("fdt@1", "kernel@1", "filesystem@1"):
        data = prop(fit, props, f"images/{n}:data")
        want = prop(fit, props, f"images/{n}/hash@1:value")
        algo = prop(fit, props, f"images/{n}/hash@1:algo").rstrip(b"\0")
        check(algo == b"sha1" and hashlib.sha1(data).digest() == want, f"{n} sha1")
    fs = prop(fit, props, "images/filesystem@1:data")
    check(fs[:4] == b"hsqs", "squashfs rootfs")
    check(struct.unpack_from("<I", img, 0x54)[0] == len(fs), "HDR2 rootfs length")
    comp, flags, lzma = squashfs_info(fs)
    check(comp == 2 and lzma and lzma[:3] == (0, 2, 2), "rootfs is LZMA lc=0 lp=2 pb=2 like stock")
    if mod:
        check(flags & 0x200 != 0, "rootfs has no xattr table, like stock")
    if failed:
        sys.exit(f"{path}: {len(failed)} check(s) failed")
    print("all checks passed")


def extract_rootfs(path, out):
    img = load(path)
    fit = img[0x100:]
    open(out, "wb").write(prop(fit, walk_fit(fit), "images/filesystem@1:data"))


def replace_rootfs(path, sqfs, out):
    img = load(path)
    new = open(sqfs, "rb").read()
    fit = img[0x100:]
    props = walk_fit(fit)
    len_off, data_off, old_len = props["images/filesystem@1:data"]
    hash_off = props["images/filesystem@1/hash@1:value"][1]
    if fit[data_off:data_off + 4] != b"hsqs" or hash_off < data_off:
        sys.exit("unexpected FIT layout: filesystem@1 is not a squashfs at the end")
    old_pad, new_pad = (old_len + 3) & ~3, (len(new) + 3) & ~3
    fit[data_off:data_off + old_pad] = new + b"\0" * (new_pad - len(new))
    struct.pack_into(">I", fit, len_off, len(new))
    delta = new_pad - old_pad
    fit[hash_off + delta:hash_off + delta + 20] = hashlib.sha1(new).digest()
    # FDT header: totalsize, off_dt_strings and size_dt_struct all move by delta
    for field in (4, 12, 36):
        struct.pack_into(">I", fit, field, struct.unpack_from(">I", fit, field)[0] + delta)
    fit = fit[:struct.unpack_from(">I", fit, 4)[0]]
    img = img[:0x100] + fit
    struct.pack_into("<I", img, 8, len(img))
    struct.pack_into("<I", img, 0x54, len(new))
    struct.pack_into("<I", img, 0xC, jamcrc(bytes(img[0x100:])))
    if len(img) > BANK_SIZE:
        sys.exit("rebuilt image does not fit the 32 MiB bank")
    open(out, "wb").write(img)


if __name__ == "__main__":
    a = sys.argv[1:]
    if a[:1] == ["info"] and len(a) == 2:
        info(a[1])
    elif a[:1] == ["verify"] and len(a) in (2, 3):
        verify(a[1], mod="--mod" in a)
    elif a[:1] == ["extract-rootfs"] and len(a) == 3:
        extract_rootfs(a[1], a[2])
    elif a[:1] == ["replace-rootfs"] and len(a) == 4:
        replace_rootfs(a[1], a[2], a[3])
    else:
        sys.exit(__doc__)
