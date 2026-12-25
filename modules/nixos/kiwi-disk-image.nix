{
  lib,
  guestPkgs,
  sopsNix,
  poolName ? "kiwi",
  espLabel ? "kiwi-ESP-ext",
  extraModules ? [ ],
  guestSystem ? null,
  name ? "kiwi-disk-image",
  ...
}@args:
import ./netinstall-image.nix (
  builtins.removeAttrs args [
    "sopsNix"
    "extraModules"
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
          modules = [
            sopsNix.nixosModules.sops
            ../../hosts/kiwi/nixos.nix
            { config.imac = { inherit poolName espLabel; }; }
          ]
          ++ extraModules;
        };
  }
)
