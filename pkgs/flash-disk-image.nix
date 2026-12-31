# Operator-side tool: flash a raw disk image onto a block device, wiping the
# partition table first so a stale GPT/MBR from a previous install cannot
# confuse the kernel or the image's own partition layout.
#
# Usage: flash-disk-image /dev/sdX /path/to/image.img
#        flash-disk-image /dev/sdX /path/to/image.img --no-wipe   (skip wipe)
{ pkgs }:
pkgs.writeShellApplication {
  name = "flash-disk-image";
  runtimeInputs = [
    pkgs.coreutils
    pkgs.util-linux
    pkgs.gptfdisk
  ];
  text = builtins.readFile ./flash-disk-image.sh;
}
