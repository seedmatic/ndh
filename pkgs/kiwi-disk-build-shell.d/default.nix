# Operator-side tool: attach to the debug shell of a running kiwi qemu guest
# (exposed via virtio-serial on /dev/hvc0, backed by shell.sock).
{ pkgs }:
pkgs.writeShellApplication {
  name = "kiwi-disk-build-shell";
  runtimeInputs = [
    pkgs.socat
    pkgs.procps
  ];
  text = ''
    set -euo pipefail
    qemu_pid="$(pgrep --newest qemu || true)"
    if [[ -z "$qemu_pid" ]]; then
      echo "no running qemu process found." >&2
      exit 1
    fi
    sock="/proc/$qemu_pid/cwd/shell.sock"
    if [[ ! -S "$sock" ]]; then
      echo "shell.sock not found at $sock (qemu not started with debug shell?)." >&2
      exit 1
    fi
    echo "attaching to qemu pid $qemu_pid via $sock (Ctrl-] to detach)"
    exec socat "UNIX-CONNECT:$sock" -,raw,echo=0,escape=0x1d
  '';
}
