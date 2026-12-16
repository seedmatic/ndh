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
  };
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

    bootfile = lib.mkOption {
      type = lib.types.str;
      default = "pxelinux.0";
      description = "Boot file to serve via TFTP";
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
    # TFTP server (macOS native)
    launchd.daemons.tftpd = {
      serviceConfig = {
        ProgramArguments = [
          "/usr/libexec/tftpd"
          "-i"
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
