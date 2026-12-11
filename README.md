# gn630v-stock-mod

Adds a Dropbear SSH server to the stock firmware of the **Skyworth GN630V** GPON ONT (EcoNet/Airoha EN7523, the AX3000 board `5800-2ATEN22`). The result is a stock image you install from the stock web UI into the inactive bank, so the original stock bank stays as it is. Getting there takes four stages, all without UART: a one-time AlphaWRT bootstrap to read the stock bank, the build, a trial install that returns to stock on the next reboot, and `gn630v-bootbank keep` to make it permanent.

Stock has no SSH server, and its build flags keep telnet off. Apart from SSH, the boot-bank tool and the optional block on ISP-side management, the firmware stays stock: the web UI, OMCI, TR-069, Wi-Fi and the header versions the OLT sees are unchanged.

The repository contains no vendor firmware. You build the image from the stock bank of your own unit.

## What the mod adds

- `dropbearmulti` (Dropbear `c5c9b90e`, `dropbear`, `dropbearkey`, `scp`), a static 32-bit ARM musl binary built with Zig. Key exchange includes curve25519 and the mlkem768 hybrid.
- `/usr/script/gn630v_ssh.sh`, started in the background near the end of `/usr/etc/init.d/rcS`. It:
  - keeps host keys (`ed25519`, `ecdsa-p384`) and `authorized_keys` in `/usr/ubifs/dropbear/`, the jffs2 partition stock mounts read-write;
  - seeds `authorized_keys` from the key file you give `build.sh`;
  - runs Dropbear with **public-key login only** (`-s`);
  - keeps SSH **LAN-only** in two ways. Dropbear listens on `br0`'s IPv4 address alone (no IPv6 listener). Two rules at the top of `INPUT` accept tcp/22 from `br+` (the LAN bridges, Wi-Fi included) and drop it from everything else. Both are needed: the stock IPv4 `INPUT` policy is `ACCEPT` and its WAN rules (`nas*`) drop only its own service ports, not 22, and Linux accepts packets for the LAN address on any interface;
  - every 10 seconds, restarts Dropbear if it has exited or the LAN address changed, and puts its rules back at the top of `INPUT`, in order, if stock rebuilt its iptables chains. The rules are listed in `/usr/script/gn630v_rules.sh`.
- Optional, with `build.sh --block-isp-inbound`: no management from the ISP side. Rules on the WAN interfaces (`nas+`, and `ppp+` for PPPoE) drop new inbound TCP and UDP 7547. That covers TR-069 connection requests (tcp/udp 7547, which the stock firewall accepts from the WAN), the web UI on 80/443 (which it opens to the TR-069 management VLAN), and any other inbound TCP to the ONT. Forwarded traffic is not touched. The ONT still runs TR-069 outbound: it informs the ACS every interval, and the ACS can read and change settings in those sessions. What stops is the ISP starting a session or opening the web UI on demand, so an app that refreshes ONT data when opened (such as Converge's) shows data from the last periodic inform. IPv6 needs no rule: the stock `INPUT_SPI` chain already drops new connections that do not come from the LAN.
- `/usr/bin/gn630v-bootbank`, which picks the bank U-Boot boots next. It reads and writes the boot flag (one byte at offset `0x200000` of `reservearea`) with the vendor `/userfs/bin/mtd`, the same commands the stock firmware uses for its own bank switch.
  - `gn630v-bootbank boot` runs from `rcS` right after `/usr/ubifs` is mounted. Unless this build is kept, it points the next boot back at the other bank, the original stock. So the modded image boots in **trial mode**: a reboot or power loss returns to stock. It only writes after checking that the flag matches the bank U-Boot booted (`bootflag=` on the kernel command line) and that the other bank holds an image.
  - `gn630v-bootbank keep` makes the running build permanent: it points the flag at this bank and records the build ID in `/usr/ubifs/gn630v-stock-mod/keep`. A newly installed build starts in trial mode again.
  - `gn630v-bootbank stock` points the next boot at the original stock bank and drops the keep marker.
  - `gn630v-bootbank` on its own shows the running bank, the next boot and the mode.
- `/usr/etc/gn630v-stock-mod.version`, with a per-build ID and the variant (`ssh` or `ssh-blockisp`), and `/usr/etc/gn630v-stock-mod.conf` with the build options.
- Ownership: `/` and `/usr` are made `root:root`, mode 755. Stock builds them as uid 1024 with `/usr` group-writable, and Dropbear refuses `authorized_keys` below a directory like that. The rootfs is read-only, so this changes nothing that can be written at runtime.
- `/boaroot/html/gn630v.txt`, a link to `/tmp/gn630v.log`: the boot log of `gn630v-bootbank` and `gn630v_ssh.sh`. The stock web server serves it at `http://<ONT>/gn630v.txt`, readable from the LAN without logging in. It records the bank switch, Dropbear's start and errors, the firewall rules and the listening sockets, and holds no keys or passwords.

### Accounts

Stock writes its web UI accounts into `/etc/passwd` as system accounts, all uid 0 with `/bin/sh` and no `/etc/shadow` (on the Converge units: `admin`, `user` and `user3`). So `admin` over SSH is a root shell. Their web passwords do not open SSH, which takes keys only. One `authorized_keys` serves every user name, so your key also logs in as `user` or `user3`, with the same root shell. Stock still accepts those passwords on the serial console, where the weak factory ones are root logins: change them in the web UI.

## How the image is built

A stock bank is a 256-byte `HDR2` header and a FIT holding `fdt@1`, `kernel@1` and `filesystem@1`, a squashfs rootfs. `build.sh`:

1. Reads the stock bank, from a GN630V running AlphaWRT over SSH or from a file, and saves it under `stock/`.
2. Unpacks the rootfs, adds the files above and the two `rcS` hooks, and repacks it with LZMA `lc=0 lp=2 pb=2`, 128 KiB blocks and no xattrs, matching stock. Upstream `mksquashfs` cannot set those LZMA options, so the build container patches squashfs-tools 4.6.1.
3. Replaces `filesystem@1`. It is the last image in the FIT, so the rootfs stays at the same offset, and only its sha1, the FDT sizes and the HDR2 length, rootfs length and CRC change. U-Boot reads each bank's FIT at boot and passes the rootfs offset and length to the kernel (`tclinux_info=`), so a resized rootfs needs no kernel change.
4. Checks the result the way the stock web UI and U-Boot do: `scripts/tclinux.py verify`.

Rebuilding the stock rootfs unchanged with steps 2 and 3 reproduces the stock image byte for byte.

## Requirements

- A Skyworth GN630V on its stock firmware, and its stock web UI. The mod has been built and booted on a Converge (Philippines) unit; `stock-versions.txt` lists the stock images it has been built from.
- `docker`, `podman` or Apple `container`, plus `python3` and `ssh` on the host. The build runs in `alpine:3.22` and needs internet access to install packages and to clone squashfs-tools and Dropbear; both are cached in `cache/` after the first build.
- An OpenSSH public key.
- No UART: every step goes through the stock web UI or SSH.

The build warns on a stock image that is not in `stock-versions.txt`.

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
4. writes `dist/gn630v-<version>-<customer-version>-ssh-tclinux.bin` (`-ssh-blockisp-` with `--block-isp-inbound`).

If the session is cut before step 2, the device boots AlphaWRT again; run the script again.

`stock/` holds vendor firmware and its factory defaults: keep it private and keep it, as it is also your way back. To rebuild from it later:

```sh
./build.sh --from-file stock/7.3.267.700_v013-V1.0.0.1-9b307e89-tclinux.bin --authorized-keys ~/.ssh/id_ed25519.pub
```

## Stage 3: install (trial boot)

1. Reboot the bootstrap (or power-cycle it). It comes up on stock.
2. In the stock web UI, upload `dist/gn630v-…-tclinux.bin` on the firmware upgrade page. Stock writes it over the bootstrap's bank, switches to it and reboots. The original stock bank is not written.
3. The modded image boots in trial mode: early in boot it points the next boot back at stock, so a reboot or power loss returns to stock.
4. Log in: `ssh admin@<ONT LAN address>`, the address of the stock web UI (`admin` is uid 0: a root shell), and check:
   ```sh
   gn630v-bootbank
   # running:   bank B (HDR2 7.3.267.700_v013)
   # next boot: bank A
   # other:     bank A (HDR2 7.3.267.700_v013)
   # mode:      trial (a reboot returns to bank A; keep it with: gn630v-bootbank keep)
   ```
5. Plug the fibre back in.

If SSH does not answer, open `http://<ONT LAN address>/gn630v.txt`: the boot log shows how far the scripts got.

## Stage 4: keep it

When the modded image works for you, make it permanent over SSH:

```sh
gn630v-bootbank keep
```

From then on it boots the modded bank until you run `gn630v-bootbank stock`. Each new build starts in trial mode again, so repeat this after installing an update (see [Update the mod](#update-the-mod)).

In trial mode the boot flag points at the stock bank while the modded one runs. The stock OMCI agent reads the flag when it starts, so it may report the stock bank as the active image to the OLT. Both banks carry the same firmware version, so the OLT sees the same version either way.

## The stock bank while the mod runs

The examples below have the mod in bank B and the original stock in bank A; swap the letters if yours are the other way round (`gn630v-bootbank` shows which).

Reverting to stock copies nothing. `gn630v-bootbank stock`, or a reboot during a trial, only moves the boot flag to bank A, and U-Boot boots the stock firmware that has been there all along. The mod never writes bank A.

Bank A is also the inactive bank, and the stock firmware writes every new image to the inactive bank. While the mod runs in B, anything flashed lands in A:

| Flashed while the mod runs in B | Goes to | Result |
|---|---|---|
| The saved `stock/…-tclinux.bin`, via the web UI | bank A | The same bytes again: A stays the original stock and the flag moves to A. |
| A new mod build, via the web UI | bank A | Replaces the original stock. |
| The AlphaWRT factory image, via the web UI | bank A | Replaces the original stock. |
| Firmware the ISP pushes over OMCI | bank A | Replaces the original stock with the ISP's image, which the ISP may also activate. |

With the mod in B, bank A is the only copy of stock on the device. Off the device, keep the `stock/…-tclinux.bin` that `build.sh` saved: it can be flashed back from the web UI of whatever is running if bank A is ever overwritten.

## Update the mod

Install updates from stock, so they replace the old mod and not the original stock:

1. `gn630v-bootbank stock`, then `reboot`. The ONT comes up on the original stock in bank A.
2. In the stock web UI, upload the new `dist/gn630v-…-tclinux.bin`. Stock writes it to bank B over the old mod and boots it in trial mode.
3. `gn630v-bootbank keep` once it works.

`authorized_keys` and the host keys in `/usr/ubifs/dropbear/` carry over, so the host key stays the same.

## If something goes wrong

- **SSH does not answer:** read `http://<ONT>/gn630v.txt` first: it shows whether Dropbear started, its errors, and whether the rules are in place. Then reboot or power-cycle the ONT: a build that is not kept returns to stock.
- **`gn630v-bootbank` says the boot-time switch did not happen:** the next boot still goes to the modded bank. Run `gn630v-bootbank stock` to arm the return to stock, or keep the build.
- **Host key changes on every boot:** `/usr/ubifs` was not mounted, and the script fell back to `/tmp/dropbear`.
- **The modded image does not boot at all:** the trial switch runs from `rcS`, so a failure before `rcS` (the stock kernel unable to read the repacked rootfs) leaves the flag on the modded bank. That is the one case that needs the UART console (header `JM01`, 115200 8N1, 3.3 V) and the AlphaWRT [recovery steps](https://github.com/idiazraz/gn630v-alphawrt/blob/main/docs/RECOVERY.md); U-Boot switches banks by itself only when it cannot parse an image. The mod keeps the stock kernel, device tree and files, adds files, and repacks the rootfs with the stock compression settings. Anything that fails after the start of `rcS` is undone by a reboot.

## Manage keys

`authorized_keys` lives in `/usr/ubifs/dropbear/authorized_keys` and survives reboots and reinstalls of the mod. Edit it over SSH. Deleting it makes the next boot restore the key baked into the image.

## Revert

- **Trial build:** reboot.
- **Kept build:** `gn630v-bootbank stock`, then `reboot`.
- **Without SSH:** upload the saved `stock/…-tclinux.bin` in the web UI of the modded firmware. It is the original bank, so the web UI writes the same stock bytes into the inactive bank, the original stock one, and boots it.

To go back to AlphaWRT, revert to stock first, then upload the AlphaWRT `*-tclinux-factory.bin` from the stock web UI: it replaces the modded bank. Uploading it from the modded firmware would overwrite the original stock bank instead (see [The stock bank while the mod runs](#the-stock-bank-while-the-mod-runs)).

## Tests

The device scripts run on the stock busybox 1.00 `sh`, which has no `$((...))` and lacks `tr`, `tail`, `printf`, `xargs` and `grep -o`; the build refuses `$((...))` in them.

```sh
container run --rm -v "$PWD:/repo" docker.io/library/alpine:3.22 sh /repo/tests/test-bootbank.sh
container run --rm -v "$PWD:/repo" docker.io/library/alpine:3.22 sh /repo/tests/test-rules.sh
```

(`docker run` works the same way.) `test-bootbank.sh` runs `gn630v-bootbank` against a fake vendor `mtd` and simulated partitions: trial switch, keep, a new build after keep, stock, and the cases where it must not write. `test-rules.sh` runs the INPUT rule table against a fake `iptables`: with and without `--block-isp-inbound`, after a flush, and after a stock rule lands above the mod's.

## Credits

The image format, U-Boot and web UI behaviour, and the recovery path come from [idiazraz/gn630v-alphawrt](https://github.com/idiazraz/gn630v-alphawrt) (`docs/HARDWARE.md`).

## License

[MIT](LICENSE). This repository contains no vendor firmware or binaries; you supply your own stock image.
