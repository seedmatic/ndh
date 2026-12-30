{
  poolName ? "tank",
  espLabel ? (if poolName == "external" then "kumquat-ESP-ext" else "kumquat-ESP"),
  ...
}@args:
import ../../modules/nixos/netinstall-disko.nix (args // { inherit poolName espLabel; })
