# Netboot installer for kiwi (iMac8,1, 64-bit EFI), shipped as a single UKI.
#
# Apple's N-boot fetches one EFI binary over TFTP and cannot pass an initrd or a
# command line, so kernel + netboot ramdisk + cmdline are bundled into one
# Unified Kernel Image (`system.build.uki`) served by the darwin netboot server.
{
  config,
  lib,
  pkgs,
  modulesPath,
  ...
}:
{
  imports = [
    "${modulesPath}/installer/netboot/netboot-minimal.nix"
    ./sudo.nix
    ./netconsole.nix
  ];

  networking.hostName = "kiwi-netboot";
  system.stateVersion = "26.11";

  boot = {
    # Same kernel line and defective-RAM workaround as the installed kiwi system.
    kernelPackages = pkgs.linuxPackages_6_12;
    supportedFilesystems = [ "zfs" ];
    kernelParams = [
      "tsc=unstable"
      "console=tty0"
      "earlyprintk=efi"
      "memmap=16K$0x7b160000"
      "nokaslr"
      "debug"
    ];
    # netboot.nix builds its own initrd (squashfs store appended); bundle that one.
    uki.settings.UKI.Initrd = "${config.system.build.netbootRamdisk}/initrd";
  };

  users.users.root.openssh.authorizedKeys.keys = [
    "ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAIHxW179T5WREXm2egAfX42LsqBZ2WClItOhdZ/HQfJJ3 nxmatic@operator"
  ];

  environment.systemPackages = [ pkgs.disko ];
}
