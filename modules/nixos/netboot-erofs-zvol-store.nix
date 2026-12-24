# Rescue netboot whose /nix/store comes from the EROFS layers already sitting in
# zvols of the installed `tank` pool, instead of the squashfs netboot.nix appends
# to the initrd. Only valid on a machine whose pool exists (kiwi-disk-image.nix
# dd's the layers of kiwi-erofs-layers.nix into the zvols); the installer
# netboot, which runs before any pool, keeps the stock squashfs.
#
# The upper stays netboot.nix's tmpfs: a rescue boot must not write to the pool.
{
  config,
  lib,
  pkgs,
  ...
}:
let
  storeLayers = import ./kiwi-erofs-layers.nix;
  poolName = "tank";

  # Zvol names follow hosts/kiwi/disko.nix, in the layer order of kiwi-erofs-layers.nix.
  zvolNames = [
    "nix-store-min"
    "nix-store-host"
  ];
  zvolDevice = name: "/dev/zvol/${poolName}/${name}";

  lowerdirs = lib.reverseList (map (layer: layer.roMountPoint) storeLayers.layers);
in
{
  assertions = [
    {
      assertion = builtins.length zvolNames == builtins.length storeLayers.layers;
      message = "netboot-erofs-zvol-store: one zvol per kiwi-erofs-layers layer";
    }
  ];

  boot.initrd.supportedFilesystems = {
    erofs = true;
    zfs = true;
  };
  boot.initrd.availableKernelModules = lib.mkForce [
    "erofs"
    "overlay"
  ];
  boot.initrd.kernelModules = lib.mkForce [
    "erofs"
    "overlay"
  ];

  # Import the pool without mounting datasets: only the zvol device nodes are needed.
  boot.initrd.systemd.services.netboot-zpool-import = {
    description = "Import ${poolName} for the EROFS store zvols";
    wantedBy = [ "initrd.target" ];
    # The zvol mounts wait on their device units, which appear once the import is done.
    after = [ "systemd-udev-settle.service" ];
    unitConfig.DefaultDependencies = false;
    serviceConfig = {
      Type = "oneshot";
      RemainAfterExit = true;
    };
    script = ''
      zpool import -N -f -o readonly=on ${poolName}
    '';
  };

  fileSystems =
    (lib.listToAttrs (
      lib.zipListsWith (layer: zvol: {
        name = layer.roMountPoint;
        value = lib.mkForce {
          device = zvolDevice zvol;
          fsType = "erofs";
          options = [ "ro" ];
          neededForBoot = true;
        };
      }) storeLayers.layers zvolNames
    ))
    // {
      # netboot.nix's overlay only knows the single squashfs lower.
      ${storeLayers.storeMountPoint} = lib.mkForce {
        overlay = {
          lowerdir = lowerdirs;
          upperdir = "/nix/.rw-store/store";
          workdir = "/nix/.rw-store/work";
        };
        neededForBoot = true;
      };
    };

  # Same initrd as netboot.nix, minus the appended squashfs.
  system.build.netbootRamdisk = lib.mkForce (
    pkgs.makeInitrdNG {
      inherit (config.boot.initrd) compressor compressorArgs;
      prepend = [ "${config.system.build.initialRamdisk}/initrd" ];
      contents = [ ];
    }
  );
}
