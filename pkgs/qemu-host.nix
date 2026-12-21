# Operator-side tool: run a host in qemu-system-x86_64 (TCG) with OVMF.
#
# Two modes (merged former qemu-host + qemu-efi-shell):
#   qemu-host /dev/diskN|<image.raw>     boot a disk image (stock OVMF)
#   qemu-host --efi-shell [disk|image]   boot to EFI shell context with an optional disk attached
#
# Uses the STOCK OVMF (no rebuild). For --efi-shell, attach a disk/image that contains
# an EFI shell (e.g. the rescue boot partition, BOOTX64.EFI = edk2 shell) so you can
# land in the shell and launch the UKI manually with custom kernel params.
#
# Display: cocoa window (local on bioskop). Serial: unix socket attached via socat
# (clean console, re-attachable). The graphical console shows efifb/tty0.
{
  pkgs,
}:
pkgs.writeShellApplication {
  name = "qemu-host";
  runtimeInputs = [
    pkgs.qemu
    pkgs.socat
  ];
  text = ''
    set -euo pipefail

    mode="disk"
    disk=""
    if [[ "''${1:-}" == "--efi-shell" ]]; then
      mode="efi-shell"
      shift
      disk="''${1:-}" # optional: attach a disk/image so the shell can launch its UKI
    elif [[ "''${1:-}" == "--help" || "''${1:-}" == "-h" ]]; then
      echo "usage: qemu-host /dev/diskN | <image.raw>" >&2
      echo "       qemu-host --efi-shell [disk|image.raw]" >&2
      exit 2
    else
      disk="''${1:-}"
    fi

    if [[ "$mode" == "disk" && -z "$disk" ]]; then
      echo "usage: qemu-host /dev/diskN | <image.raw>" >&2
      echo "       qemu-host --efi-shell [disk|image.raw]" >&2
      exit 2
    fi

    OVMF="${pkgs.OVMF.fd}/FV"
    vars_template="$OVMF/QEMU_VARS.fd"
    if [[ "$mode" == "efi-shell" ]]; then
      echo "qemu-host: mode efi-shell (stock OVMF)"
      if [[ -n "$disk" ]]; then
        printf 'qemu-host: attached disk (%s) — at shell run e.g.: fs0:\\nixos-netboot.efi console=tty0 console=ttyS0,115200 rd.shell rd.debug\n' "$disk"
      else
        echo "qemu-host: no disk attached (OVMF boot manager only); pass a disk/image to reach a shell: qemu-host --efi-shell /dev/diskN"
      fi
    else
      echo "qemu-host: mode disk ($disk)"
      printf 'qemu-host: BOOTX64.EFI=edk2 shell (may be invisible on cocoa). For a visible menu + kernel-param editing: ESC -> Boot Manager -> Boot from file -> \\EFI\\BOOT\\systemd-bootx64.efi (press e to edit cmdline, add console=ttyS0,115200).\n'
    fi

    vars="$(mktemp -t qemu-host-vars.XXXXXX.fd)"
    sock="/tmp/qemu-host-serial.sock"
    mon="/tmp/qemu-host-monitor.sock"
    trap 'rm -f "$vars" "$sock" "$mon"' EXIT
    cp "$vars_template" "$vars"
    chmod 644 "$vars"
    rm -f "$sock" "$mon"

    echo "qemu-host: display cocoa (local window on bioskop)"
    echo "qemu-host: serial socket $sock (attaching via socat; Ctrl-C to quit)"
    printf 'qemu-host: monitor socket %s (e.g. printf "sendkey esc\\n" | socat - UNIX-CONNECT:%s)\n' "$mon" "$mon"

    # shellcheck disable=SC2054 # commas are inside qemu arg values (e.g. q35,accel=tcg), not array separators
    qemu_args=(
      -machine q35,accel=tcg
      -cpu qemu64
      -m 2048
      -smp 2
      -drive "if=pflash,format=raw,readonly=on,file=$OVMF/QEMU_EFI.fd"
      -drive "if=pflash,format=raw,file=$vars"
    )
    if [[ -n "$disk" ]]; then
      # shellcheck disable=SC2054
      qemu_args+=(
        -drive "file=$disk,format=raw,if=virtio,cache=unsafe"
        -boot menu=on
        -netdev user,id=net0 -device virtio-net-pci,netdev=net0
      )
    fi
    # shellcheck disable=SC2054
    qemu_args+=(
      -vga std
      -display cocoa
      -serial "unix:$sock,server,nowait"
      -monitor "unix:$mon,server,nowait"
    )

    qemu-system-x86_64 "''${qemu_args[@]}" &
    qemu_pid=$!
    while [[ ! -S "$sock" ]]; do sleep 0.1; done
    socat -,raw,echo=0 "UNIX-CONNECT:$sock" || true
    kill "$qemu_pid" 2>/dev/null || true
    wait "$qemu_pid" 2>/dev/null || true
  '';
}
