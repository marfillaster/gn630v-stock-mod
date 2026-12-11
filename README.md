# gn630v-stock-mod

Adds a Dropbear SSH server to the stock firmware of the **Skyworth GN630V** GPON ONT (EcoNet/Airoha EN7523, the AX3000 board `5800-2ATEN22`). The result is a stock image you install from the stock web UI into the inactive bank, so the original stock bank stays as it is.

Stock has no SSH server, and its build flags keep telnet off. This mod changes nothing else: the web UI, OMCI, TR-069, Wi-Fi and the header versions the OLT sees are the stock ones.

The repository contains no vendor firmware. You build the image from the stock bank of your own unit.

## What the mod adds

- `dropbearmulti` (Dropbear `c5c9b90e`, `dropbear`, `dropbearkey`, `scp`), a static 32-bit ARM musl binary built with Zig. Key exchange includes curve25519 and the mlkem768 hybrid.
- `/usr/script/gn630v_ssh.sh`, started in the background near the end of `/usr/etc/init.d/rcS`. It:
  - keeps host keys (`ed25519`, `ecdsa-p384`) and `authorized_keys` in `/usr/ubifs/dropbear/`, the jffs2 partition stock mounts read-write;
  - seeds `authorized_keys` from the key file you give `build.sh`;
  - runs Dropbear on port 22 with **public-key login only** (`-s`), as `admin` (uid 0, the only stock account);
  - every minute, restarts Dropbear if it has exited and keeps one `ACCEPT` rule for tcp/22 from `br+` (the LAN bridges) at the top of `INPUT`, since stock rebuilds its iptables chains when its configuration changes.
- `/usr/etc/gn630v-stock-mod.version`.

## How the image is built

A stock bank is a 256-byte `HDR2` header and a FIT holding `fdt@1`, `kernel@1` and `filesystem@1`, a squashfs rootfs. `build.sh`:

1. Reads the stock bank, from a GN630V running AlphaWRT over SSH or from a file, and saves it under `stock/`.
2. Unpacks the rootfs, adds the files above and the `rcS` hook, and repacks it with LZMA `lc=0 lp=2 pb=2`, 128 KiB blocks and no xattrs, matching stock. Upstream `mksquashfs` cannot set those LZMA options, so the build container patches squashfs-tools 4.6.1.
3. Replaces `filesystem@1`. It is the last image in the FIT, so the rootfs stays at the same offset, and only its sha1, the FDT sizes and the HDR2 length, rootfs length and CRC change. U-Boot reads each bank's FIT at boot and passes the rootfs offset and length to the kernel (`tclinux_info=`), so a resized rootfs needs no kernel change.
4. Checks the result the way the stock web UI and U-Boot do: `scripts/tclinux.py verify`.

Rebuilding the stock rootfs unchanged with steps 2 and 3 reproduces the stock image byte for byte.

## Requirements

- A GN630V that has run [AlphaWRT](https://github.com/idiazraz/gn630v-alphawrt) once, so one bank holds AlphaWRT and the other the original stock firmware, and SSH to it. Stock alone has no way to read its own flash. Or a stock bank dump you already have.
- `docker`, `podman` or Apple `container`, plus `python3` and `ssh` on the host.
- An OpenSSH public key.

Tested stock images are listed in `stock-versions.txt`. The build warns on any other image.

## Build

```sh
./build.sh --from-device root@192.168.1.1 --authorized-keys ~/.ssh/id_ed25519.pub
```

The script finds the bank whose header is not AlphaWRT, reads it over SSH, saves it as `stock/<version>-<customer-version>-<sha>-tclinux.bin`, and writes `dist/gn630v-<version>-<customer-version>-ssh-tclinux.bin`.

`stock/` holds vendor firmware and its factory defaults: keep it private and keep it, as it is also your way back. To rebuild from it later:

```sh
./build.sh --from-file stock/7.3.267.700_v013-V1.0.0.1-9b307e89-tclinux.bin --authorized-keys ~/.ssh/id_ed25519.pub
```

## Install

The stock web UI writes an upload to the **inactive** bank, switches the boot flag to it and reboots. Install from the stock firmware, not from AlphaWRT.

1. On AlphaWRT, boot the stock bank: `alphawrt-bootbank stock`, then `reboot`.
2. In the stock web UI, open the firmware upgrade page and upload `dist/gn630v-…-ssh-tclinux.bin`. Keep `tclinux` in the file name; the page rejects other names.
3. Stock writes the modded image over the AlphaWRT bank and boots it. The original stock bank is not written.
4. Log in: `ssh admin@<ONT LAN address>`, the address of the stock web UI.

## First boot

These depend on the running stock firmware and are checked on the first boot rather than at build time:

- **SSH reachable from the LAN:** if the connection times out, the LAN bridge is not named `br…`, or the stock ACL drops the port before `INPUT`. From the UART console, check `iptables -nvL INPUT` and `ifconfig`.
- **Persistent keys:** `grep /usr/ubifs /proc/mounts`. If `/usr/ubifs` is not mounted, the script falls back to `/tmp/dropbear`, and the host key changes on every boot.

If the image does not boot at all, U-Boot switches to the other bank by itself only when it cannot parse the image. A kernel or rcS failure needs the UART console (header `JM01`, 115200 8N1, 3.3 V) and the AlphaWRT [recovery steps](https://github.com/idiazraz/gn630v-alphawrt/blob/main/docs/RECOVERY.md).

## Manage keys

`authorized_keys` lives in `/usr/ubifs/dropbear/authorized_keys` and survives reboots and reinstalls of the mod. Edit it over SSH. Deleting it makes the next boot restore the key baked into the image.

## Revert

Upload the saved stock image, `stock/<version>-<customer-version>-<sha>-tclinux.bin`, in the web UI of the modded firmware. It is the original bank, so the web UI writes the same stock bytes into the inactive bank, the original stock one, and boots it.

To go back to AlphaWRT, revert to stock first, then upload the AlphaWRT `*-tclinux-factory.bin` from the stock web UI: it replaces the modded bank. Uploading it from the modded firmware would overwrite the original stock bank instead.

## Credits

The image format, U-Boot and web UI behaviour, and the recovery path come from [idiazraz/gn630v-alphawrt](https://github.com/idiazraz/gn630v-alphawrt) (`docs/HARDWARE.md`).

## License

[MIT](LICENSE). This repository contains no vendor firmware or binaries; you supply your own stock image.
