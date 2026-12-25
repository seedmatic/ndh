{
  poolName ? "tank",
  espLabel ? (if poolName == "external" then "kiwi-ESP-ext" else "kiwi-ESP"),
  ...
}@args:
import ../../modules/nixos/netinstall-disko.nix (args // { inherit poolName espLabel; })
