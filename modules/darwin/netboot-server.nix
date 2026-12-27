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
    ipxeBootUrl = cfg.ipxeBootUrl;
    subnetPrefix = cfg.subnetPrefix;
    ipPoolStart = toString cfg.ipPoolStart;
    ipPoolEnd = toString cfg.ipPoolEnd;
    leaseTime = toString cfg.leaseTime;
    serverName = cfg.serverName;
    serverNameLen = toString (builtins.stringLength cfg.serverName);
    clientMac = lib.replaceStrings [ ":" ] [ "" ] cfg.clientMac;
    staticLeases = builtins.toJSON (
      lib.mapAttrs' (mac: ip: lib.nameValuePair (lib.toLower mac) ip) cfg.staticLeases
    );
  };
  # The Apple EFI firmware (N key) runs a single EFI binary fetched over TFTP.
  # When ipxeImage is set, serve iPXE (which chains to boot.ipxe over HTTP)
  # instead of the UKI, bypassing the TFTP/UKI size limit.
  ipxeUkiFile = "nixos-netboot-uki.efi";
  ipxeBootScript = ndh.store.writeText "netboot-ipxe-boot" ''
    #!ipxe
    dhcp
    chain http://${cfg.serverIp}:8080/${ipxeUkiFile}
  '';
  ipxeHttpPayload = ndh.store.runCommand "netboot-ipxe-http-payload" { } ''
    mkdir -p $out
    cp ${ipxeBootScript} $out/boot.ipxe
    cp ${cfg.ukiImage}/*.efi $out/${ipxeUkiFile}
  '';
  tftpPayload = pkgs.runCommand "netboot-tftp-root" { } ''
    mkdir -p $out
    ${
      if cfg.ipxeImage != null then
        ''
          cp ${cfg.ipxeImage}/ipxe.efi $out/${cfg.bootfile}
        ''
      else
        ''
          cp ${cfg.ukiImage}/*.efi $out/${cfg.bootfile}
        ''
    }
  '';
in
{
  imports = [
    (lib.mkRenamedOptionModule
      [ "services" "netbootServer" "kiwiMac" ]
      [ "services" "netbootServer" "clientMac" ]
    )
  ];

  options.services.netbootServer = {
    enable = lib.mkEnableOption "Enable NetBoot server for Apple Macs (BSDP + DHCP + TFTP)";

    serverIp = lib.mkOption {
      type = lib.types.str;
      description = "IP address of the NetBoot server on the private network";
    };

    subnetPrefix = lib.mkOption {
      type = lib.types.str;
      description = "Subnet prefix (first 3 octets) for the private network";
    };

    clientMac = lib.mkOption {
      type = lib.types.str;
      description = "MAC address of the selected NetBoot client (from the catalog netplan)";
    };

    staticLeases = lib.mkOption {
      type = lib.types.attrsOf lib.types.str;
      default = { };
      example = {
        "00:11:22:33:44:55" = "172.32.0.10";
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

    ipxeBootUrl = lib.mkOption {
      type = lib.types.str;
      default = "";
      description = ''
        URL of the iPXE boot script (boot.ipxe) served over HTTP. When set,
        the BSDP server detects iPXE clients (requests without option 43) and
        sends this URL instead of BOOTFILE. The script chainloads the UKI over
        HTTP so Linux starts through its EFI stub.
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

    ipxeImage = lib.mkOption {
      type = lib.types.nullOr lib.types.path;
      default = null;
      description = ''
        Path to an iPXE EFI binary (ipxe.efi) to serve over TFTP instead of
        the UKI. When set, the TFTP payload serves iPXE, which chains to
        boot.ipxe over HTTP, bypassing the TFTP/UKI size limit.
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
      default = config.networking.hostName;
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

    # Sync the boot payload into the TFTP root (tftpd cannot follow the store path). The symlinks are not
    # GC roots and the generation only keeps them while it exists, so pin the payloads explicitly.
    system.activationScripts.postActivation.text = ''
      mkdir -p ${cfg.tftpRoot} /nix/var/nix/gcroots
      ln -sfn ${tftpPayload} /nix/var/nix/gcroots/ndh-netboot-tftp-payload
      ln -sfn ${tftpPayload}/${cfg.bootfile} ${cfg.tftpRoot}/${cfg.bootfile}
      ${lib.optionalString (cfg.ipxeImage != null) ''
        ln -sfn ${ipxeHttpPayload} /nix/var/nix/gcroots/ndh-netboot-http-payload
        ln -sfn ${ipxeHttpPayload}/boot.ipxe ${cfg.tftpRoot}/boot.ipxe
        ln -sfn ${ipxeHttpPayload}/${ipxeUkiFile} ${cfg.tftpRoot}/${ipxeUkiFile}
      ''}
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
