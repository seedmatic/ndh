# Shared NixOS/iMac/host EROFS stack. Only host closures differ between targets.
let
  layers = [
    {
      name = "nixos";
      label = "nix-nixos";
      roMountPoint = "/nix/.ro-store.nixos";
      imageName = "store";
      zvolName = "nix-store-nixos";
      sizeBytes = 2 * 1024 * 1024 * 1024;
      uuid = "9f4a1d2e-6c83-4b17-9e5a-2d7f0c8b3a61";
      purpose = "shared generic NixOS closure";
    }
    {
      name = "imac";
      label = "nix-imac";
      roMountPoint = "/nix/.ro-store.imac";
      imageName = "store-002";
      zvolName = "nix-store-imac";
      sizeBytes = 6 * 1024 * 1024 * 1024;
      uuid = "9f4a1d2e-6c83-4b17-9e5a-2d7f0c8b3b03";
      purpose = "shared iMac closure, minus the NixOS base";
    }
    {
      name = "host";
      label = "nix-host";
      roMountPoint = "/nix/.ro-store.host";
      imageName = "store-003";
      zvolName = "nix-store-host";
      sizeBytes = 6 * 1024 * 1024 * 1024;
      uuid = "9f4a1d2e-6c83-4b17-9e5a-2d7f0c8b3b02";
      purpose = "host and netrescue closures, minus the shared bases";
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
assert overlongLabels == [ ] || throw "netinstall-store-layers: label too long";
assert
  builtins.length distinctLabels == builtins.length layers
  || throw "netinstall-store-layers: duplicate label";
{
  rwMountPoint = "/nix/.rw-store";
  rwDataset = "nerd/nix/rwstore";
  storeMountPoint = "/nix/store";
  inherit layers;
}
