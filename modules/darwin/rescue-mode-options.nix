{ lib, ... }:
{
  options.ndh.rescueMode.netboot = lib.mkOption {
    type = lib.types.enum [
      "kiwi-netrescue"
      "kiwi-netinstall"
    ];
    description = ''
      nixosConfiguration whose UKI the server serves. `kiwi-netrescue` mounts /nix/store from the EROFS
      zvols of the machine's installed `tank`; `kiwi-netinstall` is the installer for a blank disk.
    '';
  };
}
