#!/bin/sh
# Prepare the build environment inside a stock Alpine container: Zig as the
# 32-bit ARM musl cross compiler for Dropbear, qemu-arm to smoke-test it, and
# squashfs-tools patched to write LZMA with the stock rootfs's settings
# (lc=0 lp=2 pb=2); upstream mksquashfs has no LZMA tuning options. The
# squashfs-tools binaries are cached in /work/cache.
set -eu
SQUASHFS_TOOLS_REV="${SQUASHFS_TOOLS_REV:-4.6.1}"
SQ="/work/cache/squashfs-tools-$SQUASHFS_TOOLS_REV-lzma-lc0-lp2-pb2-$(uname -m)"

echo "==> Installing build packages"
apk add -q --no-cache autoconf build-base file git make python3 qemu-arm xz-dev zig zlib-dev >/dev/null

if [ ! -x "$SQ/mksquashfs" ] || [ ! -x "$SQ/unsquashfs" ]; then
  echo "==> Building squashfs-tools $SQUASHFS_TOOLS_REV with stock LZMA settings"
  rm -rf /tmp/sq
  git clone -q --depth 1 --branch "$SQUASHFS_TOOLS_REV" https://github.com/plougher/squashfs-tools /tmp/sq 2>/dev/null
  cd /tmp/sq/squashfs-tools
  sed -i 's/^\(\s*\)lzma_lzma_preset(&opt, LZMA_OPTIONS);/&\n\1opt.lc = 0; opt.lp = 2; opt.pb = 2;/' lzma_xz_wrapper.c
  grep -q 'opt.lc = 0; opt.lp = 2; opt.pb = 2;' lzma_xz_wrapper.c
  make -s -j"$(nproc)" LZMA_XZ_SUPPORT=1 XZ_SUPPORT=1 GZIP_SUPPORT=1 mksquashfs unsquashfs >/dev/null
  mkdir -p "$SQ"
  install -m 755 mksquashfs unsquashfs "$SQ/"
  cd /; rm -rf /tmp/sq
fi
install -m 755 "$SQ/mksquashfs" "$SQ/unsquashfs" /usr/local/bin/
