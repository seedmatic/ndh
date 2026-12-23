# kiwi (iMac8,1) profile layered on modules/nixos/nerd-netboot.nix.
{
  config,
  lib,
  pkgs,
  ...
}:
let
  initrdHostKey = pkgs.runCommand "kiwi-netboot-initrd-ssh-key" { } ''
    mkdir -p $out
    ${pkgs.openssh}/bin/ssh-keygen -t ed25519 -N "" -f $out/ssh_host_ed25519_key >/dev/null
  '';
in
{
  imports = [ ../../modules/nixos/boot-kernel-params.nix ];

  networking.hostName = "kiwi-netboot";

  ndh.boot.kernelParams = {
    kiwiHardware = true;
    console = "tty0";
    earlyprintk = "efi";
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

  # sky2 and netconsole are now built into the kernel (see netconsole.nix kernelPatches);
  # no NIC modules to load in initrd.

  boot.initrd.network.enable = true;
  boot.initrd.network.ssh = {
    enable = true;
    port = 22;
    ignoreEmptyHostKeys = true;
    authorizedKeys = [
      "ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAIHxW179T5WREXm2egAfX42LsqBZ2WClItOhdZ/HQfJJ3 nxmatic@operator"
    ];
    extraConfig = "HostKey /etc/ssh/ssh_host_ed25519_key";
  };
  boot.initrd.secrets = {
    "/etc/ssh/ssh_host_ed25519_key" = "${initrdHostKey}/ssh_host_ed25519_key";
  };
}
