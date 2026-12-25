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
      system.stateVersion = "26.11";

      ndh.boot.kernelParams = {
        kiwiHardware = lib.mkDefault false;
        initrdDebug = true;
        earlyprintk = "efi,keep";
        earlycon = "efifb";
        keepBootcon = true;
        console = if config.imac.qemuDebug then "serial" else "tty0";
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
          forceImportAll = true;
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
            enable = true;
            ssh = {
              enable = true;
              port = 22;
              ignoreEmptyHostKeys = true;
              extraConfig = "HostKey /home/nxmatic/initrd-keys/ssh_host_ed25519_key";
              authorizedKeys = [
                "ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAIHxW179T5WREXm2egAfX42LsqBZ2WClItOhdZ/HQfJJ3 nxmatic@operator"
              ];
            };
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
      users.users.root.initialPassword = config.networking.hostName;
      # Debug: unlock root for rescue shell (sulogin) in emergency mode.
      # TODO: remove for production (use hashedPassword or SSH keys only).
      users.users.root.password = "kiwi";

      # The initrd policy does not apply to the stage-2 recovery console.
      systemd.services.emergency.environment.SYSTEMD_SULOGIN_FORCE = "1";
      systemd.services.rescue.environment.SYSTEMD_SULOGIN_FORCE = "1";

      # SOPS: kiwi decrypts with its own SSH host key (converted to age).
      # The host public key is a recipient in .sops.yaml for .secrets.
      sops = {
        defaultSopsFile = ../../.secrets;
        age.sshKeyPaths = [ "/etc/ssh/ssh_host_ed25519_key" ];
        secrets."wifi/zygonet-plus/password" = { };
        templates."nm-wifi-env" = {
          content = ''
            ZYGOPLUS_PSK=${config.sops.placeholder."wifi/zygonet-plus/password"}
          '';
          path = "/run/secrets/nm-wifi-env";
        };
      };

      # Network
      networking = {
        hostName = lib.mkDefault "imac";
        hostId = lib.mkDefault "00000001";
        networkmanager.enable = true;
        firewall.enable = false;
        networkmanager.dns = "systemd-resolved";

        # Declarative Wi-Fi profile for zygonet-Plus (WPA2).  The PSK is
        # injected at runtime via envsubst from the sops template above, so
        # it never lands in the Nix store.
        networkmanager.ensureProfiles = {
          profiles = {
            zygonet-Plus = {
              connection = {
                id = "zygonet-Plus";
                type = "wifi";
              };
              wifi = {
                mode = "infrastructure";
                ssid = "zygonet-Plus";
              };
              wifi-security = {
                auth-alg = "open";
                key-mgmt = "wpa-psk";
                psk = "$ZYGOPLUS_PSK";
              };
              ipv4 = {
                method = "auto";
              };
              ipv6 = {
                addr-gen-mode = "stable-privacy";
                method = "auto";
              };
            };
          };
          environmentFiles = [ "/run/secrets/nm-wifi-env" ];
        };
      };

      # Ensure the NetworkManager profile service runs after sops has
      # installed the secret template.
      systemd.services.NetworkManager-ensure-profiles = {
        after = [ "sops-install-secrets.service" ];
        requires = [ "sops-install-secrets.service" ];
      };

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
        ${pkgs.x11vnc}/bin/x11vnc -display :0 -rfbport 5900 -forever -shared -noxdamage -bg -passwd kiwi -o /tmp/x11vnc.log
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
        videoDrivers = [ "radeon" ];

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
        PermitRootLogin = "yes";
        PasswordAuthentication = true;
      };

      services.zfs.autoScrub.enable = true;

      systemd.services.fan-control = {
        description = "Set HDD fan to manual speed";
        wantedBy = [ "multi-user.target" ];
        after = [ "systemd-modules-load.service" ];
        serviceConfig = {
          Type = "oneshot";
          ExecStartPre = "/run/current-system/sw/bin/sleep 3";
          ExecStart = "/run/current-system/sw/bin/bash -c 'echo 1 > /sys/devices/platform/applesmc.768/fan2_manual && echo 2000 > /sys/devices/platform/applesmc.768/fan2_output'";
        };
      };

    };
}
