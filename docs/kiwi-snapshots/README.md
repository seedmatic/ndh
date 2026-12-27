# Kiwi runtime snapshot (2026-12-27)

## Context
Kiwi (iMac 24" early 2008, iMac8,1, Radeon RV630) booted on internal disk
(old generation, no netconsole kernel params). Console log captured via netconsole
to bioskop (port 6666). This snapshot preserves runtime state before attempting
netboot again.

## Files
- kiwi-kernel-2026-12-27.log — runtime kernel log (journalctl -k, current boot, 1926 lines)
- kiwi-disk-kernel-2026-12-27.log — kernel log from internal disk boot (old gen, 1866 lines)
- kiwi-runtime-info-2026-12-27.txt — cmdline, fb modes, modules, display manager, Xorg modes
- kiwi-full-state-2026-12-27.txt — full system state (fstab, kernel, modules, network, ZFS, partitions, Xorg, lightdm, systemd services)
- kiwi-configs-2026-12-27.txt — NixOS config files + Xorg log
- kiwi-nixstore-2026-12-27.txt — NixOS version, profile, generations, store paths
- README.md — this file

## Key findings
- Kernel: 6.12.121, NixOS 26.11.20261214.58ac2f0, system generation 25
- Nix store: 1467 requisites, kernel /nix/store/kbsmqi9hbji5k2c6bqhvbmyhh2116fla-linux-6.12.121/bzImage
- Framebuffer: radeondrmfb, single mode U:1920x1200p-0
- Display manager: lightdm + Xorg on tty1, driver radeon (xf86-video-ati), KMS enabled, autologin zab (xfce)
- Network: wlan0 192.168.1.160/24, ens5 (wired, no IP)
- ZFS: tank pool (sda2), datasets root/nix/home
- Disks: sda (931G, ESP+ZFS), sdb (931G), sr0 (CD)
- radeon DRM initializes at ~+24s after boot; during initrd only VGA text + EFI console

## Problem
Netinstall mode (netboot-initrd-install.nix) was overwriting boot.kernelParams with only
"rd.systemd.unit=ndh-netinstall.target", losing console=tty0 and earlyprintk=efi, frozen screen.

## Fixes applied (in ndh repo, not committed)
1. netboot-initrd-install.nix: replaced direct assignment with ndh.boot.kernelParams.extra
2. netboot.nix: earlyprintk=efi,keep + earlycon=efifb + keepBootcon=true

## ipxe flow (separate from Apple NetBoot)
- TFTP: /private/tftpboot/nixos-netboot.efi -> /tmp/ipxe.efi
- HTTP: /tmp/ipxe-http/ serves vmlinuz + initrd.img + boot.ipxe
- BSDP patched: chains iPXE -> HTTP
- boot.ipxe updated with vga=ask + params framebuffer (no fbcon=nodefer)

## Next step
Test netboot. If screen frozen, try vga=0x318 or reduce UKI (<32MB) for Apple NetBoot with efifb.
EOF