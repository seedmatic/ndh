{
  config,
  lib,
  pkgs,
  modulesPath,
  ...
}:

let
  # Derive pool name from ESP label since config.imac.poolName override is not reliably propagated.
  poolName = if config.imac.espLabel == "kiwi-ESP-ext" then "kiwi" else "tank";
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

  swapDevices = [ ];

  networking.useDHCP = lib.mkDefault true;
  nixpkgs.hostPlatform = lib.mkDefault "x86_64-linux";
}
