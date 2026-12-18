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
    ../../modules/nixos/netconsole.nix
    ../../modules/nixos/senpi.nix
  ];

  config = {
    ndh.hostNixosBase.enable = true;

    # Netconsole: stream kernel log to the darwin peer (bioskop) over UDP.
    # virtio_net (the Tart/VZ NIC) is built into the kernel so the stream
    # starts with the very first kernel messages.
    ndh.netconsole = {
      enable = true;
      builtin = false;
      serverIp = ndh.context.catalog.netplan.lan.hosts.bioskop.ip;
      clientIp = ndh.context.catalog.netplan.lan.hosts.bioskop-nixos.ip;
      nicModules = [ "virtio_net" ];
      device = "eth0";
    };
    boot.kernelParams = [ "net.ifnames=0" ];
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

    # BrowserOS's MCP server answers loopback peers only, so each Mac's :9010 is reached through an ssh opened on
    # demand, by the split-DNS name `darwin.<host>`: nikopol on :9010 here, bioskop on :9020.
    ndh.mcpBrowserForward = {
      enable = true;
      host = "bioskop";
    };
    ndh.onDemandTunnel = {
      # browseros-bioskop is now provided by the system service
      # io-seedmatic-ndh-mcp-browser-forward (no user session required).
      browseros-nikopol = {
        host = "nikopol";
        port = 9010;
        listenPort = 9020;
      };
    };

    # omo (AI coding assistant) on NixOS
    home-manager.users.${config.profile.user.name}.imports = [
      ../../modules/home-manager/senpi-host.nix
      ./modules/home-manager/omo.nix
    ];
  };
}
