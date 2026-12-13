# Rescue mode of a darwin host: it serves the NetBoot UKI to the machines of the private link.
# Imported only by the <host>-rescue variants (flake/outputs.nix), so the plain host neither runs
# the server nor builds the UKI; the next plain switch, or a return to an earlier generation, ends it.
# Every host reuses the same private segment (catalog netbootLink): each one has its own link to its
# targets, isolated by NAT, so only one server answers on a given link.
{ self, ... }:
let
  link = self.netbootLink;
in
{
  imports = [ ./netboot-server.nix ];

  services.netbootServer = {
    enable = true;
    inherit (link) serverIp subnetPrefix;
    kiwiMac = link.kiwi.mac;
    staticLeases.${link.kiwi.mac} = link.kiwi.ip;
    # Bringup system UKI (lighter: the store lives on the EROFS layers on disk,
    # not bundled in the UKI). Boots the target disk's root + EROFS stack.
    ukiImage = self.nixosConfigurations.kiwi-bringup.config.system.build.uki;
  };
}
