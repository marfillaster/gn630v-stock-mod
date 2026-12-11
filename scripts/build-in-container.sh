#!/bin/sh
# Runs inside the build container. Inputs in /work/in (stock.bin,
# authorized_keys), cache in /work/cache, output in /work/out/$OUT_NAME.
set -eu
IN=/work/in OUT=/work/out CACHE=/work/cache
T=/tmp/mod   # unsquashfs must create device nodes, which the shared mount refuses
DB="$CACHE/dropbearmulti-${DROPBEAR_REV:-c5c9b90e}"

sh /repo/scripts/setup-builder.sh
python3 /repo/scripts/tclinux.py verify "$IN/stock.bin" >/dev/null || {
  python3 /repo/scripts/tclinux.py verify "$IN/stock.bin"; exit 1; }
[ -x "$DB" ] && [ "${REBUILD_DROPBEAR:-0}" = 0 ] || sh /repo/scripts/build-dropbear.sh "$DB"

echo "==> Unpacking the stock rootfs"
rm -rf "$T"; mkdir -p "$T"
python3 /repo/scripts/tclinux.py extract-rootfs "$IN/stock.bin" "$T/stock.sqfs"
unsquashfs -no-progress -d "$T/root" "$T/stock.sqfs" >/dev/null
R="$T/root"

echo "==> Adding Dropbear"
[ ! -e "$R/usr/sbin/dropbear" ] || { echo "ERROR: rootfs already has /usr/sbin/dropbear (already modded?)" >&2; exit 1; }
install -m 755 "$DB" "$R/usr/sbin/dropbearmulti"
ln -s dropbearmulti "$R/usr/sbin/dropbear"
ln -s ../sbin/dropbearmulti "$R/usr/bin/dropbearkey"
ln -s ../sbin/dropbearmulti "$R/usr/bin/scp"
install -m 755 /repo/overlay/usr/script/gn630v_ssh.sh "$R/usr/script/gn630v_ssh.sh"
mkdir -p "$R/usr/etc/dropbear"
install -m 600 "$IN/authorized_keys" "$R/usr/etc/dropbear/authorized_keys"
printf '%s\n' "$MOD_VERSION" > "$R/usr/etc/gn630v-stock-mod.version"
python3 - "$R/usr/etc/init.d/rcS" <<'PY'
import sys
p = sys.argv[1]
s = open(p).read()
hook = "# gn630v-stock-mod: Dropbear SSH (LAN, public key only)\n/usr/script/gn630v_ssh.sh &\n\n"
anchor = 'if [ "$TCSUPPORT_WLAN" != "" ] ;then\necho "dut_status:loading" > /tmp/startup_finished'
assert s.count(anchor) == 1, "rcS: startup_finished block not found"
assert "gn630v_ssh.sh" not in s, "rcS already has the hook"
open(p, "w").write(s.replace(anchor, hook + anchor))
PY

echo "==> Repacking the rootfs (LZMA lc=0 lp=2 pb=2, 128 KiB blocks, no xattrs)"
mksquashfs "$R" "$T/mod.sqfs" -comp lzma -b 131072 -no-xattrs -noappend -no-progress >/dev/null
python3 /repo/scripts/tclinux.py replace-rootfs "$IN/stock.bin" "$T/mod.sqfs" "$OUT/$OUT_NAME"
python3 /repo/scripts/tclinux.py verify "$OUT/$OUT_NAME" --mod
rm -rf "$T"
