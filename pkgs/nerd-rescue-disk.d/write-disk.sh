#!/usr/bin/env bash
# Writes the nerd rescue disk: FAT32 on a GPT scheme, the EFI shell as the removable-media
# fallback loader, the NetBoot UKI at the root and startup.nsh running it.
# Usage: nerd-rescue-disk /dev/diskN      (erases the disk after you type its name)
set -euo pipefail

content="@content@"
label="NERD RESCUE"

if [[ $# -ne 1 || ! $1 =~ ^/dev/disk[0-9]+$ ]]; then
  echo "usage: nerd-rescue-disk /dev/diskN   (see: diskutil list external physical)" >&2
  exit 2
fi
disk="$1"

info="$(diskutil info "$disk")"
if ! grep -q 'Device Location: *External' <<<"$info" || grep -q 'Virtual: *Yes' <<<"$info"; then
  echo "$disk is not an external physical disk, refusing." >&2
  exit 1
fi

echo "$info" | grep -E 'Device / Media Name|Disk Size|Protocol'
echo
printf 'This ERASES %s. Type its name (%s) to continue: ' "$disk" "${disk#/dev/}"
read -r answer
[[ $answer == "${disk#/dev/}" ]] || { echo "aborted." >&2; exit 1; }

diskutil eraseDisk FAT32 "$label" GPT "$disk"
volume="/Volumes/$label"
mkdir -p "$volume/EFI/BOOT"
cp "$content/EFI/BOOT/BOOTX64.EFI" "$volume/EFI/BOOT/BOOTX64.EFI"
cp "$content/startup.nsh" "$volume/startup.nsh"
cp "$content/nixos-netboot.efi" "$volume/nixos-netboot.efi"
sync
diskutil eject "$disk"
echo "nerd rescue disk ready: boot kiwi holding Option and pick the EFI Boot entry."
