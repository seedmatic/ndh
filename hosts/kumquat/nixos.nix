{
  poolName ? "tank",
  espLabel ? "kumquat-ESP",
  ...
}@args:
{
  imports = [
    ../../modules/nixos/imac.nix
    (
      {
        config,
        pkgs,
        ...
      }:
      {
        # BCM4331: proprietary wl (broadcom-sta) driver for better latency/stability
        # than the open b43 driver (which showed high packet loss on this AP).
        boot.extraModulePackages = [ config.boot.kernelPackages.broadcom_sta ];
        boot.kernelModules = [ "wl" ];
        boot.blacklistedKernelModules = [
          "b43"
          "bcma"
          "ssb"
        ];
      }
    )
  ];
  networking.hostName = "kumquat";
  networking.hostId = "a1b2c3d4";
  ndh.boot.kernelParams.kiwiHardware = false;
  ndh.boot.kernelParams.initrdDebug = false;
  ndh.boot.kernelParams.earlyprintk = "none";
  ndh.boot.kernelParams.earlycon = "none";
  ndh.boot.kernelParams.keepBootcon = false;
  ndh.boot.kernelParams.console = "tty0";
  boot.loader.systemd-boot.memtest86.enable = true;

  imac.memMiB = (import ./imac.nix).memMiB;
  imac.poolName = poolName;
  imac.espLabel = espLabel;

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

  # iMac 27" 2012 uses an Nvidia GTX 660M; keep modesetting for bringup/bootstrap.
  # Switch to the proprietary driver (services.xserver.videoDrivers = [ "nvidia" ];
  # hardware.nvidia.open = false;) once the base system is stable.
  services.xserver.videoDrivers = [ "modesetting" ];
}
