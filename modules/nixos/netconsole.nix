# Kernel log over UDP, for machines with no usable console (e.g. Apple EFI, no serial).
# The NIC driver and netconsole are modules, so they are loaded in stage 1; netconsole.netconsole= is
# read by modprobe from the kernel command line. The target MAC is left empty, which sends
# the stream as a broadcast.
{ config, lib, ... }:
let
  cfg = config.ndh.netconsole;
in
{
  options.ndh.netconsole = {
    enable = lib.mkEnableOption "kernel messages over UDP netconsole";
    serverIp = lib.mkOption {
      type = lib.types.str;
      description = "Target address of the stream: the receiving host, or the link's broadcast address.";
    };
    clientIp = lib.mkOption {
      type = lib.types.str;
      description = "Source address used by the stream; the interface has none yet in stage 1.";
    };
    port = lib.mkOption {
      type = lib.types.port;
      default = 6666;
      description = "UDP port, both source and target.";
    };
    nicModules = lib.mkOption {
      type = lib.types.listOf lib.types.str;
      default = [ ];
      description = "NIC driver modules to load in stage 1, before netconsole.";
    };
    device = lib.mkOption {
      type = lib.types.str;
      default = "eth0";
      description = "Kernel name of the interface in stage 1, before udev renames it.";
    };
  };

  config = lib.mkIf cfg.enable {
    # netconsole and the NIC driver module are loaded in stage 1.
    # No kernel patch: sky2/virtio_net are standard modules.
    boot.initrd.kernelModules = cfg.nicModules ++ [
      "netconsole"
      "configfs"
    ];
    # systemd-modules-load inserts the list in parallel, so netconsole could bind before the NIC driver
    # had registered the interface ("eth0 doesn't exist, aborting"): load the drivers first. A driver whose
    # hardware is absent loads anyway. modprobe.d/nixos.conf is shipped in the initrd too.
    boot.extraModprobeConfig = lib.optionalString (cfg.nicModules != [ ]) ''
      softdep netconsole pre: ${lib.concatStringsSep " " cfg.nicModules}
    '';
    boot.kernelParams = [
      "ignore_loglevel"
      "netconsole=${toString cfg.port}@${cfg.clientIp}/${cfg.device},${toString cfg.port}@${cfg.serverIp}/ff:ff:ff:ff:ff:ff"
      "netconsole.netconsole=${toString cfg.port}@${cfg.clientIp}/${cfg.device},${toString cfg.port}@${cfg.serverIp}/"
    ];
  };
}
