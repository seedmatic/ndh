# kiwi (iMac8,1) profile layered on modules/nixos/nerd-netboot.nix.
{
  config,
  lib,
  pkgs,
  ...
}:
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
    # The public UKI carries no private key; sshd generates its identity in RAM.
    ignoreEmptyHostKeys = true;
    extraConfig = "HostKey /run/netboot-ssh/ssh_host_ed25519_key";
  };
  boot.initrd.systemd.extraBin.ssh-keygen = "${config.programs.ssh.package}/bin/ssh-keygen";
  boot.initrd.systemd.services.sshd = {
    preStart = ''
      if [ ! -e /run/netboot-ssh/ssh_host_ed25519_key ]; then
        ${config.programs.ssh.package}/bin/ssh-keygen -q -t ed25519 -N "" \
          -f /run/netboot-ssh/ssh_host_ed25519_key
      fi
    '';
    serviceConfig = {
      RuntimeDirectory = "netboot-ssh";
      RuntimeDirectoryMode = "0700";
      RuntimeDirectoryPreserve = "restart";
    };
  };
}
