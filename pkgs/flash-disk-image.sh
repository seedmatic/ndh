#!/usr/bin/env bash
set -euo pipefail

usage() {
  echo "usage: flash-disk-image /dev/sdX|/dev/vbX /path/to/image.img [--no-wipe]" >&2
  exit 2
}

[[ $# -ge 2 ]] || usage
disk="$1"
image="$2"
wipe=1
if [[ ${3:-} == "--no-wipe" ]]; then wipe=0; fi

[[ -b "$disk" ]] || { echo "$disk is not a block device" >&2; exit 1; }
[[ -f "$image" ]] || { echo "$image not found" >&2; exit 1; }

if command -v lsblk >/dev/null; then
  info="$(lsblk -dno RM,TYPE,TRAN "$disk" 2>/dev/null || true)"
  echo "target: $disk  ($info)"
fi

printf 'This ERASES %s and writes %s. Type YES to continue: ' "$disk" "$image"
read -r answer
[[ $answer == "YES" ]] || { echo "aborted." >&2; exit 1; }

if [[ $wipe -eq 1 ]]; then
  echo "[flash] wiping partition table and signatures on $disk"
  wipefs -a -f "$disk" || true
  dd if=/dev/zero of="$disk" bs=1M count=32 status=none conv=fsync || true
  sgdisk --zap-all "$disk" 2>/dev/null || true
  blockdev --rereadpt "$disk" 2>/dev/null || true
  sync
fi

if command -v zpool >/dev/null; then
  for part in "$disk"*; do
    [[ -b "$part" ]] && zpool labelclear -f "$part" 2>/dev/null || true
  done
  zpool labelclear -f "$disk" 2>/dev/null || true
fi

echo "[flash] writing $image -> $disk"
dd if="$image" of="$disk" bs=4M status=progress conv=fsync

echo "[flash] syncing"
sync
blockdev --rereadpt "$disk" 2>/dev/null || true

echo "[flash] done. Result:"
lsblk "$disk"
blkid "$disk"* 2>/dev/null || true