# Rescue netboot whose /nix/store comes from the installed writable upper and EROFS
# zvols of the `tank` pool, instead of the squashfs netboot.nix appends
# to the initrd. Only valid on a machine whose pool exists (netinstall-image.nix
# writes the canonical netinstall-store-layers.nix stack into zvols); the installer
# netboot instead stays in its tool-equipped initrd until installation completes.
#
# Boot the installed profile with temporary uppers over snapshots; retain writable
# dataset mounts for explicit maintenance without changing the rescue's lowers.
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
  datasetMountRoot = "${rescueRoot}/datasets";
  snapshotPrefix = "ndh-netrescue-";
  esp = diskLayout.disko.devices.disk.main.content.partitions.ESP;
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
  repairPackage =
    (ndhStoreApi.installBinScript "netrescue-repair" (
      pkgs.replaceVars ./netrescue.d/repair.sh {
        inherit rescueRoot poolName snapshotPrefix;
        bash = lib.removePrefix "/" "${pkgs.bash}/bin/bash";
        runtimePath = lib.makeBinPath [
          pkgs.coreutils
          pkgs.util-linux
        ];
        targetRoot = "/mnt";
        bootIdFile = "/proc/sys/kernel/random/boot_id";
        resolveRuntime = "/run/systemd/resolve";
        inherit (storeLayers) rwMountPoint storeMountPoint;
        mountLayers = lib.concatMapStringsSep "\n" (layer: ''
          mkdir -p "$targetRoot${layer.roMountPoint}"
          mount -o bind,ro "${layer.roMountPoint}" "$targetRoot${layer.roMountPoint}"
        '') (lib.reverseList storeLayers.layers);
        lowerdir = lib.concatStringsSep ":" (
          map (layer: "$targetRoot${layer.roMountPoint}") (lib.reverseList storeLayers.layers)
        );
      }
    )).overrideAttrs
      (old: {
        meta = (old.meta or { }) // {
          mainProgram = "netrescue-repair";
        };
      });
  repairClosure = pkgs.closureInfo { rootPaths = [ repairPackage ]; };
  retainRepair = ndhStoreApi.installScript {
    name = "netrescue-retain-repair";
    source = ./netrescue.d/retain-repair.sh;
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
  system.build.netrescueRepair = repairPackage;
  system.build.netrescueRepairClosure = repairClosure;
  boot.initrd.systemd.storePaths = [
    findInstalledSystem
    prepareKernel
    rescueKernel
    repairPackage
    repairClosure
    retainRepair
  ];

  # Freeze mutable lowers before exposing the live datasets for maintenance.
  boot.initrd.systemd.services.netboot-zpool-import = {
    description = "Import ${poolName} and snapshot the installed rescue datasets";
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
      zpool import -N -f -o readonly=off ${poolName}
      bootId=$(< /proc/sys/kernel/random/boot_id)
      snapshot="${snapshotPrefix}''${bootId//-/}"
      zfs snapshot ${
        lib.concatMapStringsSep " " (dataset: ''"${poolName}/${dataset}@$snapshot"'') datasets
      }
      printf 'netrescue: diagnostic snapshot %s\n' "$snapshot"
    '';
  };

  boot.initrd.systemd.mounts =
    map (dataset: {
      what = "${poolName}/${dataset}@${snapshotPrefix}%b";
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
    ++ map (dataset: {
      what = "${poolName}/${dataset}";
      where = "${datasetMountRoot}/${dataset}";
      type = "zfs";
      options = "rw";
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
        what = "/dev/disk/by-partlabel/${esp.label}";
        where = "${datasetMountRoot}/boot";
        type = esp.content.format;
        options = lib.concatStringsSep "," (esp.content.mountOptions ++ [ "rw" ]);
        requiredBy = [ "sysroot-boot.mount" ];
        before = [ "sysroot-boot.mount" ];
        unitConfig = {
          DefaultDependencies = false;
          IgnoreOnIsolate = true;
        };
      }
      {
        # This bind must use the initrd's /run, not a source beneath /sysroot.
        what = "${datasetMountRoot}/boot";
        where = "/sysroot/boot";
        type = "none";
        options = "bind,ro";
        requires = [ "${utils.escapeSystemdPath "${datasetMountRoot}/boot"}.mount" ];
        after = [ "${utils.escapeSystemdPath "${datasetMountRoot}/boot"}.mount" ];
        requiredBy = [ "initrd-root-fs.target" ];
        before = [ "initrd-root-fs.target" ];
        unitConfig = {
          DefaultDependencies = false;
          IgnoreOnIsolate = true;
        };
      }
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
    description = "Retain the rescue kernel, modules and repair tool for the installed userspace";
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
      source ${retainRepair} ${repairClosure} ${repairPackage}
    '';
  };

  # The whole attrset is forced: netboot.nix declares /nix/.ro-store (the squashfs) and an attribute
  # cannot be removed otherwise. Diagnostic lowers are immutable dataset snapshots.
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
        device = "${datasetMountRoot}/boot";
        fsType = "none";
        options = [
          "bind"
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
