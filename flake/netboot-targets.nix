{
  defaultTarget = "kiwi";
  targets.kiwi = {
    system = "x86_64-linux";
    segment = "kiwi-netboot";
    client = "kiwi-netboot";
    modules = [ ../hosts/kiwi/netboot.nix ];
    variants = {
      netrescue = [ ../modules/nixos/netboot-erofs-zvol-store.nix ];
      netinstall = [ ];
    };
  };
}
