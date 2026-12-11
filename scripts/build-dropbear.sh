#!/bin/sh
# Build a static 32-bit ARM (soft-float EABI, musl) dropbearmulti with Zig.
# Usage: build-dropbear.sh OUT_BIN
set -eu
DROPBEAR_REPO="${DROPBEAR_REPO:-https://github.com/mkj/dropbear.git}"
DROPBEAR_REV="${DROPBEAR_REV:-c5c9b90e}"
OUT_BIN="$1"
WORK=/tmp/build-dropbear

rm -rf "$WORK"
mkdir -p "$WORK" "$(dirname "$OUT_BIN")"
echo "==> Cloning Dropbear ($DROPBEAR_REV)"
git clone -q "$DROPBEAR_REPO" "$WORK/db"
git -C "$WORK/db" checkout -q "$DROPBEAR_REV"
cd "$WORK/db"
cp /repo/patches/dropbear/localoptions.h localoptions.h

echo "==> Building dropbearmulti (arm-linux-musleabi, Cortex-A7 baseline)"
export CC="zig cc -target arm-linux-musleabi -mcpu=cortex_a7" AR="zig ar" RANLIB="zig ranlib"
CFLAGS="-Os -ffunction-sections -fdata-sections" \
LDFLAGS="-Wl,--gc-sections -s" \
  ./configure --host=arm-linux-musleabi --enable-static --disable-zlib \
    --disable-lastlog --disable-utmp --disable-utmpx --disable-wtmp \
    --disable-wtmpx --disable-pututline --disable-pututxline \
    >"$WORK/configure.log" 2>&1 || { tail -40 "$WORK/configure.log"; exit 1; }
make -j"$(nproc)" PROGRAMS="dropbear dropbearkey scp" MULTI=1 STATIC=1 >"$WORK/build.log" 2>&1 \
  || { tail -40 "$WORK/build.log"; exit 1; }

echo "==> Smoke-testing under qemu-arm"
qemu-arm ./dropbearmulti dropbear -V 2>&1 | head -1
qemu-arm ./dropbearmulti dropbearkey -t ed25519 -f "$WORK/testkey" >/dev/null
cp dropbearmulti "$OUT_BIN.tmp"
chmod 755 "$OUT_BIN.tmp"
mv "$OUT_BIN.tmp" "$OUT_BIN"
file "$OUT_BIN"
