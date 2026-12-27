{
  config,
  lib,
  pkgs,
  ...
}:
{
  # No live-system root or switch-root: the operator installs over initrd SSH.
  fileSystems = lib.mkForce {
    "/" = {
      fsType = "tmpfs";
      options = [ "mode=0755" ];
    };
  };
  # Keep the inherited framebuffer/console params from netboot.nix; only add the
  # netinstall target selector instead of replacing the whole kernel command line.
  ndh.boot.kernelParams.extra = [ "rd.systemd.unit=ndh-netinstall.target" ];
  boot.initrd.supportedFilesystems = {
    erofs = true;
    zfs = true;
  };
  boot.initrd.kernelModules = lib.mkAfter [
    "erofs"
    "overlay"
    "zfs"
  ];
  boot.initrd.systemd = {
    targets.initrd.aliases = lib.mkForce [ ];
    targets.ndh-netinstall = {
      description = "Netinstall over SSH without a live-system store";
      aliases = [ "default.target" ];
      wants = [
        "basic.target"
        "sshd.service"
        "systemd-networkd.service"
      ];
      after = [ "basic.target" ];
      unitConfig.DefaultDependencies = false;
    };
    contents."/etc/ndh/netinstall-system".text = config.environment.etc."ndh/netinstall-system".text;
  };
  system.build.netbootRamdisk = lib.mkForce (
    pkgs.makeInitrdNG {
      inherit (config.boot.initrd) compressor compressorArgs;
      prepend = [ "${config.system.build.initialRamdisk}/initrd" ];
      contents = [ ];
    }
  );
}
