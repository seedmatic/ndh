# Kiwi (iMac8,1) disko configuration
# Single disk ZFS setup for nixos-install --disko
# Usage: nix run github:nix-community/disko -- --mode disko disko.nix --argstr disk /dev/sda --argstr poolName tank
{
  lib,
  disk ? "/dev/sda",
  poolName ? "tank",
  espLabel ? (if poolName == "external" then "kiwi-ESP-ext" else "kiwi-ESP"),
  ...
}:

let
  diskPath = builtins.toPath disk;
in
{
  disko.devices = {
    disk = {
      main = {
        type = "disk";
        device = diskPath;
        content = {
          type = "gpt";
          partitions = {
            ESP = {
              size = "512M";
              type = "EF00";
              label = espLabel;
              content = {
                type = "filesystem";
                format = "vfat";
                mountpoint = "/boot";
                mountOptions = [
                  "fmask=0077"
                  "dmask=0077"
                ];
              };
            };
            # Pre-built EROFS layer (single image, kiwi is standalone). Stored as
            # a ZFS volume (zvol) in the pool so it lives alongside the data and
            # appears as a block device (/dev/zvol/...), compatible with the
            # store-freeze initrd (mount by label). The build script dd's the
            # image into it.
            zfs = {
              size = "100%";
              content = {
                type = "zfs";
                pool = poolName;
              };
            };
          };
        };
      };
    };
    zpool = {
      ${poolName} = {
        type = "zpool";
        options = {
          ashift = "12";
          autotrim = "on";
          autoexpand = "on";
        };
        datasets = {
          "root" = {
            type = "zfs_fs";
            options = {
              mountpoint = "legacy";
              compression = "zstd";
            };
          };
          "home" = {
            type = "zfs_fs";
            options = {
              mountpoint = "legacy";
              compression = "zstd";
            };
          };
          "nix" = {
            type = "zfs_fs";
            options = {
              mountpoint = "legacy";
              compression = "zstd";
            };
          };
          # One zvol per EROFS layer of kiwi-erofs-layers.nix, created empty by
          # disko; the build script dd's each pre-built image into
          # /dev/zvol/${poolName}/<label>.
          "erofs" = {
            type = "zfs_fs";
            options = {
              mountpoint = "none";
            };
            datasets = {
              "minimal" = {
                type = "zfs_volume";
                size = "2G";
              };
              "kiwi" = {
                type = "zfs_volume";
                size = "6G";
              };
            };
          };
        };
      };
    };
  };
}
