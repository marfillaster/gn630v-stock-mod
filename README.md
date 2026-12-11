# gn630v-stock-mod

Adds a Dropbear SSH server to the stock firmware of the **Skyworth GN630V** GPON ONT (EcoNet/Airoha EN7523, the AX3000 board `5800-2ATEN22`). The result is a stock image you install from the stock web UI into the inactive bank, so the original stock bank stays as it is. Getting there takes three stages: a one-time AlphaWRT bootstrap to read the stock bank, the build, and the install, all without UART.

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

- A Skyworth GN630V on its stock firmware, and its stock web UI.
- `docker`, `podman` or Apple `container`, plus `python3` and `ssh` on the host.
- An OpenSSH public key.
- No UART: every step goes through the stock web UI or SSH.

Tested stock images are listed in `stock-versions.txt`. The build warns on any other image.

## Stage 1: bootstrap (AlphaWRT, unchanged)

Stock has no shell, so it cannot read its own flash. The bootstrap is the official [AlphaWRT](https://github.com/idiazraz/gn630v-alphawrt) release, used only to read the stock bank once. It installs from the stock web UI into the inactive bank and leaves the stock bank untouched.

1. Download `alphawrt-0.5.1-gn630v-tclinux-factory.bin` from the [v0.5.1 release](https://github.com/idiazraz/gn630v-alphawrt/releases/tag/v0.5.1) and check it:
   ```sh
   shasum -a 256 alphawrt-0.5.1-gn630v-tclinux-factory.bin
   # e98ab4f7963e7f4078c96ace73c62cb1a2d21ef2550ab8b3b690f4ed71790627
   ```
2. Unplug the fibre, so the bootstrap never registers on the ISP's network.
3. In the stock web UI, upload the factory image on the firmware upgrade page (keep `tclinux` in the file name). Stock writes it to the inactive bank and reboots into it.
4. Connect a computer to a LAN port. AlphaWRT is at `192.168.1.1`, user `root`, no password.

## Stage 2: build the modded stock image

```sh
./build.sh --from-device root@192.168.1.1 --authorized-keys ~/.ssh/id_ed25519.pub
```

The script:

1. finds the bank whose header is not AlphaWRT;
2. sets the boot flag to that stock bank with `alphawrt-bootbank`, so any reboot or power loss from then on boots stock (`--keep-boot-bank` skips this);
3. reads the stock bank over SSH and saves it as `stock/<version>-<customer-version>-<sha>-tclinux.bin`;
4. writes `dist/gn630v-<version>-<customer-version>-ssh-tclinux.bin`.

If the session is cut before step 2, the device boots AlphaWRT again; run the script again.

`stock/` holds vendor firmware and its factory defaults: keep it private and keep it, as it is also your way back. To rebuild from it later:

```sh
./build.sh --from-file stock/7.3.267.700_v013-V1.0.0.1-9b307e89-tclinux.bin --authorized-keys ~/.ssh/id_ed25519.pub
```

## Stage 3: install

1. Reboot the bootstrap (or power-cycle it). It comes up on stock.
2. In the stock web UI, upload `dist/gn630v-…-ssh-tclinux.bin` on the firmware upgrade page. Stock writes it over the bootstrap's bank, switches to it and reboots. The original stock bank is not written.
3. Plug the fibre back in.
4. Log in: `ssh admin@<ONT LAN address>`, the address of the stock web UI.

## If something goes wrong

- **SSH does not answer but the stock web UI does:** upload the saved `stock/…-tclinux.bin` in the web UI (see [Revert](#revert)). The usual causes are a LAN bridge not named `br…` or a stock ACL rule that drops the port before `INPUT`.
- **Host key changes on every boot:** `/usr/ubifs` was not mounted, and the script fell back to `/tmp/dropbear`.
- **The modded image does not boot at all:** this is the one case that needs the UART console (header `JM01`, 115200 8N1, 3.3 V) and the AlphaWRT [recovery steps](https://github.com/idiazraz/gn630v-alphawrt/blob/main/docs/RECOVERY.md). U-Boot switches banks by itself only when it cannot parse an image. The mod keeps the stock kernel, device tree and files, adds files, and repacks the rootfs with the stock compression settings, so this would take the stock kernel failing to read the repacked rootfs. The Dropbear start script runs in the background and cannot hold up boot.

## Manage keys

`authorized_keys` lives in `/usr/ubifs/dropbear/authorized_keys` and survives reboots and reinstalls of the mod. Edit it over SSH. Deleting it makes the next boot restore the key baked into the image.

## Revert

Upload the saved stock image, `stock/<version>-<customer-version>-<sha>-tclinux.bin`, in the web UI of the modded firmware. It is the original bank, so the web UI writes the same stock bytes into the inactive bank, the original stock one, and boots it.

To go back to AlphaWRT, revert to stock first, then upload the AlphaWRT `*-tclinux-factory.bin` from the stock web UI: it replaces the modded bank. Uploading it from the modded firmware would overwrite the original stock bank instead.

## Credits

The image format, U-Boot and web UI behaviour, and the recovery path come from [idiazraz/gn630v-alphawrt](https://github.com/idiazraz/gn630v-alphawrt) (`docs/HARDWARE.md`).

## License

[MIT](LICENSE). This repository contains no vendor firmware or binaries; you supply your own stock image.
