# Operator-side tool: run kiwi's bootstrap in qemu-system-x86_64 (TCG) with OVMF,
# against a USB rescue disk or a raw disk image.  Usage: kiwi-qemu /dev/diskN [vnc_display]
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
      -netdev user,id=net0 -device virtio-net-pci,netdev=net0
  '';
}
