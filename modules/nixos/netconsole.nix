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
    builtin = lib.mkOption {
      type = lib.types.bool;
      default = false;
      description = "netconsole and NIC driver are built into the kernel (requires boot.kernelPatches); uses the built-in netconsole= param instead of the module form.";
    };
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
    # Build the NIC drivers into the kernel so the interface is ready before
    # initrd module loading. NETCONSOLE itself stays a module: forcing it
    # builtin makes NETCONSOLE_DYNAMIC an unused option on 6.12.121 (nixpkgs
    # config validation), so netconsole is loaded in stage 1 instead.
    boot.kernelPatches = [
      {
        name = "ndh-netconsole-builtin";
        patch = null;
        extraConfig = ''
          SKY2 y
        '';
      }
    ];
    # Only load helper modules in initrd when the drivers are NOT built in.
    boot.initrd.kernelModules = lib.optionals (!cfg.builtin) (cfg.nicModules ++ [ "netconsole" ]) ++ [
      "configfs"
    ];
    # ignore_loglevel is provided by the central boot-kernel-params module.
    ndh.boot.kernelParams.ignoreLoglevel = true;
    boot.kernelParams = [
      "netconsole=${toString cfg.port}@${cfg.clientIp}/${cfg.device},${toString cfg.port}@${cfg.serverIp}/ff:ff:ff:ff:ff:ff"
      "netconsole.netconsole=${toString cfg.port}@${cfg.clientIp}/${cfg.device},${toString cfg.port}@${cfg.serverIp}/"
    ];
  };
}
