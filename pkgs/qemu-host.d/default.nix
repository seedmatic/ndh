# Operator-side emulator of the fleet's Intel iMacs (`nix run .#qemu-host -- <host> <mode>`), darwin only.
# The machines are the hosts with a hosts/<name>/imac.nix; their facts are baked in as
# profiles.json. The tool runs only on the rescue generation of the darwin host (`ndh-switch --netrescue|--netinstall`),
# whose marker /etc/ndh/rescue-mode.json (modules/darwin/rescue-mode.nix) gives the link to emulate.
{
  pkgs,
  imacs,
}:
let
  # The x86_64 OVMF pair that boots kiwi under q35 + Apple SMC (the nixpkgs OVMF does not, operator
  # 2026-12-23), pinned at the commit it was taken from; its edk2 version is not identified yet.
  firmwareCommit = "143da113c5db0242e55639d0300df66267e3f5e7";
  firmware =
    name: hash:
    pkgs.fetchurl {
      url = "https://raw.githubusercontent.com/ckane/uefi-rust-os/${firmwareCommit}/part1/uefiloader/qemu-testing/${name}";
      inherit hash;
    };
  ovmfCode = firmware "OVMF_CODE.fd" "sha256-eELoX7e7+SmIjv8lRFCLnZ2kBbQBTzfk5AGuveJ8CFw=";
  ovmfVars = firmware "OVMF_VARS.fd" "sha256-btmHrzo8FVvnFmX1EOrj4Aftqbi5Sv1Z1F6RxKEVZcw=";
  profiles = pkgs.writeText "qemu-host-profiles.json" (builtins.toJSON imacs);
in
pkgs.writeShellApplication {
  name = "qemu-host";
  runtimeInputs = [
    pkgs.qemu
    pkgs.yq-go
  ];
  # The commas are inside qemu option values (q35,accel=tcg), not array separators.
  excludeShellChecks = [ "SC2054" ];
  text =
    builtins.replaceStrings
      [ "@profiles@" "@ovmfCode@" "@ovmfVars@" ]
      [ "${profiles}" "${ovmfCode}" "${ovmfVars}" ]
      (builtins.readFile ./qemu-host.sh);
}
