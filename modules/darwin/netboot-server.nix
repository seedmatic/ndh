{
  config,
  lib,
  pkgs,
  ndh,
  ...
}:

let
  cfg = config.services.netbootServer;
  bsdpServerScript = pkgs.replaceVars ./netboot-server.d/bsdp-server.py {
    serverIp = cfg.serverIp;
    bootfile = cfg.bootfile;
    subnetPrefix = cfg.subnetPrefix;
    ipPoolStart = toString cfg.ipPoolStart;
    ipPoolEnd = toString cfg.ipPoolEnd;
    leaseTime = toString cfg.leaseTime;
    serverName = cfg.serverName;
    serverNameLen = toString (builtins.stringLength cfg.serverName);
    kiwiMac = lib.replaceStrings [ ":" ] [ "" ] cfg.kiwiMac;
    staticLeases = builtins.toJSON (
      lib.mapAttrs' (mac: ip: lib.nameValuePair (lib.toLower mac) ip) cfg.staticLeases
    );
  };
  # The Apple EFI firmware (N key) runs a single EFI binary fetched over TFTP, so the
  # whole installer (kernel + initrd + cmdline) is one UKI served as the boot file.
  tftpPayload = pkgs.runCommand "netboot-tftp-root" { } ''
    mkdir -p $out
    cp ${cfg.ukiImage}/*.efi $out/${cfg.bootfile}
  '';
in
{
  options.services.netbootServer = {
    enable = lib.mkEnableOption "Enable NetBoot server for Apple Macs (BSDP + DHCP + TFTP)";

    serverIp = lib.mkOption {
      type = lib.types.str;
      default = "172.32.0.1";
      description = "IP address of the NetBoot server on the private network";
    };

    subnetPrefix = lib.mkOption {
      type = lib.types.str;
      default = "172.32.0";
      description = "Subnet prefix (first 3 octets) for the private network";
    };

    kiwiMac = lib.mkOption {
      type = lib.types.str;
      default = "00:22:41:2d:98:66";
      description = "MAC address of the kiwi machine (iMac8,1) to serve";
    };

    staticLeases = lib.mkOption {
      type = lib.types.attrsOf lib.types.str;
      default = { };
      example = {
        "00:22:41:2d:98:66" = "172.32.0.10";
      };
      description = ''
        Fixed MAC -> address reservations, served before the pool so that a client
        keeps its address across restarts and activations.
      '';
    };

    bootfile = lib.mkOption {
      type = lib.types.str;
      default = "nixos-netboot.efi";
      description = ''
        Boot file served to the Apple firmware. Must be an EFI binary: Apple's
        NetBoot cannot run a BIOS loader such as pxelinux.0.
      '';
    };

    ukiImage = lib.mkOption {
      type = lib.types.package;
      description = ''
        Unified kernel image (system.build.uki of an x86_64 netboot installer
        configuration): a directory holding one .efi that bundles kernel,
        initrd and kernel command line.
      '';
    };

    tftpRoot = lib.mkOption {
      type = lib.types.path;
      default = "/private/tftpboot";
      description = "TFTP root directory";
    };

    ipPoolStart = lib.mkOption {
      type = lib.types.int;
      default = 10;
      description = "Start of IP pool for DHCP allocation";
    };

    ipPoolEnd = lib.mkOption {
      type = lib.types.int;
      default = 20;
      description = "End of IP pool for DHCP allocation";
    };

    leaseTime = lib.mkOption {
      type = lib.types.int;
      default = 120;
      description = "DHCP lease time in seconds";
    };

    serverName = lib.mkOption {
      type = lib.types.str;
      default = "bioskop";
      description = "Server name for DHCP sname field";
    };
  };

  config = lib.mkIf cfg.enable {
    system.activationScripts.preActivation.text = lib.mkBefore ''
      /bin/launchctl disable system/com.apple.tftpd
      if /bin/launchctl print system/com.apple.tftpd >/dev/null 2>&1; then
        /bin/launchctl bootout system/com.apple.tftpd
      fi
    '';

    # Sync the boot payload into the TFTP root (tftpd cannot follow the store path)
    system.activationScripts.postActivation.text = ''
      mkdir -p ${cfg.tftpRoot}
      ${pkgs.rsync}/bin/rsync -rL --chmod=a+rX ${tftpPayload}/ ${cfg.tftpRoot}/
    '';

    # TFTP server (macOS native)
    launchd.daemons.tftpd = {
      serviceConfig = {
        ProgramArguments = [
          "/usr/libexec/tftpd"
          "-d"
          "15"
          "-l"
          cfg.tftpRoot
        ];
        Sockets = {
          Listeners = {
            SockServiceName = "tftp";
            SockType = "dgram";
          };
        };
        inetdCompatibility = {
          Wait = true;
        };
        InitGroups = true;
      };
    };

    # BSDP+DHCP server (Python)
    launchd.daemons.bsdp-server = {
      serviceConfig = {
        ProgramArguments = [
          (pkgs.python3 + "/bin/python3")
          "${bsdpServerScript}"
        ];
        KeepAlive = true;
        RunAtLoad = true;
        StandardOutPath = "/var/log/bsdp-server.log";
        StandardErrorPath = "/var/log/bsdp-server.log";
      };
    };
  };
}
