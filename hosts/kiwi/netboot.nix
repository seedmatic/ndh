# kiwi (iMac8,1) profile layered on modules/nixos/nerd-netboot.nix.
{ ... }:
{
  networking.hostName = "kiwi-netboot";

  boot.kernelParams = [
    # Same defective-RAM workaround as the installed kiwi system.
    "tsc=unstable"
    "memmap=16K$0x7b160000"
    "nokaslr"
  ];

  # Marvell 88E8058.
  ndh.netconsole.nicModules = [ "sky2" ];
}
