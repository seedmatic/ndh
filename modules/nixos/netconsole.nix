# Kernel log over UDP, for machines with no usable console (kiwi: Apple EFI, no serial).
# sky2 and netconsole are modules, so they are loaded in stage 1; netconsole.netconsole= is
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
      description = "Address of the host receiving the stream.";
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
    device = lib.mkOption {
      type = lib.types.str;
      default = "eth0";
      description = "Kernel name of the interface in stage 1, before udev renames it.";
    };
  };

  config = lib.mkIf cfg.enable {
    boot.initrd.kernelModules = [
      "sky2"
      "configfs"
      "netconsole"
    ];
    boot.kernelParams = [
      "ignore_loglevel"
      "loglevel=8"
      "netconsole.netconsole=${toString cfg.port}@${cfg.clientIp}/${cfg.device},${toString cfg.port}@${cfg.serverIp}/"
    ];
  };
}
