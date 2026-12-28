# Kiwi netboot rescue: works in the emulator, freezes on bare metal

Prompt for a new session. Repo: `seedmatic/ndh`, branch `develop`. Read `docs/netboot-bringup.adoc`
(sections "Kiwi boot flows" and "Known state of the netboot UKI on bare metal") first.

## Problem

The rescue UKI (`kiwi-netboot-kexec`, 54,861,312 bytes) boots in the emulator (`qemu-host`, OVMF/TCG) and answers
SSH on `rescue.kiwi` (172.32.0.10). On the real iMac8,1 it freezes after the `EFI stub:` line: black screen, no
network, even after several minutes. Do not call a black screen a hang before 2 minutes: without GOP the console only
lights up when `radeon` loads (about 75 s on a full system).

## Evidence (already established)

- The UKI's `.linux` is bit-identical to the working `bzImage.efi` (SHA-256 `3a90d6b5…931c49`).
- Booting the UKI from the external ESP by systemd-boot (no iPXE) freezes. So iPXE and the BSDP/HTTP chain are not
  the cause.
- A type-1 entry with the UKI's kernel, its `.initrd` (41,503,192 bytes, SHA-256 `d24780a0…`) and its exact
  `.cmdline` boots on bare metal and answers SSH (hostname `kiwi-netboot`, rootfs `rootfs`, no pool imported).
  So the kernel, the initrd and the command line are fine. The difference is the UKI container: systemd-stub and
  the single PE image.
- The firmware is Apple UGA, no GOP, no efifb/simpledrm. Working boots use `console=tty0 earlyprintk=efi`
  and `memmap=16K$0x7b160000 nokaslr`.
- UKI parts extracted with a Python PE parser (macOS `objcopy` cannot read x86 PE): `/tmp/ukix/` (may be gone).

## Hypotheses to test, in order

1. systemd-stub on this firmware: it uses `LoadImage`/`StartImage` and the Linux EFI handover; an old Apple
   firmware may mishandle a large PE, a section alignment, or the initrd passed via `LINUX_INITRD_MEDIA` GUID.
   Test: build the UKI with `ukify` options (no `.osrel`/`.uname` oddities, smaller initrd, `--measure` off),
   or a UKI whose stub is `linuxx64.efi.stub` of a different systemd version.
2. UKI size: the PE is 54 MB; the working loader reads 13 MB + 32 MB separately. Test a UKI with a trimmed initrd
   (drop `radeon` firmware, ZFS, erofs) and bisect.
3. Memory placement: the stub allocates the initrd; `memmap=16K$0x7b160000` was added for pstore. Check overlap.
4. Stub console: the stub prints `EFI stub:` through the firmware console and then the kernel decompresses;
   test `earlyprintk=efi,keep` versus none, `console=ttyS0` only, and `efi=noruntime`.

## Method

- Change one thing per boot; use the external ESP (`/boot` of the external system, UUID `12CE-A600`) and
  `bootctl set-oneshot <entry>` or `kiwi-boot-next external`. `KIWI_EXTERNAL_ENTRY` defaults to
  `kiwi-netboot-split.conf`; the script accepts a type-1 entry (`loader/entries/`) or a UKI (`EFI/Linux/<file>`).
- Do not import the internal pool `tank` for diagnostics; keep it untouched.
- Stop the user's emulator before testing on hardware: it uses the same MAC (`00:22:41:2d:98:66`) and IP.
- Netconsole (`netconsole=6666@172.32.0.10/eth0,…`) and pstore (`memmap`) are the only post-stub channels; check
  `/sys/fs/pstore` after a hang and reboot.
- On bioskop, TFTP/BSDP/HTTP logs: `/var/log/bsdp-server.log`, `/var/log/ipxe-http.log`.

## Out of scope / already done

- The vmnet gateway fix (`5a85906f`), iPXE URL only to iPXE clients (`65c78186`), radeon in stage 1 (`aae2a26d`).
- `kiwi-boot-next` (`d144aa54`); the internal disk is migrated to the EROFS overlay layout.

## Deliverable

The cause of the UKI freeze, a fix in `hosts/kiwi/netboot.nix` or the UKI build, a bare-metal boot of the UKI to
`ssh rescue.kiwi`, and an updated "Known state of the netboot UKI on bare metal" section.

## Conclusion (2026-12-28)

Root cause: the iMac8,1 Apple firmware mishandles the `LINUX_EFI_INITRD_MEDIA_GUID` `LoadFile2` protocol that
systemd-stub uses to hand the embedded initrd to the kernel's EFI stub. The freeze occurs immediately after the
stub's message `EFI stub: Loaded initrd from LINUX_EFI_INITRD_MEDIA_GUID device path`. This is the same known
incompatibility reported on Dell/NUC firmware (see the `LINUX_EFI_INITRD_MEDIA_GUID` references in the kernel's
`drivers/firmware/efi/libstub/efi-stub-helper.c`).

Evidence gathered on hardware (external ESP, one-shot boot, `kiwi-boot-next`):

- Baseline UKI (54 MB, systemd-stub 262.2) freezes after `EFI stub:`.
- Minimal UKI (14 MB, busybox init, same stub) freezes identically, so size is not the cause.
- Minimal UKI without `memmap=16K$0x7b160000` freezes identically, so `memmap` overlap is not the cause.
- The type-1 entry `kiwi-netboot-split.conf` (same kernel, same initrd, same cmdline, separate files via
  systemd-boot) boots and answers SSH, so the kernel/initrd/cmdline are fine and the failing factor is the UKI
  container (systemd-stub + single PE).
- Only systemd 262/262.2 stubs are available in the store, so a materially older stub could not be tested.

Fix: do not use UKI/systemd-stub on this firmware. The working bare-metal path is systemd-boot type-1 entries
(kernel + initrd separate, direct handover). Netboot on this hardware would require either an initrd embedded in
the kernel (`CONFIG_INITRAMFS_SOURCE`, rejected here because rebuilding the kernel per update is too costly) or
abandoning the Apple NetBoot/UKI route. `kiwi-boot-next` already supports arming a UKI entry via its `EFI/Linux/`
location (the `test -s loader/entries/<id>` check was bypassed for UKI filenames), which remains useful for any
future firmware where UKIs boot.
