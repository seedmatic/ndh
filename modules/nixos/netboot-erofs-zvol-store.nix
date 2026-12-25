# Rescue netboot whose /nix/store comes from the EROFS layers already sitting in
# zvols of the installed `tank` pool, instead of the squashfs netboot.nix appends
# to the initrd. Only valid on a machine whose pool exists (netinstall-image.nix
# writes the canonical netinstall-store-layers.nix stack into zvols); the installer
# netboot instead stays in its tool-equipped initrd until installation completes.
#
# The upper stays netboot.nix's tmpfs: a rescue boot must not write to the pool.
{
  config,
  lib,
  pkgs,
  utils,
  ...
}:
let
  storeLayers = import ./netinstall-store-layers.nix;
  poolName = "tank";
  diskLayout = import ./netinstall-disko.nix { inherit lib poolName; };
  poolDevice = "/dev/disk/by-partlabel/${diskLayout.disko.devices.disk.main.content.partitions.zfs.label}";
  poolDeviceUnit = "${utils.escapeSystemdPath poolDevice}.device";

  lowerdirs = lib.reverseList (map (layer: layer.roMountPoint) storeLayers.layers);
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

  # Import the pool without mounting datasets: only the zvol device nodes are needed, found by erofs label.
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
    unitConfig.DefaultDependencies = false;
    serviceConfig = {
      Type = "oneshot";
      RemainAfterExit = true;
    };
    script = ''
      zpool import -N -f -o readonly=on ${poolName}
    '';
  };

  # The whole attrset is forced: netboot.nix declares /nix/.ro-store (the squashfs) and an attribute
  # cannot be removed otherwise. Its tmpfs / and rw-store are restated here.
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
      "/" = {
        fsType = "tmpfs";
        options = [ "mode=0755" ];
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
