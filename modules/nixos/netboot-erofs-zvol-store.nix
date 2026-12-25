# Rescue netboot whose /nix/store comes from the installed writable upper and EROFS
# zvols of the `tank` pool, instead of the squashfs netboot.nix appends
# to the initrd. Only valid on a machine whose pool exists (netinstall-image.nix
# writes the canonical netinstall-store-layers.nix stack into zvols); the installer
# netboot instead stays in its tool-equipped initrd until installation completes.
#
# Boot the installed profile with temporary uppers: a rescue boot must not write to the pool.
{
  config,
  lib,
  pkgs,
  utils,
  ndhStoreApi,
  netrescueEspLabel,
  ...
}:
let
  storeLayers = import ./netinstall-store-layers.nix;
  poolName = "tank";
  diskLayout = import ./netinstall-disko.nix {
    inherit lib poolName;
    espLabel = netrescueEspLabel;
  };
  poolDevice = "/dev/disk/by-partlabel/${diskLayout.disko.devices.disk.main.content.partitions.zfs.label}";
  poolDeviceUnit = "${utils.escapeSystemdPath poolDevice}.device";

  rescueRoot = "/run/ndh-netrescue";
  installedStoreMountPoint = "/nix/.ro-store.installed";
  installedUpper = "${rescueRoot}/lower-nix${lib.removePrefix "/nix" storeLayers.rwMountPoint}/upper";
  lowerdirs = [
    installedStoreMountPoint
  ]
  ++ lib.reverseList (map (layer: layer.roMountPoint) storeLayers.layers);
  datasets = [
    "root"
    "nix"
    "home"
  ];
  scratchUnit = "${utils.escapeSystemdPath "${rescueRoot}/rw"}.mount";
  rescueOverlay = dataset: {
    device = "overlay";
    fsType = "overlay";
    # These paths belong to the initrd's /run, subsequently propagated into /sysroot/run.
    options = [
      "lowerdir=${rescueRoot}/lower-${dataset}"
      "upperdir=${rescueRoot}/rw/${dataset}/upper"
      "workdir=${rescueRoot}/rw/${dataset}/work"
    ];
    neededForBoot = true;
  };
  findInstalledSystem = ndhStoreApi.installScript {
    name = "netrescue-find-system";
    source = ./netrescue.d/find-system.sh;
    mode = "0555";
  };
  materializeKernel = ndhStoreApi.installScript {
    name = "netrescue-materialize-kernel";
    source = ./netrescue.d/materialize-kernel.sh;
    mode = "0555";
  };
  rescueKernel = ndhStoreApi.runCommand "netrescue-kernel" { } ''
    bash ${materializeKernel} \
      ${config.system.modulesTree} \
      ${config.boot.kernelPackages.kernel.modDirVersion} \
      ${config.system.build.kernel}/${config.system.boot.loader.kernelFile} \
      "$out"
  '';
  prepareKernel = ndhStoreApi.installScript {
    name = "netrescue-prepare-kernel";
    source = ./netrescue.d/prepare-kernel.sh;
    mode = "0555";
  };
in
{
  boot.initrd.supportedFilesystems = {
    erofs = true;
    zfs = true;
  };
  # Keep inherited hardware drivers: discovering zvols requires the disk controller.
  boot.initrd.availableKernelModules = lib.mkAfter [
    "erofs"
    "overlay"
    "zfs"
  ];
  boot.initrd.kernelModules = lib.mkAfter [
    "erofs"
    "overlay"
    "zfs"
  ];
  system.build.netrescueKernel = rescueKernel;
  boot.initrd.systemd.storePaths = [
    findInstalledSystem
    prepareKernel
    rescueKernel
  ];

  # Import first; the read-only datasets and labeled EROFS zvols are mounted separately.
  boot.initrd.systemd.services.netboot-zpool-import = {
    description = "Import ${poolName} for the EROFS store zvols";
    wantedBy = [ "initrd.target" ];
    # Wait on the physical partition, not on zvols created by this import.
    requires = [ poolDeviceUnit ];
    wants = [ "systemd-udev-settle.service" ];
    after = [
      "systemd-modules-load.service"
      "systemd-udev-settle.service"
      poolDeviceUnit
    ];
    unitConfig = {
      DefaultDependencies = false;
      # The lower mounts require this service even while initrd cleanup isolates switch-root.
      IgnoreOnIsolate = true;
    };
    serviceConfig = {
      Type = "oneshot";
      RemainAfterExit = true;
    };
    script = ''
      zpool import -N -f -o readonly=on ${poolName}
    '';
  };

  boot.initrd.systemd.mounts =
    map (dataset: {
      what = "${poolName}/${dataset}";
      where = "${rescueRoot}/lower-${dataset}";
      type = "zfs";
      options = "ro";
      requires = [ "netboot-zpool-import.service" ];
      after = [ "netboot-zpool-import.service" ];
      requiredBy = [ "sysroot.mount" ];
      before = [ "sysroot.mount" ];
      unitConfig = {
        DefaultDependencies = false;
        IgnoreOnIsolate = true;
      };
    }) datasets
    ++ [
      {
        what = installedUpper;
        where = "/sysroot${installedStoreMountPoint}";
        type = "none";
        options = "bind,ro";
        requires = [
          "${utils.escapeSystemdPath "${rescueRoot}/lower-nix"}.mount"
          "sysroot-nix.mount"
        ];
        after = [
          "${utils.escapeSystemdPath "${rescueRoot}/lower-nix"}.mount"
          "sysroot-nix.mount"
        ];
        requiredBy = [ "sysroot-nix-store.mount" ];
        before = [ "sysroot-nix-store.mount" ];
        unitConfig = {
          DefaultDependencies = false;
          IgnoreOnIsolate = true;
        };
      }
      {
        what = "tmpfs";
        where = "${rescueRoot}/rw";
        type = "tmpfs";
        options = "mode=0700";
        requiredBy = [ "sysroot.mount" ];
        before = [ "sysroot.mount" ];
        unitConfig = {
          DefaultDependencies = false;
          IgnoreOnIsolate = true;
        };
      }
    ];

  boot.initrd.systemd.services.netboot-root-overlays = {
    description = "Prepare temporary uppers for the installed rescue system";
    requires = [ scratchUnit ];
    after = [ scratchUnit ];
    requiredBy = [ "sysroot.mount" ];
    before = [ "sysroot.mount" ];
    unitConfig.DefaultDependencies = false;
    serviceConfig.Type = "oneshot";
    script = lib.concatMapStringsSep "\n" (dataset: ''
      mkdir -p ${rescueRoot}/rw/${dataset}/upper ${rescueRoot}/rw/${dataset}/work
    '') datasets;
  };

  boot.initrd.systemd.services.initrd-find-nixos-closure = {
    unitConfig.RequiresMountsFor = lib.mkForce [
      "/sysroot/nix/store"
      "/sysroot/nix/var/nix/profiles"
    ];
    path = [
      config.boot.initrd.systemd.package.util-linux
      config.system.nixos-init.package
      pkgs.coreutils
    ];
    script = lib.mkForce ''
      source ${findInstalledSystem}
    '';
  };

  boot.initrd.systemd.services.netboot-rescue-kernel = {
    description = "Retain the rescue kernel and modules for the installed userspace";
    requires = [ "initrd-nixos-activation.service" ];
    after = [ "initrd-nixos-activation.service" ];
    requiredBy = [ "initrd-switch-root.service" ];
    before = [ "initrd-switch-root.service" ];
    unitConfig = {
      DefaultDependencies = false;
      RequiresMountsFor = [
        "/sysroot/run"
        "/sysroot/nix/store"
      ];
    };
    path = [ pkgs.coreutils ];
    serviceConfig.Type = "oneshot";
    script = ''
      source ${prepareKernel} ${rescueKernel}
    '';
  };

  # The whole attrset is forced: netboot.nix declares /nix/.ro-store (the squashfs) and an attribute
  # cannot be removed otherwise. Installed datasets are read-only lowers, not writable mounts.
  fileSystems = lib.mkForce (
    (lib.listToAttrs (
      map (layer: {
        name = layer.roMountPoint;
        value = {
          device = "/dev/disk/by-label/${layer.label}";
          fsType = "erofs";
          options = [ "ro" ];
          neededForBoot = true;
        };
      }) storeLayers.layers
    ))
    // {
      "/" = rescueOverlay "root";
      "/nix" = rescueOverlay "nix";
      "/home" = rescueOverlay "home";
      "/boot" = {
        device = "/dev/disk/by-partlabel/${diskLayout.disko.devices.disk.main.content.partitions.ESP.label}";
        fsType = diskLayout.disko.devices.disk.main.content.partitions.ESP.content.format;
        options = diskLayout.disko.devices.disk.main.content.partitions.ESP.content.mountOptions ++ [
          "ro"
        ];
        neededForBoot = true;
      };
      ${storeLayers.rwMountPoint} = {
        fsType = "tmpfs";
        options = [ "mode=0755" ];
        neededForBoot = true;
      };
      ${storeLayers.storeMountPoint} = {
        overlay = {
          lowerdir = lowerdirs;
          upperdir = "${storeLayers.rwMountPoint}/store";
          workdir = "${storeLayers.rwMountPoint}/work";
        };
        neededForBoot = true;
      };
    }
  );

  # Same initrd as netboot.nix, minus the appended squashfs.
  system.build.netbootRamdisk = lib.mkForce (
    pkgs.makeInitrdNG {
      inherit (config.boot.initrd) compressor compressorArgs;
      prepend = [ "${config.system.build.initialRamdisk}/initrd" ];
      contents = [ ];
    }
  );
}
