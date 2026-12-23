{
  config,
  pkgs,
  lib,
  ndh,
  ...
}:
{
  imports = [
    ../../modules/nixos/mcp-browser-forward.nix
    ../../modules/nixos/host-nixos-base.nix
    ../../modules/nixos/netconsole-host.nix
    ../../modules/nixos/senpi.nix
  ];

  config = {
    ndh.hostNixosBase.enable = true;

    # Netconsole is configured by modules/nixos/netconsole-host.nix (derived from the catalog).
    # net.ifnames=0 is provided by the central boot-kernel-params module (default).
    # virtio_net is loaded as a module in initrd (see netconsole.nix).
    # (Builtin kernelPatches were removed to avoid kernel config validation
    # issues; the driver loads in initrd instead.)
    boot.initrd.kernelModules = [
      # virtio_net / netconsole are now built into the kernel.
    ];

    # Enable x86_64-linux emulation for building kiwi (iMac8,1, Intel Core 2 Duo)
    boot.binfmt.emulatedSystems = [ "x86_64-linux" ];

    # Cache signing (private deploy + trusted-public-keys + /etc/nix/*.pub)
    # is wired fleet-wide in modules/.common.d/nix-signing.nix — nothing
    # host-specific here.

    # BrowserOS MCP infra disabled: replaced by Cra, whose MCP server runs on a
    # local Unix socket (no network port to forward). Kept in place for now;
    # remove once Cra is validated.
    ndh.mcpBrowserForward.enable = false;
    ndh.onDemandTunnel = { };

    # omo (AI coding assistant) on NixOS
    home-manager.users.${config.profile.user.name}.imports = [
      ../../modules/home-manager/senpi-host.nix
      ./modules/home-manager/omo.nix
    ];
  };
}
