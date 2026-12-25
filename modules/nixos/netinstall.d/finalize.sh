set -euo pipefail

mkdir -p /mnt
mount -t zfs @poolName@/root /mnt
mkdir -p /mnt/home /mnt/nix /mnt/boot
mount -t zfs @poolName@/home /mnt/home
mount -t zfs @poolName@/nix /mnt/nix
mount /dev/disk/by-partlabel/@espLabel@ /mnt/boot

mkdir -p /mnt/nix/store /mnt@rwMountPoint@/upper /mnt@rwMountPoint@/work
@mountLayers@
mount -t overlay overlay \
  -o lowerdir=@lowerdir@,upperdir=/mnt@rwMountPoint@/upper,workdir=/mnt@rwMountPoint@/work \
  /mnt/nix/store

nix-store --store 'local?root=/mnt' --option build-users-group "" \
  --load-db < "${NDH_INSTALL_REGISTRATION:-@registration@}"
nixos-install --root /mnt --system @installSystemPath@ --no-root-password \
  --substituters "" --no-channel-copy
