{
  config,
  lib,
  pkgs,
  ...
}:
{
  # systemd-binfmt checks /proc/sys/fs/binfmt_misc with an O_PATH open, which
  # does not trigger the automount: while only the autofs is in place it
  # silently skips every registration and still exits 0 ("Finished"). Its
  # upstream After= on the mount only orders a mount job already in the same
  # transaction, so a switch that adds boot.binfmt (or restarts the unit)
  # could leave the kernel with no x86_64-linux handler while nix.conf
  # advertises extra-platforms = x86_64-linux, and builds then die with
  # "Exec format error" (nixos.nikopol, 2026-12-22). Pull the real mount in.
  config.systemd.services.systemd-binfmt = lib.mkIf (config.boot.binfmt.registrations != { }) {
    requires = [ "proc-sys-fs-binfmt_misc.mount" ];
    after = [ "proc-sys-fs-binfmt_misc.mount" ];
  };

  # Re-register binfmt handlers on every switch: NixOS does not restart
  # systemd-binfmt when only binfmt.d files change, leaving x86_64-linux
  # builds failing with "Exec format error" after a rebuild until reboot.
  config.system.activationScripts.ndh-restart-binfmt =
    lib.mkIf (config.boot.binfmt.registrations != { })
      {
        text = ''
          systemctl try-restart systemd-binfmt.service || true
        '';
        deps = [ ];
      };
}
