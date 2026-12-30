{
  lib,
  guestPkgs,
  poolName ? "kiwi",
  espLabel ? "kiwi-ESP-ext",
  hostName ? "kiwi",
  extraModules ? [ ],
  guestSystem ? null,
  name ? "${hostName}-disk-image",
  ...
}@args:
import ./netinstall-image.nix (
  builtins.removeAttrs args [
    "extraModules"
    "hostName"
  ]
  // {
    inherit poolName espLabel name;
    guestSystem =
      if guestSystem != null then
        guestSystem
      else
        lib.nixosSystem {
          system = "x86_64-linux";
          pkgs = guestPkgs;
          specialArgs = { inherit poolName espLabel; };
          modules = [
            (import ../../hosts/${hostName}/nixos.nix { inherit poolName espLabel; })
            {
              config.imac.poolName = lib.mkForce poolName;
              config.imac.espLabel = lib.mkForce espLabel;
            }
          ]
          ++ extraModules;
        };
  }
)
