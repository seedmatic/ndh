# Runtime mount of a single prebuilt read-only EROFS layer, plus a writable
# ZFS-backed overlay upper. Used by standalone hosts (kiwi) that are not part
# of the fleet's 3-layer split.
{
  config,
  lib,
  pkgs,
  ...
}:
{
  boot.initrd.supportedFilesystems.erofs = true;
  boot.initrd.kernelModules = lib.mkAfter [ "erofs" ];

  fileSystems = {
    "/nix/.ro-store" = {
      device = "/dev/disk/by-label/nix-store";
      fsType = "erofs";
      options = [ "ro" ];
      neededForBoot = true;
    };
    "/nix/store" = {
      overlay = {
        lowerdir = [ "/nix/.ro-store" ];
        upperdir = "/nix/.rw-store/upper";
        workdir = "/nix/.rw-store/work";
      };
      neededForBoot = true;
    };
  };
}
