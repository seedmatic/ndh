{ config, pkgs, ... }:

{
  imports = [ ./hardware-configuration.nix ];

  boot.supportedFilesystems = [ "zfs" ];
  boot.zfs.requestEncryptionCredentials = false;
  networking.hostId = "a8c3b2d1";

  # Kernel LTS (évite le bug ext4 GPF)
  boot.kernelPackages = pkgs.linuxPackages_6_12;

  boot.loader.systemd-boot.enable = true;
  boot.loader.efi.canTouchEfiVariables = true;

  boot.initrd.availableKernelModules = [ "sky2" ];
  boot.initrd.kernelModules = [ "netconsole" "zfs" ];

  boot.kernelParams = [ "tsc=unstable" "console=tty1" "netconsole=6666@192.168.1.10/ens5,6666@192.168.1.129/00:30:93:1d:0e:48" "debug" "nomodeset" "systemd.mask=display-manager.service" "plymouth.enable=0" "zfs.zfs_arc_max=536870912" ];

  services.zfs.autoScrub.enable = true;

  networking.hostName = "kiwi";
  networking.networkmanager.enable = true;
  networking.firewall.enable = false;

  hardware.enableRedistributableFirmware = true;

  users.users.nxmatic = {
    isNormalUser = true;
    extraGroups = [ "wheel" "networkmanager" ];
    initialPassword = "kiwi";
    openssh.authorizedKeys.keys = [
      "ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAIHxW179T5WREXm2egAfX42LsqBZ2WClItOhdZ/HQfJJ3 nxmatic@operator"
    ];
  };

  users.users.root.openssh.authorizedKeys.keys = [
    "ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAIHxW179T5WREXm2egAfX42LsqBZ2WClItOhdZ/HQfJJ3 nxmatic@operator"
    "ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAIM4toLpOEFkjFTRTXMA8v6WuagNmdKly3jttU/zRjkp1 nix-store@mammoth-skate"
  ];

  services.openssh.enable = true;

  systemd.services.fan-control = {
    description = "Set HDD fan to manual speed";
    wantedBy = [ "multi-user.target" ];
    after = [ "systemd-modules-load.service" ];
    serviceConfig = {
      Type = "oneshot";
      ExecStartPre = "/run/current-system/sw/bin/sleep 3";
      ExecStart = "/run/current-system/sw/bin/bash -c 'echo 1 > /sys/devices/platform/applesmc.768/fan2_manual && echo 2000 > /sys/devices/platform/applesmc.768/fan2_output'";
    };
  };

  system.stateVersion = "26.11";
}
