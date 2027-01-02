{
  poolName ? "tank",
  espLabel ? "kiwi-ESP",
  ...
}@args:
{
  networking.hostName = "kiwi";
  networking.hostId = "5470428c";
  ndh.boot.kernelParams.kiwiHardware = true;
  boot.loader.systemd-boot.memtest86.enable = true;
  imac.memMiB = (import ./imac.nix).memMiB;
  imac.poolName = poolName;
  imac.espLabel = espLabel;

  imports = [
    ../../modules/nixos/imac.nix
    (
      { lib, ... }:
      {
        # kiwi is a standalone host (not part of the seedmatic fleet):
        # disable SOPS (no age key, no fleet secrets needed).
        sops.secrets = lib.mkForce { };
        sops.age.keyFile = lib.mkForce null;
      }
    )
  ]
  ++ [
    (
      {
        config,
        pkgs,
        ...
      }:
      {
        # BCM4321/4322 (iMac8,1): proprietary wl (broadcom-sta) driver for better
        # latency/stability than the open b43 driver.
        boot.extraModulePackages = [ config.boot.kernelPackages.broadcom_sta ];
        boot.kernelModules = [ "wl" ];
        # Note: do NOT blacklist ssb (used by ssb_hcd USB on iMac8,1) or bcma
        # (wl handles the bus itself). Only blacklist b43 and competing open drivers.
        boot.blacklistedKernelModules = [
          "b43"
          "brcmsmac"
          "brcmfmac"
        ];
      }
    )
  ];
  # Override fileSystems (imac-hardware.nix uses mkDefault, so plain assignment wins)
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
