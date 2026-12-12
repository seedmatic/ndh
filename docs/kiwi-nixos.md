# Kiwi (iMac8,1) NixOS Installation Notes

## Hardware
- iMac8,1 (Intel Core 2 Duo, 2GB RAM)
- Internal disk: /dev/sda (931.5G)
- GPU: ATI Radeon HD 2400/2600
- 3 fans: ODD (fan1), HDD (fan2), CPU (fan3)
- Network: Marvell Yukon (sky2 driver), interface ens5, MAC 00:22:41:2d:98:66

## Boot Configuration
- EFI boot via systemd-boot (32-bit EFI on iMac8,1)
- Partition layout: sda1 (BIOS Boot EF02 1MB), sda2 (EFI EF00 512MB), sda3 (Root 8300 rest)
- Kernel params: tsc=unstable, console=tty1, netconsole=6666@192.168.1.10/ens5,6666@192.168.1.129/00:30:93:1d:0e:48, debug, nomodeset, systemd.mask=display-manager.service, plymouth.enable=0
- Bootloader: systemd-boot (not GRUB)
- Mode: console (no display manager, no modesetting)

## Netconsole
- Source: kiwi (192.168.1.10) on interface ens5
- Target: bioskop (192.168.1.129, MAC 00:30:93:1d:0e:48)
- Port: 6666 (UDP)
- Listen on bioskop: nc -u -l 6666
- Module: sky2 (Marvell Yukon) + netconsole in initrd

## External Disk (pfouh) GRUB Options
The NixOS installer ISO on pfouh has these GRUB submenus:
- Debug Console Output: adds debug to kernel params (loglevel=4 + debug)
- Serial console=ttyS0,115200n8: adds console=ttyS0,115200n8
- Disable display-manager: adds systemd.mask=display-manager.service plymouth.enable=0
- No modesetting: adds nomodeset
- Copy ISO Files to RAM: adds copytoram
- Rotate framebuffer: 90cw, 180, 90ccw
Default kernel params: loglevel=4 lsm=landlock,yama,bpf

## Fan Control
- SMC accessible via /sys/devices/platform/applesmc.768/
- fan1 (ODD): auto, ~700 RPM
- fan2 (HDD): manual mode, 2000 RPM (capteur TH0P casse, SMC met le fan au max par securite)
- fan3 (CPU): auto, ~1200 RPM
- Permanent fix via systemd service in configuration.nix (fan-control.service)
- Service uses ExecStartPre sleep 3 to wait for applesmc sysfs
- HDD temperature sensor (TH0P) defective (-128C)

## NixOS Configuration (final, on kiwi internal disk)
- hostname: kiwi
- initrd reduced: availableKernelModules = [ "sky2" ]
- initrd kernelModules = [ "netconsole" ]
- fan-control.service added (with 3s delay)
- systemd-boot bootloader
- openssh enabled
- firewall disabled
- netconsole enabled (UDP 6666 to bioskop)
- console mode: debug, nomodeset, display-manager masked, plymouth disabled
- hardware.enableRedistributableFirmware = true (for b43 WiFi)
- User nxmatic with initialPassword "kiwi"

## ndh Integration
- hosts/kiwi/ created with: default.nix, profile.nix, nixos.nix, hardware-configuration.nix, flake.nix
- hosts/bioskop/nixos.nix updated with boot.binfmt.emulatedSystems = [ "x86_64-linux" ]
- flake/outputs.nix updated to expose nixosConfigurations.kiwi
- Build from bioskop: nixos-rebuild build --flake .#kiwi
- Or remotely: nixos-rebuild switch --flake .#kiwi --target-host root@192.168.1.10

## Issues Encountered
- macfanctld package not available in nixpkgs 26.11
- GRUB installation failed (no BIOS Boot Partition initially)
- Switched to systemd-boot (EFI 32-bit)
- Display manager needs to be disabled for boot (old ATI GPU)
- Kernel decompression issues resolved by reducing initrd
- HDD temperature sensor (TH0P) defective (-128C) -> fan runs at max
- b43 WiFi firmware missing (install via hardware.enableRedistributableFirmware)
- fan-control service failed at boot (applesmc sysfs not ready) -> fixed with 3s delay
- nomodeset removal caused CPU lockup -> reverted to nomodeset
- nixos-rebuild on kiwi causes CPU lockup (Core 2 Duo, 2GB RAM) -> use live CD chroot or remote builder

## Network
- SSH: root@192.168.1.10 (after first boot)
- User: nixos (with sudo), nxmatic (password: kiwi)
- bioskop: 192.168.1.129 (en9, MAC 00:30:93:1d:0e:48)

## Related
- netboot-kiwi module: separate dnsmasq instance, port=0, BSDP for Apple
- pfouh: external disk (931.5G) used as installer USB, connected to bioskop for installation