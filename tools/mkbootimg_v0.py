#!/usr/bin/env python3
"""Self-contained Android boot image (header v0) packer.

Why this exists: the CI runner (Ubuntu arm64) has no `mkbootimg` package, and
pulling Android's tooling just to concatenate a kernel with a header is a bad
trade. This implements only header v0 — which is all msm8916 aboot/lk2nd
understand — and its output is verified byte-for-byte against the official
`mkbootimg` from android-tools in scripts/10-verify-bootimg.sh.

Layout (all values little-endian):
    magic[8] "ANDROID!"
    kernel_size, kernel_addr, ramdisk_size, ramdisk_addr,
    second_size, second_addr, tags_addr, page_size,
    header_version, os_version, name[16], cmdline[512], id[8] u32, extra_cmdline[1024]
then page-aligned kernel, ramdisk, second.

usage:
    mkbootimg_v0.py --kernel K --output O [--ramdisk R] [--second S]
                    [--base 0x80000000] [--kernel_offset 0x00080000] ...
                    [--pagesize 2048] [--cmdline "..."] [--name "..."]
"""
import argparse
import hashlib
import struct
import sys

MAGIC = b"ANDROID!"
HEADER_V0_SIZE = 1632  # 8+4*10+16+512+32+1024


def pad(data: bytes, page: int) -> bytes:
    rem = len(data) % page
    return data if rem == 0 else data + b"\x00" * (page - rem)


def build_id(kernel: bytes, ramdisk: bytes, second: bytes) -> bytes:
    """SHA1 digest exactly as mkbootimg does, zero-padded to 32 bytes.

    mkbootimg always feeds three (blob, size) pairs into the hash, including
    the empty ramdisk and empty second stage as zero-length entries. Feeding
    only the non-empty blobs yields a different id (verified against the real
    tool: 'kernel + 3 sizes' matches, 'kernel + size' does not).
    """
    sha = hashlib.sha1()
    for blob in (kernel, ramdisk, second):
        if blob:
            sha.update(blob)
        sha.update(struct.pack("<I", len(blob)))
    return sha.digest().ljust(32, b"\x00")


def main() -> int:
    p = argparse.ArgumentParser()
    p.add_argument("--kernel", required=True)
    p.add_argument("--output", required=True)
    p.add_argument("--ramdisk")
    p.add_argument("--second")
    p.add_argument("--base", type=lambda v: int(v, 0), default=0x80000000)
    p.add_argument("--kernel_offset", type=lambda v: int(v, 0), default=0x00080000)
    p.add_argument("--ramdisk_offset", type=lambda v: int(v, 0), default=0x02000000)
    p.add_argument("--second_offset", type=lambda v: int(v, 0), default=0x00F00000)
    p.add_argument("--tags_offset", type=lambda v: int(v, 0), default=0x01E00000)
    p.add_argument("--pagesize", type=int, default=2048)
    p.add_argument("--cmdline", default="")
    p.add_argument("--name", default="")
    args = p.parse_args()

    if args.pagesize <= 0 or args.pagesize & (args.pagesize - 1):
        print("pagesize must be a power of two", file=sys.stderr)
        return 2

    kernel = open(args.kernel, "rb").read()
    ramdisk = open(args.ramdisk, "rb").read() if args.ramdisk else b""
    second = open(args.second, "rb").read() if args.second else b""

    kernel_addr = args.base + args.kernel_offset
    # mkbootimg zeroes the address of a component it was not given, rather
    # than recording the nominal load address. Android's bootloader ignores
    # these for absent parts, but matching keeps our image byte-identical to
    # the reference tool, which is how this packer is validated.
    ramdisk_addr = args.base + args.ramdisk_offset if ramdisk else 0
    second_addr = args.base + args.second_offset if second else 0
    tags_addr = args.base + args.tags_offset

    cmdline = args.cmdline.encode()
    if len(cmdline) > 512:
        print("cmdline does not fit in 512 bytes", file=sys.stderr)
        return 2
    name = args.name.encode()[:16]

    header = bytearray(HEADER_V0_SIZE)
    header[0:8] = MAGIC
    struct.pack_into("<I", header, 8, len(kernel))
    struct.pack_into("<I", header, 12, kernel_addr)
    struct.pack_into("<I", header, 16, len(ramdisk))
    struct.pack_into("<I", header, 20, ramdisk_addr)
    struct.pack_into("<I", header, 24, len(second))
    struct.pack_into("<I", header, 28, second_addr)
    struct.pack_into("<I", header, 32, tags_addr)
    struct.pack_into("<I", header, 36, args.pagesize)
    struct.pack_into("<I", header, 40, 0)   # header_version
    struct.pack_into("<I", header, 44, 0)   # os_version
    header[48:48 + len(name)] = name
    header[64:64 + len(cmdline)] = cmdline
    header[576:608] = build_id(kernel, ramdisk, second)
    # extra_cmdline (608..1632) intentionally empty

    out = bytearray()
    out += pad(bytes(header), args.pagesize)
    out += pad(kernel, args.pagesize)
    if ramdisk:
        out += pad(ramdisk, args.pagesize)
    if second:
        out += pad(second, args.pagesize)

    with open(args.output, "wb") as fh:
        fh.write(out)

    print(f"wrote {args.output}: {len(out)} bytes")
    print(f"  kernel {len(kernel)} @ 0x{kernel_addr:08x}")
    print(f"  ramdisk {len(ramdisk)} @ 0x{ramdisk_addr:08x}")
    print(f"  second {len(second)} @ 0x{second_addr:08x}")
    print(f"  tags @ 0x{tags_addr:08x}, page {args.pagesize}")
    return 0


if __name__ == "__main__":
    sys.exit(main())
