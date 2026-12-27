# Rescue mode of a darwin host: it serves the NetBoot UKI to the machines of the private link.
# Imported only by the <host>-netrescue / <host>-netinstall variants, so the plain host neither runs
# the server nor builds the UKI; the next plain switch, or a return to an earlier generation, ends it.
# Every server uses the selected target's private catalog segment: each one has its own link to its
# targets, isolated on a host-only network, so only one server answers on a given link.
{
  config,
  lib,
  pkgs,
  self,
  ...
}:
let
  cfg = config.ndh.rescueMode;
  link = self.netbootTargets.${cfg.target}.link;
  server = config.services.netbootServer;
  netboot = self.nixosConfigurations.${config.ndh.rescueMode.netboot}.config;
  installBundle =
    self.packages.${
      lib.replaceStrings [ "darwin" ] [ "linux" ] pkgs.stdenv.hostPlatform.system
    }."${cfg.target}-install-bundle";
  # The host's one rescue interface for its emulated machines (rescue-mode.d/ndhrescue.sh): a vmnet
  # host-mode network without macOS DHCP (a network identifier is set), so bsdp-server is its only DHCP.
  # macOS names the bridge itself (bridgeN, no rename: `ifconfig name` is refused), so the script takes
  # the bridge that appears and gives it the link's server address. The identifier is fixed so every
  # run joins the same isolated network.
  rescueSocket = "/var/run/ndhrescue.sock";
  ndhrescue = pkgs.writeShellScript "ndhrescue" (
    builtins.replaceStrings
      [ "@socketVmnet@" "@socket@" "@networkId@" "@serverIp@" ]
      [
        "${pkgs.socket-vmnet}/bin/socket_vmnet"
        rescueSocket
        "5d1c3b52-9a7e-4f0e-8c61-0b2e7a4d9f13"
        link.serverIp
      ]
      (builtins.readFile ./rescue-mode.d/ndhrescue.sh)
  );
  # The machines of the link, each with the netconsole stream its kernel sends to the server address.
  machines.${cfg.target} = {
    inherit (link.client) mac ip;
    netconsolePort = netboot.ndh.netconsole.port;
    netconsoleLog = "/var/log/netconsole-${cfg.target}.log";
  };
  # The receiver's own binary (socat is a symlink to it): the application firewall keys its verdict on
  # the signed binary, and a nix binary is signed ad hoc, so a new socat would ask again.
  socat = "${pkgs.socat}/bin/socat1";
in
{
  imports = [
    ./netboot-server.nix
    ./rescue-mode-options.nix
  ];

  services.netbootServer = {
    enable = true;
    inherit (link) serverIp subnetPrefix;
    clientMac = link.client.mac;
    staticLeases.${link.client.mac} = link.client.ip;
    # Netboot installer UKI (autonome, réseau/SSH en initrd, zfs/disko).
    # Le rescue atterrit sur l'environnement netboot, pas sur bringup.
    ukiImage = netboot.system.build.uki;
    # iPXE chainloading: serve kernel+initrd over HTTP to bypass the TFTP/UKI
    # size limit (~32MB). The BSDP server detects iPXE clients and sends this
    # URL instead of the UKI bootfile.
    ipxeBootUrl = "http://${link.serverIp}:8080/boot.ipxe";
    # Serve iPXE over TFTP instead of the UKI. When set, the TFTP payload
    # is ipxe.efi, which chains to boot.ipxe over HTTP.
    ipxeImage = pkgs.pkgsCross.gnu64.ipxe.override {
      embedScript = pkgs.writeText "ipxe-boot.ipxe" ''
        #!ipxe
        dhcp
        chain ${link.serverIp}:8080/boot.ipxe
      '';
      firmwareBinary = "ipxe.efi";
    };
  };

  launchd.daemons = {
    ndhrescue.serviceConfig = {
      ProgramArguments = [ "${ndhrescue}" ];
      KeepAlive = true;
      RunAtLoad = true;
      StandardOutPath = "/var/log/ndhrescue.log";
      StandardErrorPath = "/var/log/ndhrescue.log";
    };
    ipxe-http.serviceConfig = {
      ProgramArguments = [
        "${pkgs.python3}/bin/python3"
        "-m"
        "http.server"
        "8080"
        "--directory"
        "/tmp/ipxe-http"
      ];
      KeepAlive = true;
      RunAtLoad = true;
      StandardOutPath = "/var/log/ipxe-http.log";
      StandardErrorPath = "/var/log/ipxe-http.log";
    };
  }
  // lib.mapAttrs' (
    name: m:
    lib.nameValuePair "netconsole-${name}" {
      serviceConfig = {
        # Bound to the wildcard: the server address exists only once ndhrescue (or the wired link) is up.
        ProgramArguments = [
          socat
          "-u"
          "UDP-RECV:${toString m.netconsolePort},reuseaddr"
          "OPEN:${m.netconsoleLog},creat,append"
        ];
        KeepAlive = true;
        RunAtLoad = true;
        StandardErrorPath = "/var/log/netconsole-receiver.log";
      };
    }
  ) machines;

  # Let the receiver through the application firewall, or its inbound flows wait on a prompt and the
  # stream is dropped.
  system.activationScripts.postActivation.text = ''
    /usr/libexec/ApplicationFirewall/socketfilterfw --add ${socat} >/dev/null
    /usr/libexec/ApplicationFirewall/socketfilterfw --unblockapp ${socat} >/dev/null
  '';

  # The rescue generation's marker: the operator's emulator (pkgs/qemu-host.d/) runs only where it exists,
  # and its netboot mode reproduces this link (addresses, served boot file, reserved MAC, netconsole).
  environment.etc = {
    "ndh/rescue-mode.json".text = builtins.toJSON (
      {
        inherit (cfg) target variant;
        inherit (server)
          serverIp
          subnetPrefix
          tftpRoot
          bootfile
          ;
        inherit rescueSocket machines;
      }
      // lib.optionalAttrs (cfg.variant == "netinstall") {
        install = {
          bundle = toString installBundle;
          system = toString installBundle.system;
        };
      }
    );
  }
  // lib.optionalAttrs (cfg.variant == "netinstall") {
    "ndh/netinstall-bundle".source = installBundle;
  };
}
