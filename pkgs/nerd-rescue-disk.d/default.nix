# The nerd rescue disk: `content` is the file tree of its FAT32 volume (built on x86_64-linux,
# like the UKI it carries) and `writer` is the operator-side command that formats a USB disk
# and copies that tree onto it.
{
  pkgs,
  pkgsLinux,
  uki,
}:
let
  content = pkgsLinux.runCommand "nerd-rescue-disk-content" { } ''
    mkdir -p $out/EFI/BOOT
    cp ${pkgsLinux.edk2-uefi-shell}/shell.efi $out/EFI/BOOT/BOOTX64.EFI
    cp ${./startup.nsh} $out/startup.nsh
    cp ${./boot.nsh} $out/boot.nsh
    cp ${./debug.nsh} $out/debug.nsh
    cp ${uki}/*.efi $out/nixos-netboot.efi
  '';
in
{
  inherit content;
  writer = pkgs.writeShellApplication {
    name = "nerd-rescue-disk";
    text = builtins.replaceStrings [ "@content@" ] [ "${content}" ] (builtins.readFile ./write-disk.sh);
  };
}
