# Generic nerd netboot installer for Apple N-boot machines, shipped as a single UKI.
# Machine-specific parts (hostname, NIC driver, kernel workarounds) belong in a profile
# layered on top, e.g. hosts/kiwi/netboot.nix.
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
    ./boot-kernel-params.nix
  ];

  networking.hostName = lib.mkDefault "nerd-netboot";
  system.stateVersion = "26.11";

  ndh.boot.kernelParams = {
    console = "tty0";
    earlyprintk = "efi";
    earlycon = "efifb";
    keepBootcon = true;
    extra = [ "debug" ];
  };

  boot = {
    kernelPackages = pkgs.linuxPackages_6_12;
    supportedFilesystems = [
      "zfs"
      "vfat"
    ];
    # netboot.nix builds its own initrd (squashfs store appended); bundle that one. A profile that
    # mounts the store elsewhere (netboot-erofs-zvol-store.nix) overrides netbootRamdisk.
    uki.settings.UKI.Initrd = "${config.system.build.netbootRamdisk}/initrd";
    # Stage 1 (systemd) gets its address by DHCP on every wired NIC: the rescue server's reservation,
    # so the profile's initrd ssh is reachable. networking.useDHCP stays off (NetworkManager owns stage 2),
    # hence no generated network: declared here, and flushed before NetworkManager takes over.
    initrd.network.flushBeforeStage2 = true;
    initrd.supportedFilesystems.vfat = true;
    initrd.systemd.emergencyAccess = true;
    # Stage 1 cannot use the installed system's /run/current-system profile.
    initrd.systemd.initrdBin = with pkgs; [
      gnutar
      gnugrep
      gnused
      gawk
      findutils
      util-linux
      procps
      parted
      gptfdisk
      dosfstools
    ];
    initrd.systemd.extraBin.zvol_wait = "${config.boot.zfs.package}/bin/zvol_wait";
    initrd.systemd.network.networks."10-wired" = {
      matchConfig.Type = "ether";
      networkConfig.DHCP = "ipv4";
    };
  };

  users.users.root.openssh.authorizedKeys.keys = [
    "ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAIHxW179T5WREXm2egAfX42LsqBZ2WClItOhdZ/HQfJJ3 nxmatic@operator"
  ];

  # Keep the local stage-2 recovery console usable even when root is locked.
  systemd.services.emergency.environment.SYSTEMD_SULOGIN_FORCE = "1";
  systemd.services.rescue.environment.SYSTEMD_SULOGIN_FORCE = "1";

  environment.systemPackages = [ pkgs.disko ];

  # systemd-stub sets StubFeatures, so the unit runs, but a netbooted system has no ESP of its own (no
  # /boot): bootctl fails. The installer writes the seed into the installed system's ESP.
  systemd.suppressedSystemUnits = [ "systemd-boot-random-seed.service" ];
}
