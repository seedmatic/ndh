# kumquat's hardware: iMac 27" late 2012 (iMac13,2). One place for the machine's facts, read by its
# NixOS config (RAM -> ZFS ARC). Intel Ivy Bridge (Core i5/i7), Nvidia GeForce GTX 660M.
{
  model = "iMac13,2";
  cores = 4;
  memMiB = 24576;
  # The emulator's stand-ins for what qemu does not model. Not used for the disk image build, but kept
  # for consistency with hosts/kiwi/imac.nix so qemu-host can emulate this machine if needed.
  qemu = {
    machine = "q35";
    cpu = "IvyBridge";
    nic = "e1000-82545em";
    appleSmc = true;
    diskGiB = 16;
    display = {
      device = "VGA";
      xres = 2560;
      yres = 1440;
    };
  };
}
