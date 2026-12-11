#!/bin/sh
# Exercise overlay/usr/bin/gn630v-bootbank against a fake vendor mtd tool and a
# simulated reservearea/tclinux/tclinux_slave. Run in a busybox container:
#   container run --rm -v "$PWD:/repo" docker.io/library/alpine:3.22 sh /repo/tests/test-bootbank.sh
set -u
BB=/repo/overlay/usr/bin/gn630v-bootbank
T=$(mktemp -d)
FAIL=0
export GN630V_LOG="$T/log" GN630V_MTD="$T/mtd" GN630V_CMDLINE="$T/cmdline" GN630V_MOUNTS="$T/mounts" \
       GN630V_STATE="$T/ubifs/gn630v-stock-mod" GN630V_VERSION="$T/version"

cat > "$T/mtd" <<EOS
#!/bin/sh
# mtd [-q ...] readflash|writeflash <file> <n> <offset> <device>
while [ "\$1" = -q ]; do shift; done
case "\$1" in
readflash)  dd if="$T/part/\$5" of="\$2" bs=1 skip="\$4" count="\$3" 2>/dev/null ;;
writeflash) dd if="\$2" of="$T/part/\$5" bs=1 seek="\$4" count="\$3" conv=notrunc 2>/dev/null ;;
*) exit 1 ;;
esac
EOS
chmod 755 "$T/mtd"

setup() { # <running 0|1> <flag byte: 0|1|ff> <bank A has image: y|n> <bank B: y|n>
	rm -rf "$T/part" "$T/ubifs"; mkdir -p "$T/part" "$T/ubifs"
	echo "console=ttyS0 root=/dev/mtdblock6 ro bootflag=$1 serdes_sel=0" > "$T/cmdline"
	echo "/dev/mtdblock9 /usr/ubifs jffs2 rw 0 0" > "$T/mounts"
	echo "gn630v-stock-mod test build 1111" > "$T/version"
	dd if=/dev/zero bs=1024 count=2112 2>/dev/null | tr '\000' '\377' > "$T/part/reservearea"
	case "$2" in 0|1) printf %s "$2" | dd of="$T/part/reservearea" bs=1 seek=2097152 conv=notrunc 2>/dev/null ;; esac
	for b in tclinux:$3 tclinux_slave:$4; do
		if [ "${b#*:}" = y ]; then printf 'HDR2\000\001\000\000\000\000\000\000\000\000\000\0007.3.267.700_v013\n' > "$T/part/${b%:*}"
		else dd if=/dev/zero bs=48 count=1 2>/dev/null | tr '\000' '\377' > "$T/part/${b%:*}"; fi
	done
}
flag() { dd if="$T/part/reservearea" bs=1 skip=2097152 count=1 2>/dev/null; }
check() { # <description> <expected flag>
	got=$(flag)
	if [ "$got" = "$2" ]; then echo "ok   $1"; else echo "FAIL $1: flag '$got', want '$2'"; FAIL=1; fi
}

setup 1 1 y y; sh $BB boot >/dev/null;  check "fresh install in bank B: boot points back at A" 0
sh $BB | grep -q '^mode: *trial' && echo "ok   status shows trial" || { echo "FAIL status trial"; FAIL=1; }
sh $BB keep >/dev/null;                 check "keep points at B" 1
sh $BB boot >/dev/null;                 check "kept build: boot leaves the flag on B" 1
sh $BB | grep -q '^mode: *kept' && echo "ok   status shows kept" || { echo "FAIL status kept"; FAIL=1; }
echo "gn630v-stock-mod test build 2222" > "$T/version"
sh $BB boot >/dev/null;                 check "new build ID: trial again, points at A" 0
sh $BB keep >/dev/null; sh $BB stock >/dev/null; check "stock points at A" 0
[ ! -f "$GN630V_STATE/keep" ] && echo "ok   stock removes the keep marker" || { echo "FAIL keep marker left"; FAIL=1; }
setup 1 0 y y; sh $BB boot >/dev/null;  check "flag disagrees with bootflag=: never written" 0
setup 1 1 n y; sh $BB boot >/dev/null;  check "other bank has no image: stays on B" 1
setup 0 ff y y; sh $BB boot >/dev/null; check "erased flag counts as A; install in A points at B" 1
setup 1 0 y y; echo "" > "$T/mounts"
if sh $BB keep >/dev/null 2>&1; then echo "FAIL keep succeeded without /usr/ubifs"; FAIL=1; fi
check "keep refuses without /usr/ubifs: flag untouched" 0
[ ! -f "$GN630V_STATE/keep" ] && echo "ok   no keep marker without /usr/ubifs" || { echo "FAIL marker written"; FAIL=1; }
setup 1 1 y y; sh $BB | grep -q '^mode: *not kept, but' && echo "ok   status before the boot-time switch says so" || { echo "FAIL status before switch"; FAIL=1; }
sh $BB boot >/dev/null; echo "--- status output after boot:"; sh $BB; echo "---"
rm -rf "$T"
[ "$FAIL" = 0 ] && echo "all bootbank tests passed" || { echo "bootbank tests FAILED"; exit 1; }
