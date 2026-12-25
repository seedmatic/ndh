#!/usr/bin/env bash
set -euo pipefail

die() {
  echo "netinstall: $*" >&2
  exit 1
}

if [[ ${1:-} == --help ]]; then
  echo "usage: install.sh --disk DEVICE --confirm DEVICE < layers.tar"
  echo "ERASES the confirmed disk and installs the bundled host. Run only in stage 2 of netinstall."
  exit 0
fi
[[ $# == 4 && $1 == --disk && $3 == --confirm ]] ||
  die "usage: install.sh --disk DEVICE --confirm DEVICE < layers.tar"
[[ $2 == "$4" ]] || die "--confirm must repeat the disk path exactly"
[[ ! -e /etc/initrd-release ]] || die "wait for stage 2 of netinstall"

script_dir=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)
for file in manifest.env layers.tsv format.sh receive.sh finalize.sh registration system-path; do
  [[ -s $script_dir/$file ]] || die "missing bundle metadata: $file"
done
netinstall_system=/etc/ndh/netinstall-system
[[ -s $netinstall_system ]] || die "this guest is not a version-pinned netinstall; boot the matching netinstall UKI"
expected_system=$(cat "$netinstall_system")
bundled_system=$(cat "$script_dir/system-path")
[[ -n $expected_system && $bundled_system == "$expected_system" ]] ||
  die "bundle system $bundled_system does not match this netinstall's $expected_system"
[[ $EUID == 0 ]] || die "run as root"
exec 9>/run/ndh-netinstall.lock
flock -n 9 || die "another installation is running"
# shellcheck source=/dev/null
source "$script_dir/manifest.env"
: "${expected_disk:?manifest is missing expected_disk}"
disk=$(readlink -f -- "$2")
[[ $disk == "$expected_disk" ]] || die "this bundle targets $expected_disk, not $disk"
[[ -b $disk ]] || die "not a block device: $disk"
disk_type=$(lsblk -dn -o TYPE "$disk")
[[ $disk_type == disk ]] || die "target must be a whole disk"
mounted=$(lsblk -nr -o MOUNTPOINTS "$disk" | tr -d '[:space:]')
[[ -z $mounted ]] ||
  die "the target disk has mounted filesystems"
if mountpoint -q /mnt; then
  die "/mnt is already mounted"
fi
[[ ! -e $script_dir/state ]] || die "bundle has already been used; inspect the previous installation"
modprobe zfs
pools=$(zpool list -H -o name)
[[ -z $pools ]] || die "export all pools before installing; never overwrite an active rescue store"
while IFS=$'\t' read -r layer _volume size _hash capacity; do
  [[ $layer =~ ^[a-zA-Z0-9_-]+$ && $size =~ ^[0-9]+$ && $capacity =~ ^[0-9]+$ ]] ||
    die "invalid layer metadata"
  ((size > 0 && size <= capacity)) || die "$layer EROFS exceeds its zvol capacity"
done < "$script_dir/layers.tsv"

lsblk -o NAME,SIZE,MODEL,SERIAL "$disk"
echo "netinstall: erasing confirmed disk $disk"
trap 'echo "netinstall: failed; inspect the pool and mounts before retrying or rebooting" >&2' ERR
bash "$script_dir/format.sh"

mkdir -m 0700 "$script_dir/state"
export NDH_INSTALL_DIR="$script_dir"
# GNU tar supplies each member on stdin: no EROFS image is staged in RAM.
# shellcheck disable=SC2016
tar --extract --file=- --to-command='bash "$NDH_INSTALL_DIR/receive.sh"'
while IFS=$'\t' read -r layer _volume _size _hash _capacity; do
  [[ -f $script_dir/state/$layer.done ]] || die "missing EROFS layer: $layer"
done < "$script_dir/layers.tsv"

export NDH_INSTALL_REGISTRATION="$script_dir/registration"
# shellcheck source=/dev/null
source "$script_dir/finalize.sh"
echo "netinstall: installation complete; inspect /mnt/boot before rebooting"
