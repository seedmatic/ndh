set -euo pipefail

mkdir -p /mnt
mount -t zfs @poolName@/root /mnt
mkdir -p /mnt/home /mnt/nix /mnt/boot
mount -t zfs @poolName@/home /mnt/home
mount -t zfs @poolName@/nix /mnt/nix
mount -o @espMountOptions@ /dev/disk/by-partlabel/@espLabel@ /mnt/boot

mkdir -p /mnt/nix/store /mnt@rwMountPoint@/upper /mnt@rwMountPoint@/work
@mountLayers@
mount -t overlay overlay \
  -o lowerdir=@lowerdir@,upperdir=/mnt@rwMountPoint@/upper,workdir=/mnt@rwMountPoint@/work \
  /mnt/nix/store

if [[ -e /etc/initrd-release ]]; then
  # Hide the initrd store only in this process's namespace, leaving SSH intact.
  unshare --mount --propagation private bash -c '
    set -euo pipefail
    mount --bind /mnt/nix/store /nix/store
    exec @installationTools@/bin/bash -c '\''
      set -euo pipefail
      export PATH=@installationTools@/bin
      unset NIX_REMOTE
      nix-store --store "local?root=/mnt" --option build-users-group "" --load-db
      nixos-install --root /mnt --system @installSystemPath@ --no-root-password \
        --substituters "" --option build-users-group "" --no-channel-copy
    '\''
  ' < "${NDH_INSTALL_REGISTRATION:-@registration@}"
else
  nix-store --store 'local?root=/mnt' --option build-users-group "" \
    --load-db < "${NDH_INSTALL_REGISTRATION:-@registration@}"
  nixos-install --root /mnt --system @installSystemPath@ --no-root-password \
    --substituters "" --no-channel-copy
fi
