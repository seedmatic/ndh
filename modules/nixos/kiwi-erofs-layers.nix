# Canonical layout of the split /nix/store for kiwi (iMac8,1, x86_64).
#
# Kiwi is standalone: two layers instead of bringup's three.  The base layer
# is the kiwi-netboot closure, so the netboot installer mounts it as-is; the
# second layer carries the installed system minus that base.  No fleet-generic
# layer: kiwi shares no store with the aarch64 fleet.
#
# Same shape as erofs-store-layers.nix so the consumers (kiwi-disk-image.nix,
# erofs-store-mount.nix, hosts/kiwi/disko.nix) can project over it.
let
  layers = [
    {
      name = "minimal";
      label = "nix-store-minimal";
      roMountPoint = "/nix/.ro-store";
      imageName = "store";
      uuid = "9f4a1d2e-6c83-4b17-9e5a-2d7f0c8b3a61";
      purpose = "kiwi netboot base closure";
    }
    {
      name = "kiwi";
      label = "nix-store-kiwi";
      roMountPoint = "/nix/.ro-store.002";
      imageName = "store-002";
      uuid = "9f4a1d2e-6c83-4b17-9e5a-2d7f0c8b3b02";
      purpose = "installed kiwi closure, minus the netboot base";
    }
  ];

  labelLimit = 15;
  overlongLabels = builtins.filter (layer: builtins.stringLength layer.label > labelLimit) layers;
  distinctLabels = builtins.attrNames (
    builtins.listToAttrs (
      map (layer: {
        name = layer.label;
        value = null;
      }) layers
    )
  );
in
assert overlongLabels == [ ] || throw "kiwi-erofs-layers: label too long";
assert
  builtins.length distinctLabels == builtins.length layers
  || throw "kiwi-erofs-layers: duplicate label";
{
  rwMountPoint = "/nix/.rw-store";
  rwDataset = "nerd/nix/rwstore";
  storeMountPoint = "/nix/store";
  inherit layers;
}
