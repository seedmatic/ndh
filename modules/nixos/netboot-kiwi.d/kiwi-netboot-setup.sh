#!/usr/bin/env bash
# kiwi-netboot-setup: download NixOS x86_64 netboot files for kiwi (iMac8,1).
# @codebase
# shellcheck shell=bash
source @nixBashTrampoline@
PATH="@toolPath@:/usr/bin:/bin"

tftp_root="@tftpRoot@"
nixos_version="26.11"
base_url="https://github.com/nix-community/nixos-images/releases/download/nixos-${nixos_version}"

set -euo pipefail

echo "=== Downloading NixOS ${nixos_version} x86_64 netboot files ==="
mkdir -p "${tftp_root}/pxelinux.cfg"
cd /tmp

if [ ! -f "${tftp_root}/bzImage" ]; then
  echo "Downloading bzImage..."
  curl -sL -o "${tftp_root}/bzImage" \
    "${base_url}/bzImage-x86_64-linux"
  echo "Downloading initrd..."
  curl -sL -o "${tftp_root}/initrd" \
    "${base_url}/initrd-x86_64-linux"
  echo "Boot files downloaded."
else
  echo "bzImage already exists, skipping download."
fi

if [ ! -f "${tftp_root}/pxelinux.0" ]; then
  echo "Downloading syslinux..."
  curl -sL -o syslinux-6.03.tar.xz \
    https://mirrors.edge.kernel.org/pub/linux/utils/boot/syslinux/syslinux-6.03.tar.xz
  tar -xJf syslinux-6.03.tar.xz
  cp "$(find syslinux-*/bios/core -name 'pxelinux.0' | head -1)" "${tftp_root}/"
  ldlinux=$(find syslinux*/bios -name 'ldlinux.c32' | head -1)
  libutil=$(find syslinux*/bios -name 'libutil.c32' | head -1)
  [ -n "${ldlinux}" ] && cp "${ldlinux}" "${tftp_root}/"
  [ -n "${libutil}" ] && cp "${libutil}" "${tftp_root}/"
  echo "PXELINUX copied."
else
  echo "pxelinux.0 already exists, skipping syslinux download."
fi

# Fetch kernel command line from netboot.ipxe
echo "Fetching kernel params from netboot.ipxe..."
curl -sL -o /tmp/netboot.ipxe "${base_url}/netboot-x86_64-linux.ipxe"
kernel_params=$(grep -oP 'init=\S+ .*' /tmp/netboot.ipxe | head -1 | sed 's/\${cmdline}//' | xargs)
echo "Kernel params: ${kernel_params}"

if [ ! -f "${tftp_root}/pxelinux.cfg/default" ]; then
  tee "${tftp_root}/pxelinux.cfg/default" << PXECFG
DEFAULT nixos
PROMPT 0
TIMEOUT 50
LABEL nixos
  MENU LABEL NixOS ${nixos_version} Installer (x86_64)
  KERNEL bzImage
  APPEND ${kernel_params} initrd=initrd
PXECFG
  echo "PXE config created."
else
  echo "PXE config already exists."
fi

echo "=== Netboot setup complete ==="
echo "Files in ${tftp_root}:"
ls -la "${tftp_root}/"
