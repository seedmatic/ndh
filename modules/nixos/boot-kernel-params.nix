# Central kernel-parameter module.
#
# Single source of truth for the common kernel command-line parameters shared
# across the fleet's NixOS hosts and netboot images.  Hosts and specialised
# modules (console-serial, netconsole, ...) enable named groups instead of
# re-stating the same strings.
#
# Absorbs the former efi-kernel.nix options under ndh.boot.kernelParams.
{
  config,
  lib,
  pkgs,
  ...
}:
let
  cfg = config.ndh.boot.kernelParams;
in
{
  options.ndh.boot.kernelParams = {
    console = lib.mkOption {
      type = lib.types.enum [
        "none"
        "tty0"
        "tty0+hvc0"
        "serial"
      ];
      default = "none";
      description = "Console selection: tty0, tty0+hvc0 (serial guest), or a serial port.";
    };

    earlyprintk = lib.mkOption {
      type = lib.types.enum [
        "none"
        "efi"
        "efi,keep"
      ];
      default = "none";
      description = "earlyprintk mode (EFI console).";
    };

    earlycon = lib.mkOption {
      type = lib.types.enum [
        "none"
        "efifb"
        "efifb,ram"
      ];
      default = "none";
      description = "earlycon framebuffer (efifb). Use efifb,ram to disable write-combining.";
    };

    keepBootcon = lib.mkOption {
      type = lib.types.bool;
      default = false;
      description = "Add keep_bootcon to avoid a black screen before the graphics driver initializes.";
    };

    netIfnames = lib.mkOption {
      type = lib.types.bool;
      default = true;
      description = "Emit net.ifnames=0 (stable interface names).";
    };

    kiwiHardware = lib.mkOption {
      type = lib.types.bool;
      default = false;
      description = "Emit kiwi bare-metal hardware workarounds (tsc=unstable, nokaslr, memmap).";
    };

    initrdDebug = lib.mkOption {
      type = lib.types.bool;
      default = false;
      description = "Emit rd.shell, rd.debug, rd.systemd.debug_shell.";
    };

    ignoreLoglevel = lib.mkOption {
      type = lib.types.bool;
      default = false;
      description = "Emit ignore_loglevel (also pulled in by verbose and netconsole).";
    };

    verbose = lib.mkOption {
      type = lib.types.bool;
      default = false;
      description = "Emit ignore_loglevel and efi=debug for full debugging.";
    };

    customKernelConfig = lib.mkOption {
      type = lib.types.bool;
      default = false;
      description = "Force EFI/earlycon kernel config options (EFI, SERIAL_EARLYCON, EFI_EARLYCON) via boot.kernelPatches.";
    };

    extra = lib.mkOption {
      type = lib.types.listOf lib.types.str;
      default = [ ];
      description = "Additional kernel parameters (escape hatch).";
    };
  };

  config = {
    assertions = lib.mkIf cfg.customKernelConfig [
      {
        assertion =
          (config.boot.loader.systemd-boot.enable or false)
          || ((config.boot.loader.grub.enable or false) && (config.boot.loader.grub.efiSupport or false));
        message = "boot-kernel-params: an EFI bootloader (systemd-boot or grub with EFI support) must be enabled for customKernelConfig.";
      }
    ];

    boot.kernelParams = lib.mkMerge [
      (lib.optionals (cfg.console == "tty0") [ "console=tty0" ])
      (lib.optionals (cfg.console == "tty0+hvc0") [
        "console=tty0"
        "console=hvc0"
      ])
      (lib.optionals (cfg.console == "serial") [ "console=ttyS0,115200" ])
      (lib.optionals (cfg.earlyprintk != "none") [ "earlyprintk=${cfg.earlyprintk}" ])
      (lib.optionals (cfg.earlycon != "none") [ "earlycon=${cfg.earlycon}" ])
      (lib.optionals cfg.keepBootcon [ "keep_bootcon" ])
      (lib.optionals cfg.netIfnames [ "net.ifnames=0" ])
      (lib.optionals cfg.kiwiHardware [
        "tsc=unstable"
        "nokaslr"
        "memmap=16K$0x7b160000"
      ])
      (lib.optionals cfg.initrdDebug [
        "rd.shell"
        "rd.debug"
        "rd.systemd.debug_shell"
      ])
      (lib.optionals (cfg.ignoreLoglevel || cfg.verbose) [ "ignore_loglevel" ])
      (lib.optionals cfg.verbose [ "efi=debug" ])
      cfg.extra
    ];

    boot.kernelPatches = lib.mkIf cfg.customKernelConfig [
      {
        name = "efi-earlycon-config";
        patch = null;
        extraStructuredConfig = {
          EFI = lib.kernel.yes;
          SERIAL_EARLYCON = lib.kernel.yes;
          EFI_EARLYCON = lib.kernel.yes;
        };
      }
    ];
  };
}
