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
}
