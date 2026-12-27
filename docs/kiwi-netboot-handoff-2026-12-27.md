= Kiwi netboot — handoff (2026-12-27)
:toc: left
:toclevels: 3
:icons: font

== Purpose

Handoff for resuming work on a new thread. Captures the session state after kiwi booted on its
internal disk (old generation), the framebuffer config identification, and the netinstall-mode
correction in ndh.

== Host and hardware

* *Kiwi*: iMac8,1 (iMac 24" early 2008), x86_64-linux, Radeon RV630 (radeon DRM), 1920x1200 panel.
* *Server*: Darwin host (bioskop or nikopol) on a private point-to-point Ethernet link.
* *Kernel*: 6.12.121, NixOS 26.11.20261214.58ac2f0, system generation 25.
* *Framebuffer (internal disk boot)*: `radeondrmfb`, single mode `U:1920x1200p-0`.
* Display manager: lightdm + Xorg on tty1, driver radeon (xf86-video-ati), KMS enabled, autologin zab (xfce).
* Network: wlan0 192.168.1.160/24, ens5 (wired, no IP). ZFS tank pool (sda2).

== Two distinct boot flows

[cols="2,3,3"]
|===
|Flow |Path |Framebuffer console in initrd?

|Apple NetBoot (UKI)
|EFI stub loads UKI (kernel + initrd + cmdline) over TFTP. Passes through EFI stub → `efifb` works (requires EFI stub per kernel docs). Needs `video=efifb:i20` for iMac 20"/24" (UGA, no GOP autodetect).
|Yes (efifb), but UKI limited to ~32 MB over TFTP (signed int16 block count).

|iPXE chainloading
|TFTP serves `ipxe.efi` (~1 MB) → iPXE fetches `vmlinuz` + `initrd.img` over HTTP. Kernel loaded directly, no EFI stub → no efifb. VGA text not activated by firmware. No framebuffer console during initrd.
|No. Screen black after "EFI stub: Loaded initrd".
|===

== Root cause (netinstall screen black)

In the iPXE flow, the kernel is loaded directly (not via EFI stub). The EFI firmware does not configure
the VGA text console. The kernel has no framebuffer console during initrd. `vga=0x318` does not work
(vesafb likely not compiled into the generic kernel). `fbcon=nodefer` (old boot.ipxe) forces fbcon to bind
immediately to a non-existent framebuffer → black screen; default deferred behavior is preferred.

== Commits pushed to develop (ndh)

Up to `b246e7f2` plus the integration commits:

* `b555e596` — conserve framebuffer console params in netinstall + integrate ipxe in bsdp server
* `96a865b6` — resolve earlyprintk conflict between kiwi profile and nerd-netboot base
* `ed0cdec5` — add ipxeBootUrl and http server to rescue-mode config
* `861574b3` — add video=efifb:i20 for iMac framebuffer console
* `b3fe644c` — serve ipxe over TFTP via ipxeImage option in netboot-server
* `da4ef3e7` — use pkgsCross.gnu64 for ipxe (aarch64-darwin host) [superseded]
* `b76d7d20` — allow unsupported system for ipxe cross-build on darwin
* `0a6ff126` — build ipxe on x86_64-linux via pkgsLinux and serve over TFTP
* `b246e7f2` — copy ipxe.efi from store path, not directory

== Changes made (ndh repo)

* `modules/nixos/netboot-initrd-install.nix` — no longer overwrites `boot.kernelParams`; uses
  `ndh.boot.kernelParams.extra` to preserve inherited console/framebuffer params.
* `hosts/kiwi/netboot.nix` — `earlyprintk = efi,keep`, `earlycon = efifb`, `keepBootcon = true`,
  `video=efifb:i20`, `nomodeset`.
* `modules/darwin/netboot-server.d/bsdp-server.py` — ipxe integration: `IPXE_BOOT_URL` placeholder,
  `is_ipxe` detection, conditional option 67.
* `modules/darwin/netboot-server.nix` — `ipxeBootUrl` option + `ipxeImage` option (nullOr path).
* `modules/darwin/rescue-mode.nix` — `ipxeBootUrl` + HTTP server (port 8080) + `ipxeImage` wired to
  `packages/ndh-ipxe`.
* `packages/ndh-ipxe/default.nix` — ipxe built on x86_64-linux via `pkgsLinux`.
* `modules/.common.d/nixpkgs-config.nix` — `allowUnsupportedSystem = true`.
* `flake/outputs.nix` — `pkgsLinux` specialArgs for rescue-mode.
* `docs/kiwi-snapshots/` — full kiwi snapshot (kernel logs, state, configs, nixstore).

== Current state

* BSDP server (ndh-managed): active, `IPXE_BOOT_URL` configured.
* TFTP: serves `ipxe.efi` (1.2 MB).
* HTTP: active (port 8080), serves `vmlinuz` + `initrd.img` + `boot.ipxe`.
* `boot.ipxe`: `console=tty0 vga=0x318 nomodeset earlyprintk=efi debug ignore_loglevel`.
* iPXE loads, initrd loads, but black screen (no VGA console).

== Key files

* `hosts/kiwi/netboot.nix` — kiwi framebuffer config.
* `modules/nixos/netboot-initrd-install.nix` — netinstall variant.
* `modules/nixos/boot-kernel-params.nix` — central kernel params.
* `modules/darwin/netboot-server.nix` — BSDP server module.
* `modules/darwin/rescue-mode.nix` — rescue/netinstall config.
* `modules/darwin/netboot-server.d/bsdp-server.py` — BSDP server.
* `packages/ndh-ipxe/default.nix` — ipxe package.
* `docs/kiwi-snapshots/` — kiwi snapshot.
* `docs/netboot-bringup.adoc` — full netboot documentation.

== Remaining solutions

1. Reduce UKI under 32 MB (Apple NetBoot flow with efifb) — needs squashfs store removal
   already done for netinstall; measure UKI size.
2. Force `vga=792` (decimal) + `video=vesafb` in iPXE flow.
3. Use current UKI (change TFTP to point at UKI instead of ipxe.efi) — Apple NetBoot flow.

== Decision (2026-12-27, continued)

The Apple NetBoot/UKI (efifb) flow is **not viable**: the served 1.2 MiB file is actually
`ipxe.efi` (because `ipxeImage` is set in `rescue-mode.nix`), and no kiwi-netinstall UKI is
built. The initrd is too large to fit under the 32 MB TFTP limit anyway. We stay on the iPXE flow.

The freeze in the iPXE flow was caused by `vga=792` + `video=vesafb` (vesafb is not built into
the generic NixOS kernel, so it hung). Removed both from `boot.ipxe`:

----
#!ipxe
dhcp
kernel http://172.32.0.1:8080/vmlinuz console=tty0 nomodeset earlyprintk=efi debug ignore_loglevel rd.shell rd.debug
initrd http://172.32.0.1:8080/initrd.img
boot
----

`/tmp/ipxe-http/boot.ipxe` updated (served by the HTTP daemon on :8080). The iPXE screen will
stay black (no framebuffer console in the iPXE flow), but it will no longer freeze; debugging
happens over SSH into the initrd (`rd.shell rd.debug`, sshd active in initrd) and via the kernel
logs.

== Next step

Reboot kiwi via iPXE and verify it no longer freezes; then reach the initrd over SSH to drive the
netinstall. If SSH is unreachable, add `ip=`/network debugging or check the initrd ssh keys.

== Runtime snapshot (kiwi, 2026-12-27)

* Kernel cmdline (internal disk): `console=tty0 earlyprintk=efi zfs.zfs_arc_max=... tsc=unstable ...`
* FB0: radeondrmfb, mode U:1920x1200p-0.
* Radeon DRM initializes ~+24s after boot; during initrd only VGA text + EFI console.
* Netconsole target: bioskop 192.168.1.129 (private link), port 6666.

== Notes for new thread

* Daemons (HTTP/TFTP) are managed by ndh via launchd — do not start manually.
* `rescue-mode.nix` covers both `netrescue` and `netinstall` variants via `cfg.variant`.
* iPXE flow has no framebuffer console during initrd (no EFI stub). Apple NetBoot flow
  (UKI) has efifb but is TFTP-limited to ~32 MB.
* The `memmap=16K$0x7b160000` param may interfere with stub initrd allocation.
* Netconsole is empty during initrd (no console output to stream).
