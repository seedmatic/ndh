{
  config,
  pkgs,
  lib,
  ndh,
  self,
  ...
}:

let
  tftpRoot = "/srv/tftp";
  netbootSetupScript = ndh.store.installBinScript "kiwi-netboot-setup" (
    pkgs.replaceVars ./netboot-kiwi.d/kiwi-netboot-setup.sh {
      nixBashTrampoline = "${ndh.context.nixBashTrampoline}";
      tftpRoot = tftpRoot;
      toolPath = lib.makeBinPath [
        pkgs.coreutils
        pkgs.curl
        pkgs.findutils
        pkgs.gnutar
        pkgs.gnugrep
        pkgs.gnused
        pkgs.mount
        pkgs.util-linux
        pkgs.xz
      ];
    }
  );

  netbootDnsmasqConf = pkgs.writeText "dnsmasq-netboot.conf" (
    lib.concatStringsSep "\n" [
      "# Netboot dnsmasq for kiwi (iMac8,1) - proxyDHCP + TFTP + BSDP"
      "interface=lan-br"
      "bind-interfaces"
      "port=0"
      ""
      "enable-tftp"
      "tftp-root=${tftpRoot}"
      ""
      "dhcp-range=192.168.1.0,proxy"
      "dhcp-boot=pxelinux.0"
      ""
      "log-dhcp"
      ""
      "# Apple BSDP support"
      "dhcp-vendorclass=apple-boot,AAPLBSDPC/i386"
      "dhcp-option-force=apple-boot,43,08:04:81:00:00:67"
      "dhcp-option-force=apple-boot,60,AAPLBSDPC/i386"
      "dhcp-boot=net:apple-boot,pxelinux.0"
    ]
  );
in
{
  # Ensure TFTP directory exists
  systemd.tmpfiles.rules = [
    "d ${tftpRoot} 0755 root root -"
    "d ${tftpRoot}/pxelinux.cfg 0755 root root -"
  ];

  # Separate dnsmasq instance for netboot (avoids conflict with main dnsmasq
  # which handles DNS/DHCP on fabric-br, vmnet-mgmt, vmnet-wrkld).
  systemd.services.dnsmasq-netboot = {
    description = "Dnsmasq (netboot for kiwi)";
    after = [
      "network-online.target"
      "systemd-networkd.service"
    ];
    wants = [ "network-online.target" ];
    wantedBy = [ "multi-user.target" ];
    serviceConfig = {
      Type = "simple";
      ExecStart = "${pkgs.dnsmasq}/bin/dnsmasq --no-daemon --conf-file=${netbootDnsmasqConf}";
      Restart = "on-failure";
      RestartSec = "5s";
    };
  };

  # Open firewall ports for netboot
  networking.firewall.allowedUDPPorts = [
    67
    68
    69
    4011
  ];
  networking.firewall.allowedTCPPorts = [ 69 ];

  # Install the netboot setup script
  environment.systemPackages = [ netbootSetupScript ];
}
