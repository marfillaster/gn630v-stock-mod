#!/usr/bin/env bash
# Build a Skyworth GN630V stock firmware image with Dropbear SSH added, from the
# stock bank of a GN630V running AlphaWRT (read over SSH) or from a bank dump.
set -euo pipefail

REPO_DIR="$(cd "$(dirname "$0")" && pwd)"
cd "$REPO_DIR"

FROM_DEVICE=""
FROM_FILE=""
KEEP_BOOT_BANK=0
BLOCK_ISP_INBOUND=0
AUTH_KEYS=""
OUT_DIR="$REPO_DIR/dist"
CACHE_DIR="$REPO_DIR/cache"
RUNTIME="${CONTAINER_RUNTIME:-}"
REBUILD_DROPBEAR=0
DROPBEAR_REV="c5c9b90e"
BUILDER_IMAGE="docker.io/library/alpine:3.22"

usage() {
  cat <<'EOF'
Usage: ./build.sh (--from-device <ssh-target> | --from-file <stock.bin>) --authorized-keys <file> [options]

Input (one of):
  --from-device <target>    SSH target of a GN630V running AlphaWRT (the bootstrap), e.g.
                            root@192.168.1.1. The stock bank is found by its header, set as
                            the next boot bank, and read into ./stock/.
  --from-file <file>        A stock bank image (HDR2 tclinux), e.g. one saved earlier in ./stock/.

Required:
  --authorized-keys <file>  OpenSSH public key(s) allowed to log in as admin (baked into the image).

Options:
  --out-dir <dir>           Output directory (default: ./dist)
  --cache-dir <dir>         Cache for the Dropbear build (default: ./cache)
  --runtime <name>          docker, podman or container (Apple); auto-detected
  --rebuild-dropbear        Rebuild Dropbear even if cached
  --block-isp-inbound       Drop new inbound TCP and UDP 7547 on the WAN interfaces: no
                            TR-069 connection requests and no web UI from the ISP side
                            (outbound informs still run). Adds "-blockisp" to the name.
  --keep-boot-bank          With --from-device: leave the boot flag as it is (by default
                            the next boot goes to the stock bank)
  -h, --help                Show this help
EOF
}

while [ $# -gt 0 ]; do
  case "$1" in
    --from-device)      FROM_DEVICE="$2"; shift 2 ;;
    --from-file)        FROM_FILE="$2"; shift 2 ;;
    --authorized-keys)  AUTH_KEYS="$2"; shift 2 ;;
    --out-dir)          OUT_DIR="$2"; shift 2 ;;
    --cache-dir)        CACHE_DIR="$2"; shift 2 ;;
    --runtime)          RUNTIME="$2"; shift 2 ;;
    --rebuild-dropbear) REBUILD_DROPBEAR=1; shift ;;
    --keep-boot-bank)   KEEP_BOOT_BANK=1; shift ;;
    --block-isp-inbound) BLOCK_ISP_INBOUND=1; shift ;;
    -h|--help)          usage; exit 0 ;;
    *)                  echo "Unknown option: $1" >&2; usage; exit 1 ;;
  esac
done

if [ -n "$FROM_DEVICE" ] && [ -n "$FROM_FILE" ] || [ -z "$FROM_DEVICE$FROM_FILE" ]; then
  echo "ERROR: give exactly one of --from-device or --from-file" >&2; usage; exit 1
fi
[ -n "$AUTH_KEYS" ] && [ -s "$AUTH_KEYS" ] || { echo "ERROR: --authorized-keys <file> is required" >&2; exit 1; }
grep -qE '^(ssh-(ed25519|rsa)|ecdsa-sha2-nistp(256|384|521)) ' "$AUTH_KEYS" \
  || { echo "ERROR: $AUTH_KEYS has no OpenSSH public key line" >&2; exit 1; }
if grep -q 'PRIVATE KEY' "$AUTH_KEYS"; then echo "ERROR: $AUTH_KEYS is a private key" >&2; exit 1; fi

if [ -z "$RUNTIME" ]; then
  for rt in docker podman container; do
    if command -v "$rt" >/dev/null 2>&1; then RUNTIME="$rt"; break; fi
  done
fi
[ -n "$RUNTIME" ] || { echo "ERROR: no container runtime (docker, podman or Apple container)" >&2; exit 1; }

mkdir -p "$OUT_DIR" "$CACHE_DIR" "$REPO_DIR/stock"
OUT_DIR="$(cd "$OUT_DIR" && pwd)"
CACHE_DIR="$(cd "$CACHE_DIR" && pwd)"
WORK="$(mktemp -d "${TMPDIR:-/tmp}/gn630v-stock-mod.XXXXXX")"
trap 'rm -rf "$WORK"' EXIT
mkdir -p "$WORK/in"

# Save a bank image trimmed to its HDR2 length under ./stock/<version>-<customer>-<sha8>-tclinux.bin
save_stock() {
  python3 -I - "$1" "$REPO_DIR/stock" <<'PY'
import hashlib, os, struct, sys
raw, outdir = sys.argv[1:3]
d = open(raw, "rb").read()
if d[:4] != b"HDR2": sys.exit("ERROR: not an HDR2 bank image")
d = d[:struct.unpack_from("<I", d, 8)[0]]
ver = d[0x10:0x30].split(b"\0")[0].strip().decode()
cv = d[0x30:0x50].split(b"\0")[0].strip().decode()
h = hashlib.sha256(d).hexdigest()
p = os.path.join(outdir, f"{ver}-{cv}-{h[:8]}-tclinux.bin")
open(p, "wb").write(d)
print(p)
PY
}

if [ -n "$FROM_DEVICE" ]; then
  echo "==> Finding the stock bank on $FROM_DEVICE"
  MTD="$(ssh "$FROM_DEVICE" cat /proc/mtd)"
  mtd_of() { printf '%s\n' "$MTD" | awk -v n="\"$1\"" '$4 == n { sub(/^mtd/, "", $1); sub(/:$/, "", $1); print $1 }'; }
  STOCK_PARTS=""
  for bank in a b; do
    sfx=""; [ "$bank" = b ] && sfx="_b"
    k=$(mtd_of "kernel$sfx"); r=$(mtd_of "alphawrt_rootfs$sfx"); d=$(mtd_of "alphawrt_data$sfx")
    [ -n "$k" ] && [ -n "$r" ] && [ -n "$d" ] || { echo "ERROR: $FROM_DEVICE has no AlphaWRT bank-$bank partitions" >&2; exit 1; }
    # "<magic> <version>" from the bank's HDR2 header (version at 0x10)
    hdr="$(ssh "$FROM_DEVICE" "dd if=/dev/mtd$k bs=48 count=1 2>/dev/null" | python3 -I -c '
import sys; h = sys.stdin.buffer.read(48)
print(h[:4].decode("latin-1"), h[16:48].split(b"\0")[0].strip().decode("latin-1") or "?")')"
    magic="${hdr%% *}"; ver="${hdr#* }"
    echo "    bank $bank: $magic $ver"
    if [ "$magic" = HDR2 ] && [ "$ver" != "?" ] && [ "${ver#AlphaWRT}" = "$ver" ]; then
      [ -z "$STOCK_PARTS" ] || { echo "ERROR: both banks look like stock firmware" >&2; exit 1; }
      STOCK_PARTS="/dev/mtd$k /dev/mtd$r /dev/mtd$d"; STOCK_BANK=$bank
    fi
  done
  [ -n "$STOCK_PARTS" ] || { echo "ERROR: no stock bank found on $FROM_DEVICE" >&2; exit 1; }
  # The bootstrap is only needed for this read: point the boot flag back at the
  # stock bank first, so any reboot or power loss from here on boots stock.
  if [ "$KEEP_BOOT_BANK" = 0 ]; then
    echo "==> Setting the next boot to the stock bank ($STOCK_BANK)"
    ssh "$FROM_DEVICE" "alphawrt-bootbank $STOCK_BANK" | sed 's/^/    /'
    ssh "$FROM_DEVICE" alphawrt-bootbank | grep -q "^next boot: bank $STOCK_BANK\$" \
      || { echo "ERROR: the next boot bank is not $STOCK_BANK; check alphawrt-bootbank on the device" >&2; exit 1; }
  fi
  echo "==> Reading stock bank $STOCK_BANK ($STOCK_PARTS)"
  ssh "$FROM_DEVICE" "cat $STOCK_PARTS" > "$WORK/raw.bin"
  FROM_FILE="$(save_stock "$WORK/raw.bin")"
  echo "    saved $FROM_FILE (keep it private: it holds vendor firmware and ISP defaults)"
fi

[ -f "$FROM_FILE" ] || { echo "ERROR: file not found: $FROM_FILE" >&2; exit 1; }
STOCK="$(save_stock "$FROM_FILE")"
SHA="$(python3 -I -c 'import hashlib,sys;print(hashlib.sha256(open(sys.argv[1],"rb").read()).hexdigest())' "$STOCK")"
if grep -q "^$SHA " stock-versions.txt; then
  echo "==> Stock image $(basename "$STOCK") is a tested version"
else
  echo "WARNING: stock image $(basename "$STOCK") (sha256 $SHA) is not in stock-versions.txt; the mod has not been tested on it" >&2
fi
cp "$STOCK" "$WORK/in/stock.bin"
cp "$AUTH_KEYS" "$WORK/in/authorized_keys"
STOCK_STEM="$(basename "$STOCK" -tclinux.bin)"
VARIANT="ssh"; [ "$BLOCK_ISP_INBOUND" = 1 ] && VARIANT="ssh-blockisp"
OUT_NAME="gn630v-${STOCK_STEM%-*}-$VARIANT-tclinux.bin"
MOD_VERSION="gn630v-stock-mod $(git -C "$REPO_DIR" describe --always --dirty 2>/dev/null || echo unknown) dropbear-$DROPBEAR_REV $VARIANT"

echo "==> Building in $BUILDER_IMAGE ($RUNTIME)"
mkdir -p "$WORK/out" "$WORK/cache"
cp -Rp "$CACHE_DIR"/. "$WORK/cache/" 2>/dev/null || true
"$RUNTIME" run --rm \
  -v "$REPO_DIR:/repo" -v "$WORK:/work" \
  -e "OUT_NAME=$OUT_NAME" -e "MOD_VERSION=$MOD_VERSION" \
  -e "DROPBEAR_REV=$DROPBEAR_REV" -e "REBUILD_DROPBEAR=$REBUILD_DROPBEAR" \
  -e "BLOCK_ISP_INBOUND=$BLOCK_ISP_INBOUND" \
  "$BUILDER_IMAGE" sh /repo/scripts/build-in-container.sh
cp -Rp "$WORK/cache"/. "$CACHE_DIR/" 2>/dev/null || true
cp "$WORK/out/$OUT_NAME" "$OUT_DIR/$OUT_NAME"

echo
ls -lh "$OUT_DIR/$OUT_NAME"
python3 -I -c 'import hashlib,sys;print("sha256:", hashlib.sha256(open(sys.argv[1],"rb").read()).hexdigest())' "$OUT_DIR/$OUT_NAME"
echo "Stock image for reverting: $STOCK"
