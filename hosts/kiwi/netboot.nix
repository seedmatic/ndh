# kiwi (iMac8,1) profile layered on modules/nixos/nerd-netboot.nix.
{
  config,
  lib,
  pkgs,
  ...
}:
let
  initrdHostKey = pkgs.runCommand "kiwi-netboot-initrd-ssh-key" { } ''
    ${pkgs.openssh}/bin/ssh-keygen -t ed25519 -N "" -f $out/ssh_host_ed25519_key >/dev/null
  '';
in
{
  networking.hostName = "kiwi-netboot";

  boot.kernelParams = [
    "tsc=unstable"
    "memmap=16K$0x7b160000"
    "nokaslr"
    "net.ifnames=0"
  ];

  ndh.netconsole.nicModules = [ "sky2" ];

  # sky2 is loaded as a module in initrd (see netconsole.nix nicModules).
  # (Builtin kernelPatches were removed to avoid kernel config validation
  # issues; the driver loads in initrd instead.)

  boot.initrd.network.enable = true;
  boot.initrd.network.ssh = {
    enable = true;
    port = 22;
    ignoreEmptyHostKeys = true;
    authorizedKeys = [
      "ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAIHxW179T5WREXm2egAfX42LsqBZ2WClItOhdZ/HQfJJ3 nxmatic@operator"
    ];
    extraConfig = "HostKey /etc/ssh/ssh_host_ed25519_key";
  };
  boot.initrd.secrets = {
    "/etc/ssh/ssh_host_ed25519_key" = "${initrdHostKey}/ssh_host_ed25519_key";
  };
}
