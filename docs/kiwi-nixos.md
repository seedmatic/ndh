# Kiwi (iMac8,1) hardware notes

Boot flows, EROFS store layout, installation and rescue procedures: see `netboot-bringup.adoc`.

## Hardware
- iMac8,1 (Intel Core 2 Duo E8235 @ 2.80GHz, 2GB RAM)
- Internal disk: /dev/sda (931.5G); external recovery disk /dev/sdb
- GPU: ATI Radeon RV630 (radeon driver, KMS), Apple UGA firmware without GOP
- Network: Ethernet sky2 (ens5, MAC 00:22:41:2d:98:66), WiFi b43 (Broadcom 4321)
- 3 fans: ODD (fan1), HDD (fan2), CPU (fan3); `applesmc` exposes them
- Defective RAM: 2GB with bit flips (16KB bad at 0x7b160000), reserved with `memmap=16K$0x7b160000`
