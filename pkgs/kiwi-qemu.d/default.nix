# Operator-side tool: run kiwi's bootstrap in qemu-system-x86_64 (TCG) with OVMF.
# The disk image boots into an EFI shell (BOOTX64.EFI = edk2-uefi-shell),
# so the operator can drive the bootstrap step by step.
# systemd-boot is preserved as EFI/BOOT/systemd-bootx64.efi.
#
# Usage: kiwi-qemu /dev/diskN | <image.raw> [vnc_display] [vnc_password]
{
  pkgs,
}:
pkgs.writeShellApplication {
  name = "kiwi-qemu";
  runtimeInputs = [ pkgs.qemu ];
  text = ''
    set -euo pipefail

    OVMF="${pkgs.OVMF.fd}/FV"
    disk="''${1:-}"
    vnc_display="''${2:-''${KIWI_QEMU_VNC_DISPLAY:-1}}"
    vnc_password="''${3:-''${KIWI_QEMU_VNC_PASSWORD:-kiwi}}"

    if [[ -z "$disk" ]]; then
      echo "usage: kiwi-qemu /dev/diskN | <image.raw> [vnc_display] [vnc_password]  (defaults: display 1 = port 5901, password kiwi)" >&2
      exit 2
    fi

    # Work on a copy of the VARS template so the firmware NVRAM persists across runs.
    vars="$(mktemp -t kiwi-qemu-vars.XXXXXX.fd)"
    trap 'rm -f "$vars"' EXIT
    cp "${pkgs.OVMF.fd}/FV/QEMU_VARS.fd" "$vars"

    echo "kiwi-qemu: VNC display :$vnc_display (port 59$vnc_display) - connect with any VNC client; bioskop screen sharing uses :0/5900"
    echo "kiwi-qemu: disk boots into EFI shell; systemd-boot at \\EFI\\BOOT\\systemd-bootx64.efi"
    echo "kiwi-qemu: if the shell does not appear, press ESC during boot to open the Boot Manager, then 'Boot from file' -> \\EFI\\BOOT\\BOOTX64.EFI"

    exec qemu-system-x86_64 \
      -machine q35,accel=tcg \
      -cpu qemu64 \
      -m 2048 \
      -smp 2 \
      -object "secret,id=vncsec,data=$vnc_password,format=raw" \
      -drive if=pflash,format=raw,readonly=on,file="$OVMF/QEMU_EFI.fd" \
      -drive if=pflash,format=raw,file="$vars" \
      -drive file="$disk",format=raw,if=virtio,cache=unsafe \
      -vga std \
      -vnc ":$vnc_display,password-secret=vncsec" \
      -serial stdio \
      -boot menu=on \
      -netdev user,id=net0 -device virtio-net-pci,netdev=net0
  '';
}
