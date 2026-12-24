{ lib, ... }:
{
  boot.initrd.supportedFilesystems.erofs = true;
  boot.initrd.kernelModules = lib.mkAfter [
    "erofs"
    "zfs"
  ];

  fileSystems = {
    "/nix/.ro-store" = {
      device = "/dev/disk/by-label/nix-minimal";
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
