# Single source of truth for serial console configuration.
# Configures kernel console parameters for headless/serial access via screen/socat.
#
# QEMU/Tart VZ guests use virtio-serial (hvc0) as primary console with video (tty0)
# as fallback. The last console= parameter wins as /dev/console default.
#
# Import this module in any NixOS config that needs serial console access.
{ config, lib, ... }:
{
  imports = [ ./boot-kernel-params.nix ];

  # Serial console kernel parameters are now provided by the central
  # boot-kernel-params module (console = tty0+hvc0).
  ndh.boot.kernelParams.console = lib.mkDefault "tty0+hvc0";

  # Auto-login root on all gettys for emergency/bringup access
  services.getty.autologinUser = lib.mkDefault "root";

  # Ensure proper terminal environment for serial console
  # Set TERM to support line editing in bash/readline
  environment.variables = {
    TERM = lib.mkDefault "linux";
  };

  # Configure bash as interactive shell with emacs mode
  programs.bash.interactiveShellInit = lib.mkAfter ''
    # Enable emacs line editing mode for serial console
    set -o emacs

    # Ensure proper terminal settings
    stty sane 2>/dev/null || true
  '';
}
