# kiwi (iMac8,1) profile layered on modules/nixos/nerd-netboot.nix.
{
  lib,
  pkgs,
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

  # The iMac's UGA firmware gives the kernel no efifb: the screen stays blank until radeon
  # KMS takes over. Load it first in stage 1 (firmware is pulled in by its modinfo,
  # hardware.firmware) so the initrd console is visible. Only the R600-family blobs are
  # shipped, not the whole linux-firmware set.
  boot.initrd.kernelModules = lib.mkBefore [ "radeon" ];
  hardware.firmware = [
    (pkgs.runCommand "radeon-r600-firmware" { } ''
      mkdir -p $out/lib/firmware/radeon
      cp ${pkgs.linux-firmware}/lib/firmware/radeon/{R600,RV6,RV7}* $out/lib/firmware/radeon/
    '')
  ];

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
