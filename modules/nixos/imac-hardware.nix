{
  config,
  lib,
  pkgs,
  modulesPath,
  ...
}:

let
  # Derive pool name from ESP label since config.imac.poolName override is not reliably propagated.
  # External disks use a host-specific pool ("<host>-ESP-ext" -> "<host>"); the internal disk uses "tank".
  poolName =
    if lib.hasSuffix "-ESP-ext" config.imac.espLabel then
      lib.removeSuffix "-ESP-ext" config.imac.espLabel
    else
      "tank";
in

{
  imports = [ (modulesPath + "/installer/scan/not-detected.nix") ];

  # Hardware Firmwares
  hardware.enableRedistributableFirmware = true;
  hardware.firmware = [ pkgs.b43Firmware_5_1_138 ];

  # Bluetooth (Broadcom built-in)
  hardware.bluetooth = {
    enable = true;
    powerOnBoot = true;
    settings = {
      General = {
        # For newer Bluetooth capabilities.
        Experimental = true;
        # For quicker device reconnection.
        FastConnectable = true;
        # Enable various Bluetooth roles for the device.
        Enable = "Source,Sink,Media,Socket";
      };
      Policy = {
        # Power up all controllers.
        AutoEnable = true;
      };
    };
  };

  boot.initrd.availableKernelModules = [
    "ahci"
    "ata_piix"
    "uhci_hcd"
    "ehci_pci"
    "sd_mod"
    "sr_mod"
    "firewire_ohci"
    "sky2"
    # virtio: lets the same image boot in qemu (qemu-host) for debugging;
    # unused on bare metal (iMac8,1 has no virtio devices).
    "virtio_pci"
    "virtio_blk"
    "virtio_net"
    "virtio_console"
  ];
  boot.initrd.kernelModules = [ "zfs" ];
  boot.kernelModules = [ "kvm-intel" ];
  boot.extraModulePackages = [ ];
  boot.supportedFilesystems = [ "zfs" ];

  fileSystems."/" = {
    device = lib.mkDefault "${poolName}/root";
    fsType = "zfs";
  };

  fileSystems."/home" = {
    device = lib.mkDefault "${poolName}/home";
    fsType = "zfs";
  };

  fileSystems."/nix" = {
    device = lib.mkDefault "${poolName}/nix";
    fsType = "zfs";
  };

  fileSystems."/boot" = {
    device = lib.mkDefault "/dev/disk/by-partlabel/${config.imac.espLabel}";
    fsType = "vfat";
    options = [
      "fmask=0077"
      "dmask=0077"
    ];
  };

  swapDevices = [ ];

  networking.useDHCP = lib.mkDefault true;
  nixpkgs.hostPlatform = lib.mkDefault "x86_64-linux";
}
