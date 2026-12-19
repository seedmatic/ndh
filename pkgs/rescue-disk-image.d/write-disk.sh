#!/usr/bin/env bash
# Writes the @host@ rescue disk: FAT32 on a GPT scheme, the EFI shell as the removable-media
# fallback loader, the NetBoot UKI at the root and startup.nsh running it.
# Usage: @host@-rescue-disk /dev/diskN      (erases the disk after you type its name)
#        @host@-rescue-disk --update        (refreshes the files of the mounted disk, no erase)
set -euo pipefail

content="@content@"
label="@label@"
volume="/Volumes/$label"

install_files() {
  mkdir -p "$volume/EFI/BOOT"
  cp "$content/EFI/BOOT/BOOTX64.EFI" "$volume/EFI/BOOT/BOOTX64.EFI"
  cp "$content/startup.nsh" "$volume/startup.nsh"
  cp "$content/boot.nsh" "$volume/boot.nsh"
  cp "$content/debug.nsh" "$volume/debug.nsh"
  cp "$content/nixos-netboot.efi" "$volume/nixos-netboot.efi"
  # earlier layout kept the UKI next to the shell
  rm -f "$volume/EFI/BOOT/nixos-netboot.efi"
  sync
}

if [[ ${1:-} == --update ]]; then
  [[ -d $volume/EFI ]] || { echo "$volume is not mounted or not a rescue disk." >&2; exit 1; }
  install_files
  echo "@host@ rescue disk image updated."
  exit 0
fi

if [[ $# -ne 1 || ! $1 =~ ^/dev/disk[0-9]+$ ]]; then
  echo "usage: @host@-rescue-disk /dev/diskN | --update   (see: diskutil list external physical)" >&2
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
install_files
diskutil eject "$disk"
echo "@host@ rescue disk image ready."
