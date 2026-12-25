# Runtime mount of the shared netinstall EROFS stack with a ZFS-backed upper.
{ lib, ... }:
let
  storeLayers = import ./netinstall-store-layers.nix;

  # overlayfs stacks lowerdir from the rightmost: the newest layer goes first.
  lowerdirs = lib.reverseList (map (layer: layer.roMountPoint) storeLayers.layers);
in
{
  boot.initrd.supportedFilesystems.erofs = true;
  boot.initrd.kernelModules = lib.mkAfter [ "erofs" ];

  fileSystems =
    (lib.listToAttrs (
      map (layer: {
        name = layer.roMountPoint;
        value = {
          device = "/dev/disk/by-label/${layer.label}";
          fsType = "erofs";
          options = [ "ro" ];
          # The closure spans the whole stack: a missing layer is a missing store.
          neededForBoot = true;
        };
      }) storeLayers.layers
    ))
    // {
      ${storeLayers.storeMountPoint} = {
        overlay = {
          lowerdir = lowerdirs;
          upperdir = "${storeLayers.rwMountPoint}/upper";
          workdir = "${storeLayers.rwMountPoint}/work";
        };
        neededForBoot = true;
      };
    };
}
