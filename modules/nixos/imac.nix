{
  config,
  pkgs,
  lib,
  ...
}:

{
  options.imac.poolName = lib.mkOption {
    type = lib.types.str;
    default = "tank";
    description = "ZFS pool name for this host";
  };

  options.imac.espLabel = lib.mkOption {
    type = lib.types.str;
    default = "${config.networking.hostName}-ESP";
    description = "FAT label of the ESP partition for this host";
  };

  # Debug aid for running kiwi in qemu: keep the EFI framebuffer console alive
  # and mirror the kernel log to a (qemu-provided) serial port.  Off by default
  # so real hardware (iMac8,1, no serial port) keeps `console=tty0` only.
  options.imac.qemuDebug = lib.mkOption {
    type = lib.types.bool;
    default = false;
    description = "Enable qemu-friendly console (serial + keep earlyprintk)";
  };
  options.imac.memMiB = lib.mkOption {
    type = lib.types.ints.positive;
    default = 2048;
    description = "Installed RAM used to size the ZFS ARC.";
  };

  imports = [
    ./imac-hardware.nix
    ./sudo.nix
    ./netconsole.nix
    ./boot-kernel-params.nix
    ./netinstall-erofs-store-mount.nix
    ./initrd-emergency.nix
    ./initrd-ephemeral-ssh.nix
  ]
  ++ map (option: lib.mkRenamedOptionModule [ "kiwi" option ] [ "imac" option ]) [
    "poolName"
    "espLabel"
    "qemuDebug"
  ];

  config =
    let
      poolName = config.imac.poolName;
      espLabel = config.imac.espLabel;
    in
    {
      fileSystems."/" = {
        device = poolName + "/root";
        fsType = "zfs";
      };

      fileSystems."/home" = {
        device = poolName + "/home";
        fsType = "zfs";
      };

      fileSystems."/nix" = {
        device = poolName + "/nix";
        fsType = "zfs";
      };

      fileSystems."/boot" = {
        device = "/dev/disk/by-partlabel/" + espLabel;
        fsType = "vfat";
        options = [
          "fmask=0077"
          "dmask=0077"
        ];
      };

      system.stateVersion = "26.11";

      ndh.boot.kernelParams = {
        kiwiHardware = lib.mkDefault false;
        initrdDebug = lib.mkDefault true;
        earlyprintk = lib.mkDefault "efi,keep";
        earlycon = lib.mkDefault "efifb";
        keepBootcon = lib.mkDefault true;
        console = lib.mkDefault (if config.imac.qemuDebug then "serial" else "tty0");
        # ARC sized by zfs.d/arc.nix for the iMac's RAM (imac.nix), without the
        # 1 GiB lower bound meant for VMs (it would give ZFS half of the RAM).
        extra =
          let
            arc = import ../../modules/nixos/zfs.d/arc.nix { inherit lib; };
          in
          arc.kernelParams (
            arc.sizedParams {
              memMiB = config.imac.memMiB;
              clampLow = false;
            }
          );
      };

      boot = {

        # Kernel LTS (évite le bug ext4 GPF)
        kernelPackages = pkgs.linuxPackages_6_12;

        # Bootloader
        loader.systemd-boot.enable = true;
        loader.efi.canTouchEfiVariables = true;

        # Apple SMC: fan control and sensors (/sys/devices/platform/applesmc.768)
        kernelModules = [
          "applesmc"
          "coretemp"
        ];

        # Netconsole built into the kernel so the stage-1 log stream starts
        # with the very first kernel messages (before initrd module loading).
        # Netconsole and the NIC driver (sky2) are loaded as modules in initrd.
        # Builtin kernelPatches were removed: they triggered 'unused option:
        # NETCONSOLE_DYNAMIC' in the kernel config validation (nixpkgs bug
        # for kernel 6.12.121).

        # Console VGA uniquement (pas de port série sur l'iMac8,1).
        # efifb fournit un framebuffer précoce pour voir les messages kernel/initrd.
        # netconsole (ndh.netconsole, activé dans flake/outputs.nix) renvoie le journal noyau vers bioskop.

        # ZFS
        supportedFilesystems = [ "zfs" ];

        zfs = {
          forceImportRoot = true;
          # Only force-import all pools on the internal disk (pool "tank").
          # On the external bringup disk (pool "kiwi"), the internal disk is
          # also present and forceImportAll would import "tank" too, causing
          # the system to run on tank datasets instead of kiwi.
          forceImportAll = poolName == "tank";
          extraPools = [ ];
          devNodes = "/dev";
          requestEncryptionCredentials = false;
        };

        # Modules initrd
        initrd = {
          kernelModules = [
            "zfs"
            "ahci"
            # Drivers USB pour le boot via disque externe (rescue disk)
            "usb-storage"
            "uhci-hcd"
            "ehci-pci"
            "xhci-hcd"
            # efifb is built-in (CONFIG_FB_EFI=y), no module to load.
            # sky2 / virtio_net / netconsole are now built into the kernel.
          ];
          supportedFilesystems = [ "zfs" ];

          # Réseau dans l'initrd (pour SSH au stage1)
          network = {
            flushBeforeStage2 = true;
            ssh = {
              authorizedKeys = [
                "ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAIHxW179T5WREXm2egAfX42LsqBZ2WClItOhdZ/HQfJJ3 nxmatic@operator"
              ];
            };
          };
          systemd.network.networks."10-wired" = {
            matchConfig.Type = "ether";
            networkConfig.DHCP = "ipv4";
          };
        };

      };

      # Users
      users.users.nxmatic = {
        isNormalUser = true;
        extraGroups = [
          "wheel"
          "networkmanager"
          "bluetooth"
        ];
        initialPassword = config.networking.hostName;
        openssh.authorizedKeys.keys = [
          "ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAIHxW179T5WREXm2egAfX42LsqBZ2WClItOhdZ/HQfJJ3 nxmatic@operator"
          "ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAINw8R9ezt5knaj9xGwRgW+0KzTz9OWMvanDRPO0wFobh nxmatic@bioskop"
        ];
      };

      users.users.zab = {
        isNormalUser = true;
        extraGroups = [
          "wheel"
          "networkmanager"
          "bluetooth"
        ];
        initialPassword = config.networking.hostName;
      };

      users.users.root.openssh.authorizedKeys.keys = [
        "ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAIHxW179T5WREXm2egAfX42LsqBZ2WClItOhdZ/HQfJJ3 nxmatic@operator"
        "ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAIM4toLpOEFkjFTRTXMA8v6WuagNmdKly3jttU/zRjkp1 nix-store@mammoth-skate"
      ];
      # Debug: unlock root for rescue shell (sulogin) in emergency mode.
      # TODO: remove for production (use hashedPassword or SSH keys only).
      users.users.root.password = "kiwi";

      # The initrd policy does not apply to the stage-2 recovery console.
      systemd.services.emergency.environment.SYSTEMD_SULOGIN_FORCE = "1";
      systemd.services.rescue.environment.SYSTEMD_SULOGIN_FORCE = "1";

      # Network
      networking = {
        hostName = lib.mkDefault "imac";
        hostId = lib.mkDefault "00000001";
        networkmanager.enable = true;
        firewall.enable = false;
        networkmanager.dns = "systemd-resolved";
      };

      # Rename the wireless interface (Broadcom wl/b43) to wlan0 so that
      # net.ifnames=0 does not leave it as eth1.  Matches the names expected
      # by avahi.nix (allow-interfaces=eth0,wlan0) and the catalog.
      services.udev.extraRules = ''
        SUBSYSTEM=="net", ACTION=="add", DRIVERS=="wl", NAME="wlan0"
        SUBSYSTEM=="net", ACTION=="add", DRIVERS=="b43", NAME="wlan0"
      '';

      # DNS / mDNS
      services.resolved = {
        enable = true;
        settings.Resolve = {
          DNSSEC = "allow-downgrade";
          FallbackDNS = [
            "1.1.1.1"
            "8.8.8.8"
          ];
          MulticastDNS = "yes";
          LLMNR = "yes";
        };
      };

      # Enable Bluetooth management via Blueman
      services.blueman.enable = true;

      # Autostart the blueman applet in the XFCE session (the blueman module
      # only installs the package/dbus/systemd units; the tray applet must be
      # launched per-session).
      services.xserver.displayManager.sessionCommands = ''
        ${pkgs.blueman}/bin/blueman-applet &
        # Share the physical X display :0 over VNC (port 5900) for macOS Screen Sharing.
        ${pkgs.x11vnc}/bin/x11vnc -display :0 -rfbport 5900 -forever -shared -noxdamage -bg -passwd ${config.networking.hostName} -o /tmp/x11vnc.log
      '';

      # GUI : X11 + XFCE + Chrome
      services.displayManager.autoLogin = {
        enable = true;
        user = "zab";
      };

      services.xserver = {
        enable = true;
        displayManager.lightdm.enable = true;
        desktopManager.xfce.enable = true;
        videoDrivers = [
          "radeon"
          "modesetting"
        ];

        xkb = {
          layout = "fr";
          variant = "azerty";
        };

      };

      programs.chromium.enable = true;

      # Speech synthesis is on by default under any desktop (graphical-desktop.nix), for the screen
      # reader; kiwi runs none (services.orca), and the voices alone weigh 645 MiB.
      services.speechd.enable = false;

      # VNC server (x11vnc) sharing the existing X display :0, for macOS
      # Screen Sharing (VNC client) on port 5900.  x11vnc attaches to the
      # already-running XFCE session instead of spawning a new one.
      # (x11vnc is added to environment.systemPackages below.)

      # Polkit for privilege prompts in the XFCE session.
      security.polkit.enable = true;

      # Prevent the host from suspending while serving remote sessions.
      systemd.targets.sleep.enable = false;
      systemd.targets.suspend.enable = false;
      systemd.targets.hibernate.enable = false;
      systemd.targets.hybrid-sleep.enable = false;

      services.printing.enable = true;

      services.pipewire = {
        enable = true;
        alsa.enable = true;
        pulse.enable = true;
      };

      environment.systemPackages = with pkgs; [
        flox
        chromium
        bluez
        blueman
        x11vnc
      ];

      fonts.packages = with pkgs; [
        noto-fonts
        liberation_ttf
      ];

      services.openssh.enable = true;
      services.openssh.settings = {
        PermitRootLogin = lib.mkDefault "yes";
        PasswordAuthentication = lib.mkDefault true;
      };

      services.zfs.autoScrub.enable = true;

      systemd.services.fan-control = {
        description = "Set HDD fan to manual speed";
        wantedBy = [ "multi-user.target" ];
        after = [ "systemd-modules-load.service" ];
        unitConfig.ConditionPathExists = "/sys/devices/platform/applesmc.768/fan2_manual";
        serviceConfig = {
          Type = "oneshot";
          ExecStartPre = "/run/current-system/sw/bin/sleep 3";
          ExecStart = "/run/current-system/sw/bin/bash -c 'echo 1 > /sys/devices/platform/applesmc.768/fan2_manual && echo 2000 > /sys/devices/platform/applesmc.768/fan2_output'";
        };
      };

    };
}
