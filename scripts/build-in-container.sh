#!/bin/sh
# Runs inside the build container. Inputs in /work/in (stock.bin,
# authorized_keys), cache in /work/cache, output in /work/out/$OUT_NAME.
set -eu
IN=/work/in OUT=/work/out CACHE=/work/cache
T=/tmp/mod   # unsquashfs must create device nodes, which the shared mount refuses
DB="$CACHE/dropbearmulti-${DROPBEAR_REV:-c5c9b90e}"

# The stock busybox sh is built without arithmetic: $((...)) is a syntax error there.
if grep -nE '^[^#]*\$\(\(' /repo/overlay/usr/bin/* /repo/overlay/usr/script/*; then
  echo "ERROR: \$((...)) in a device script; the stock shell cannot run it (use expr)" >&2; exit 1
fi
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
# Dropbear trusts authorized_keys only if every directory above it is owned by
# root (or the user) and not group/other-writable. Stock builds / and /usr as
# uid 1024 with /usr group-writable; the rootfs is a read-only squashfs, so
# owning them by root changes nothing that can be written at runtime.
chown 0:0 "$R" "$R/usr"
chmod 755 "$R" "$R/usr"
[ ! -e "$R/usr/sbin/dropbear" ] || { echo "ERROR: rootfs already has /usr/sbin/dropbear (already modded?)" >&2; exit 1; }
install -m 755 "$DB" "$R/usr/sbin/dropbearmulti"
ln -s dropbearmulti "$R/usr/sbin/dropbear"
ln -s ../sbin/dropbearmulti "$R/usr/bin/dropbearkey"
ln -s ../sbin/dropbearmulti "$R/usr/bin/scp"
install -m 755 /repo/overlay/usr/script/gn630v_ssh.sh "$R/usr/script/gn630v_ssh.sh"
install -m 644 /repo/overlay/usr/script/gn630v_rules.sh "$R/usr/script/gn630v_rules.sh"
echo "BLOCK_ISP_INBOUND=${BLOCK_ISP_INBOUND:-0}" > "$R/usr/etc/gn630v-stock-mod.conf"
echo "    BLOCK_ISP_INBOUND=${BLOCK_ISP_INBOUND:-0}"
install -m 755 /repo/overlay/usr/bin/gn630v-bootbank "$R/usr/bin/gn630v-bootbank"
# boot log readable in the logged-in stock web UI (Boa: DocumentRoot /boaroot/html, DefaultType text/plain)
[ -d "$R/boaroot/html" ] && [ ! -e "$R/boaroot/html/gn630v.txt" ]
ln -s /tmp/gn630v.log "$R/boaroot/html/gn630v.txt"
mkdir -p "$R/usr/etc/dropbear"
install -m 600 "$IN/authorized_keys" "$R/usr/etc/dropbear/authorized_keys"
# a build ID ties "gn630v-bootbank keep" to this exact build
printf '%s build %s\n' "$MOD_VERSION" "$(od -An -N8 -tx1 /dev/urandom | tr -d ' \n')" > "$R/usr/etc/gn630v-stock-mod.version"
python3 - "$R/usr/etc/init.d/rcS" <<'PY'
import sys
p = sys.argv[1]
s = open(p).read()
assert "gn630v" not in s, "rcS already has the mod's hooks"
# Trial boot: right after /usr/ubifs is mounted (it holds the keep marker),
# point the next boot back at the other bank unless this build is kept.
trial = "\n# gn630v-stock-mod: trial boot unless kept (gn630v-bootbank)\n/usr/bin/gn630v-bootbank boot &\n"
anchor = '\techo "!!!!!!!!!!WARNING:mount ubifs jffs2 fail!,mtd9 is reservearea!!!!!!!!!!!"\nfi\n'
assert s.count(anchor) == 1, "rcS: /usr/ubifs mount block not found"
s = s.replace(anchor, anchor + trial)
hook = "# gn630v-stock-mod: Dropbear SSH (LAN, public key only)\n/usr/script/gn630v_ssh.sh &\n\n"
anchor = 'if [ "$TCSUPPORT_WLAN" != "" ] ;then\necho "dut_status:loading" > /tmp/startup_finished'
assert s.count(anchor) == 1, "rcS: startup_finished block not found"
open(p, "w").write(s.replace(anchor, hook + anchor))
PY

echo "==> Repacking the rootfs (LZMA lc=0 lp=2 pb=2, 128 KiB blocks, no xattrs)"
mksquashfs "$R" "$T/mod.sqfs" -comp lzma -b 131072 -no-xattrs -noappend -no-progress >/dev/null
python3 /repo/scripts/tclinux.py replace-rootfs "$IN/stock.bin" "$T/mod.sqfs" "$OUT/$OUT_NAME"
python3 /repo/scripts/tclinux.py verify "$OUT/$OUT_NAME" --mod
rm -rf "$T"
