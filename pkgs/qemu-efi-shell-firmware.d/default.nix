# OVMF (x86_64) firmware with an embedded EFI Shell.
#
# The stock `pkgs.OVMF` ships with `msVarsTemplate = false`, so its NVRAM
# template has no `Shell.efi` boot entry and qemu shows a black screen + cursor
# when no disk is attached.  This variant turns on `msVarsTemplate = true`
# (which runs edk2-vars-generator.py and enrolls `Shell.efi` as a default boot
# entry) and `fdSize4MB = true` (required for the 4 MiB vars template).  The
# combined pflash size is exactly 8 MiB (QEMU_EFI 4 MiB + QEMU_VARS.ms 4 MiB),
# which is qemu's q35 limit.
#
# Use this firmware to reproduce/debug the kiwi EFI-shell boot path in qemu
# without needing a rescue disk image.  `qemu-host` (pkgs/qemu-host.d/) uses its own
# pinned OVMF pair for normal operator runs.
#
# Build (x86_64-linux, via a linux builder when on darwin):
#   nix build .#qemu-efi-shell-firmware
# Then use:
#   OVMF=result/FV   (or the store path printed by the build)
#   vars=$(mktemp -t qemu-efi-shell-vars.XXXXXX.fd)
#   cp "$OVMF/QEMU_VARS.ms.fd" "$vars"; chmod 644 "$vars"
#   qemu-system-x86_64 -machine q35,accel=tcg -cpu qemu64 -m 512 -smp 2 \
#     -drive if=pflash,format=raw,readonly=on,file="$OVMF/QEMU_EFI.fd" \
#     -drive if=pflash,format=raw,file="$vars" \
#     -vga std -display cocoa -serial unix:/tmp/kiwi-serial.sock,server,nowait
{
  pkgs,
}:
pkgs.OVMF.override {
  msVarsTemplate = true;
  fdSize4MB = true;
}
