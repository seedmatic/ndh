{
  poolName ? "tank",
  espLabel ? "kiwi-ESP",
  ...
}@args:
{
  imports = [ ../../modules/nixos/imac.nix ];
  networking.hostName = "kiwi";
  networking.hostId = "5470428c";
  ndh.boot.kernelParams.kiwiHardware = true;
  imac.memMiB = (import ./imac.nix).memMiB;
  imac.poolName = poolName;
  imac.espLabel = espLabel;
  # Override fileSystems to ensure correct pool/ESP (imac-hardware.nix uses mkDefault)
  fileSystems."/" = {
    device = poolName + "/root";
    fsType = "zfs";
  };
  fileSystems."/home" = {
    device = poolName + "/home";
    fsType = "zfs";
  };
  fileSystems."/nix" = {
    device = poolName + "/nix";
    fsType = "zfs";
  };
  fileSystems."/boot" = {
    device = "/dev/disk/by-partlabel/" + espLabel;
    fsType = "vfat";
  };
}
