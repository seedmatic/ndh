# Netconsole configuration derived from the catalog for NixOS guests.
#
# A NixOS guest streams its kernel log to its darwin peer over UDP.  The peer
# and guest addresses are derived from catalog.netplan so they are never
# restated here.
{
  config,
  lib,
  ndh,
  ...
}:
let
  hostName = config.networking.hostName;
  peerName = lib.removeSuffix "-nixos" hostName;
  catalog = ndh.context.catalog;
in
{
  imports = [ ./netconsole.nix ];

  config = {
    ndh.netconsole = {
      enable = true;
      builtin = false;
      serverIp = catalog.netplan.lan.hosts.${peerName}.ip;
      clientIp = catalog.netplan.lan.hosts.${hostName}.ip;
      nicModules = [ "virtio_net" ];
      device = "eth0";
    };
  };
}
