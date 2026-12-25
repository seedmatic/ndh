# Shared netinstall disk layout: ESP, root/home/nix datasets and shared EROFS zvols.
{
  lib,
  disk ? "/dev/sda",
  poolName ? "tank",
  espLabel ? "ndh-ESP",
  ...
}:

let
  diskPath = builtins.toPath disk;
  storeLayers = import ./netinstall-store-layers.nix;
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
            # EROFS layers live in zvols alongside the writable datasets.
            zfs = {
              size = "100%";
              label = "disk-main-zfs";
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
        }
        // lib.listToAttrs (
          map (layer: {
            name = layer.zvolName;
            value = {
              type = "zfs_volume";
              size = toString layer.sizeBytes;
              # Read-only EROFS layers must not reserve unused capacity needed by the writable store.
              extraArgs = [ "-s" ];
            };
          }) storeLayers.layers
        );
      };
    };
  };
}
