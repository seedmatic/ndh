# Rescue mode of a darwin host: it serves the NetBoot UKI to the machines of the private link.
# Imported only by the <host>-rescue variants (flake/outputs.nix), so the plain host neither runs
# the server nor builds the UKI; the next plain switch, or a return to an earlier generation, ends it.
# Every host reuses the same private segment (catalog netbootLink): each one has its own link to its
# targets, isolated by NAT, so only one server answers on a given link.
{ config, self, ... }:
let
  link = self.netbootLink;
  server = config.services.netbootServer;
  netboot = self.nixosConfigurations.kiwi-netboot.config;
in
{
  imports = [ ./netboot-server.nix ];

  services.netbootServer = {
    enable = true;
    inherit (link) serverIp subnetPrefix;
    kiwiMac = link.kiwi.mac;
    staticLeases.${link.kiwi.mac} = link.kiwi.ip;
    # Netboot installer UKI (autonome, réseau/SSH en initrd, zfs/disko).
    # Le rescue atterrit sur l'environnement netboot, pas sur bringup.
    ukiImage = netboot.system.build.uki;
  };

  # The rescue generation's marker: the operator's emulator (pkgs/qemu-host.d/) runs only where it exists,
  # and its netboot mode reproduces this link (addresses, served boot file, reserved MAC, netconsole).
  environment.etc."ndh/rescue-mode.json".text = builtins.toJSON {
    inherit (server)
      serverIp
      subnetPrefix
      tftpRoot
      bootfile
      ;
    machines.kiwi = {
      inherit (link.kiwi) mac ip;
      netconsolePort = netboot.ndh.netconsole.port;
    };
  };
}
