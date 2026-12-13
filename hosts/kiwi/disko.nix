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
        };
      };
    };
  };
}
