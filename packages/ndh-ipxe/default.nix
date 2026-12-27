{
  pkgs,
  pkgsLinux,
  serverIp,
}:
pkgsLinux.ipxe.override {
  embedScript = pkgs.writeText "ipxe-boot.ipxe" ''
    #!ipxe
    dhcp
    chain http://${serverIp}:8080/boot.ipxe
  '';
  firmwareBinary = "ipxe.efi";
}
