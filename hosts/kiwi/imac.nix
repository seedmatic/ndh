# kiwi's hardware: iMac 24" early 2008 (iMac8,1). One place for the machine's facts, read by its NixOS
# config (RAM -> ZFS ARC) and by the operator's emulator (`nix run .#qemu-host -- kiwi`, pkgs/qemu-host.d/).
# Another Intel iMac of the fleet gets its own hosts/<name>/imac.nix: the emulator lists every one of them.
{
  model = "iMac8,1";
  cores = 2;
  memMiB = 2048;
  # The emulator's stand-ins for what qemu does not model.
  qemu = {
    machine = "q35"; # ICH9 (AHCI, HDA): closest to the iMac's ICH8
    cpu = "Penryn,vendor=GenuineIntel,+sse4.1,+sse4.2,+ssse3"; # Core 2 Duo (Penryn)
    nic = "e1000-82545em"; # the Marvell Yukon 88E8058 (sky2) is not in qemu
    appleSmc = true;
    diskGiB = 16;
    # QEMU has no Radeon HD 2600: standard VGA provides the EFI framebuffer in stage 1,
    # then bochs DRM/modesetting for the installed desktop. The mode is the 24" panel's.
    display = {
      device = "VGA";
      xres = 1920;
      yres = 1200;
    };
  };
}
