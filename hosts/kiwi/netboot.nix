# kiwi (iMac8,1) profile layered on modules/nixos/nerd-netboot.nix.
{
  lib,
  ...
}:
{
  imports = [
    ../../modules/nixos/boot-kernel-params.nix
    ../../modules/nixos/initrd-ephemeral-ssh.nix
  ];

  networking.hostName = "kiwi-netboot";

  ndh.boot.kernelParams = {
    kiwiHardware = true;
    console = "tty0";
    # Same early-display params as the installed kiwi, which shows its kernel log:
    # no earlycon/keep_bootcon/video=efifb. ttyS0 serves the qemu kiwi only (no UART on the iMac).
    earlyprintk = lib.mkForce "efi";
    earlycon = lib.mkForce "none";
    keepBootcon = lib.mkForce false;
    extra = [ "console=ttyS0,115200" ];
  };

  # Netconsole: stream kernel log to the rescue host over UDP.
  # kiwi's NIC is sky2; e1000 is qemu's stand-in for it (hosts/kiwi/imac.nix), for the emulated netboot.
  # The interface keeps its kernel name (eth0, the option's default) in stage 1: net.ifnames=0.
  ndh.netconsole = {
    enable = true;
    nicModules = [
      "sky2"
      "e1000"
    ];
    # serverIp/clientIp are set by the rescue-mode netboot server or the
    # bare-metal host; use the catalog values when available.
  };

  # sky2 and netconsole are loaded as initrd modules (no kernel patch): netconsole
  # cannot report an early freeze, only the framebuffer can.
}
