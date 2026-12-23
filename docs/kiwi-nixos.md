# Kiwi (iMac8,1) NixOS Installation Guide

## Hardware
- iMac8,1 (Intel Core 2 Duo E8235 @ 2.80GHz, 2GB RAM)
- Internal disk: /dev/sda (931.5G)
- GPU: ATI Radeon (radeon driver, KMS working)
- Network: Ethernet sky2 (ens5, MAC 00:22:41:2d:98:66), WiFi b43 (Broadcom 4321)
- 3 fans: ODD (fan1), HDD (fan2), CPU (fan3)
- Defective RAM: 2GB with bit flips (16KB bad at 0x7b160000)

## Prerequisites
- NixOS installer ISO on USB (pfouh) or netboot via bioskop
- bioskop (192.168.1.129) as build machine with binfmt x86_64-linux
- ndh repo cloned on bioskop

## Installation Procedure

### 1. Boot from installer

Boot kiwi from the NixOS installer USB (hold Option at boot, select "EFI Boot").

### 2. Partition the disk with disko

```bash
# From nixos.bioskop (build machine):
cd ~/ndh-develop

# Install on external disk (ex: /dev/sdb)
# ATTENTION: cela efface tout le disque !
sudo nix run github:nix-community/disko -- --mode disko hosts/kiwi/disko.nix --argstr disk /dev/sdb

# Or from live CD (ISO):
sudo nix run github:nix-community/disko -- --mode disko /path/to/disko.nix
```

### 3. Mount and install

```bash
# Mount datasets
sudo mount -t zfs tank/root /mnt
mkdir -p /mnt/{home,nix,boot}
sudo mount -t zfs tank/home /mnt/home
sudo mount -t zfs tank/nix /mnt/nix
sudo mount /dev/sdb1 /mnt/boot

# Install NixOS
sudo nixos-install --flake github:seedmatic/ndh/develop#kiwi --root /mnt
```

### 4. Or build on bioskop (recommended)

```bash
# On bioskop (SSH: nxmatic@172.16.8.1)
cd ~/ndh-develop
nix build .#nixosConfigurations.kiwi.config.system.build.toplevel

# Copy to kiwi (from bioskop)
nix copy --to ssh://root@192.168.1.10 /nix/store/<result-path>

# On kiwi (SSH: root@192.168.1.10)
nixos-rebuild switch --flake /tmp/ndh/hosts/kiwi#kiwi
```

### 4b. Disk-image bringup (recommended for external disk)

Une image disque ZFS bootable est produite par le module `modules/nixos/kiwi-disk-image.nix`.
Elle est exposée en `packages.aarch64-linux.*` (build sur bioskop, QEMU x86_64 TCG, cross-arch aarch64 → x86_64) et en `packages.x86_64-linux.*` (build natif sur un hôte/builder x86_64-linux, sans cross).

```bash
# Sur bioskop (SSH: nxmatic@172.16.8.1, cross aarch64 -> x86_64)
cd ~/ndh-develop
nix build .#packages.aarch64-linux.kiwi-external-disk-image
nix build .#packages.aarch64-linux.kiwi-internal-disk-image

# Sur un builder x86_64-linux (natif)
nix build .#packages.x86_64-linux.kiwi-external-disk-image
nix build .#packages.x86_64-linux.kiwi-internal-disk-image
# → /nix/store/...-kiwi-disk-image-detached/disk.raw (16 GiB sparse)
```

#### Écriture sur le disque externe (/dev/vdb)

```bash
# Sur nixos.bioskop (guest NixOS)
sudo dd if=/nix/store/...-kiwi-disk-image-detached/disk.raw \
  of=/dev/vdb bs=4M status=progress conv=fsync
```

**Important** : `conv=fsync` force le flush du cache d'écriture vers le disque avant
que `dd` ne termine. Sans ça, les derniers blocs peuvent être perdus si le disque
est débranché trop tôt.

#### Extension du pool ZFS (16 GiB → taille du disque)

L'image fait 16 GiB mais le disque externe fait 1 To. Le pool `kiwi` s'étend
automatiquement si `autoexpand=on` est activé (c'est le cas dans `hosts/kiwi/disko.nix`).
Sinon, manuellement :

```bash
# Sur kiwi (booté sur /dev/vdb)
sudo sgdisk -d 2 /dev/vdb
sudo sgdisk -n 2:0:0 -t 2:8300 /dev/vdb
sudo partprobe /dev/vdb
sudo zpool online -e external /dev/vdb2
```

#### Debug shell pendant le build

```bash
# Pendant le build, se connecter au shell du guest QEMU
sudo socat UNIX-CONNECT:/proc/$(pgrep --newest qemu)/cwd/shell.sock \
  -,raw,echo=0,escape=0x1d
```

#### Activer la pause après installation

Définir `NDH_BRINGUP_PAUSE=true` pour garder le guest ouvert après l'installation
et inspecter avant la finalisation.

### 5. Post-installation

```bash
# On kiwi
# Set root password
passwd root

# Verify boot
bootctl status

# Verify ZFS
zpool status
zfs list

# Verify network
ip link show
nmcli device status

# Verify Bluetooth
systemctl status bluetooth
bluetoothctl

# Pair Magic Keyboard/Trackpad
bluetoothctl
> scan on
> pair XX:XX:XX:XX:XX:XX
> trust XX:XX:XX:XX:XX:XX
> connect XX:XX:XX:XX:XX:XX
```

### 6. Update internal disk (pool `tank`, ESP `kiwi-ESP`)

After testing on external disk.  Use `#kiwi` here (pool `tank`); for the
external/bringup disk use `#kiwi-bringup` (pool `kiwi`, ESP `kiwi-ESP-ext`)
instead.

After testing on external disk:

```bash
# 1. Identify internal disk
lsblk
# → /dev/sda

# 2. Re-run disko on internal disk
sudo nix run github:nix-community/disko -- --mode disko hosts/kiwi/disko.nix --argstr disk /dev/sda

# 3. Mount and install
sudo mount -t zfs tank/root /mnt
sudo mount -t zfs tank/home /mnt/home
sudo mount -t zfs tank/nix /mnt/nix
sudo mount /dev/sda1 /mnt/boot
sudo nixos-install --flake github:seedmatic/ndh/develop#kiwi --root /mnt

# 4. Reboot on internal disk
```

## Configuration Summary

### Boot
- Kernel: linuxPackages_6_12 (LTS)
- Kernel params: `tsc=unstable console=tty0 earlyprintk=efi zfs.zfs_arc_max=536870912 zfs.zfs_arc_min=134217728 memmap=16K$0x7b160000 nokaslr rd.shell rd.systemd.debug_shell` (ARC sized from 2 GiB of RAM by `modules/nixos/zfs.d/arc.nix`)
- Bootloader: systemd-boot (32-bit EFI)
- initrd modules: sky2, zfs
- initrd network: SSH on port 22 (authorizedKeys: operator)
- Boot partition: /dev/disk/by-uuid/A410-A00B

### System
- Hostname: kiwi
- Host ID: 5470428c
- ZFS pool: tank (root, home, nix)
- ARC limit: 64MB (defective RAM)
- Bad RAM: 16KB blacklisted at 0x7b160000
- Fan control: HDD fan at 2000 RPM (TH0P sensor defective)

### Users
- nxmatic: password kiwi, SSH keys (operator + nix-store)
- zab: password kiwi, auto-login via lightdm
- root: SSH keys (operator + nix-store)

### Services
- XFCE + lightdm (auto-login zab)
- Chromium browser
- CUPS printing
- PipeWire audio
- systemd-resolved (DNS/mDNS/LLMNR)
- OpenSSH
- Blueman (Bluetooth GUI)
- Fan control (systemd service)

### Packages
- flox, chromium, bluez, blueman
- Fonts: noto-fonts, liberation_ttf

### Hardware
- GPU: ATI Radeon (radeon driver, KMS)
- Network: Ethernet sky2 (ens5), WiFi b43 (Broadcom 4321)
- Audio: Intel HDA
- Bluetooth: built-in Broadcom

## Troubleshooting

### Initrd hang
- Cause: `console.keyMap = "fr"` injects KEYMAP=fr into initrd vconsole.conf
- Fix: comment out `console.keyMap`, keep `services.xserver.xkb` for GUI

### Bad RAM
- memtest found 16 bad addresses at 0x7b160000-0x7b1629b0
- Blacklisted via `memmap=16K$0x7b160000`
- ARC limited to 64MB
- memtest=4 runs at boot to detect new bad spots

### Boot entries multiply
- NixOS regenerates entries on every rebuild
- Clean up: `nix-collect-garbage -d && nixos-rebuild boot`

### WiFi not working
- b43 firmware: `hardware.firmware = [ pkgs.b43Firmware_5_1_138 ]`
- Check: `dmesg | grep -i b43`

### Debug stage1
- `rd.shell` → shell on tty (Ctrl+Alt+F9 or automatic)
- `rd.systemd.debug_shell` → shell on tty9
- SSH initrd: `ssh root@192.168.1.10` (port 22)

## ndh Integration
- Committed in ndh develop branch (squashed commit)
- `nixosConfigurations.kiwi` exposed in flake outputs
- Build from bioskop: `nix build .#nixosConfigurations.kiwi.config.system.build.toplevel`
- Standalone flake: `hosts/kiwi/flake.nix`
- Disko config: `hosts/kiwi/disko.nix`