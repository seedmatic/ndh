# Runtime mount of the split /nix/store: an ordered stack of prebuilt read-only
# EROFS layers, each on its own disk, plus a writable ZFS-backed overlay upper.
#
# Two storage modes:
#   block (default, VMs): each layer is a separate block device found by label.
#   loop (kiwi): a single EROFS image stored as a file in the ZFS pool and
#     mounted via loopback, since kiwi has one physical disk.
{
  config,
  lib,
  pkgs,
  ...
}:
let
  storeLayers = import ./erofs-store-layers.nix;
  ndhPrefix = import ./systemd/ndh-prefix.nix { inherit lib; };

  lowerdirsBlock = lib.reverseList (map (layer: layer.roMountPoint) storeLayers.layers);
in
{
  options.ndh.erofsStore = {
    storageMode = lib.mkOption {
      type = lib.types.enum [
        "block"
        "loop"
      ];
      default = "block";
      description = "How EROFS layers are stored: block (separate disks) or loop (file in ZFS pool).";
    };
    loopImage = lib.mkOption {
      type = lib.types.str;
      default = "/nix/.store-layers/store.img";
      description = "Path (in the ZFS pool) to the single EROFS image when storageMode = loop.";
    };
  };

  config = lib.mkMerge [
    {
      boot.initrd.supportedFilesystems.erofs = true;
    }
    (lib.mkIf (config.ndh.erofsStore.storageMode == "block") {
      environment.etc."ndh/store-layers.json".text = builtins.toJSON {
        lowerdirs = lowerdirsBlock;
        requiredOptions = [ "index=on" ];
        upperRoot = storeLayers.rwMountPoint;
      };

      systemd.services.${ndhPrefix.mkNdhUnitName "layer-upstream-sigs"} = {
        description = "Copy cache.nixos.org's own signatures onto the EROFS layers' upstream paths";
        wantedBy = [ "multi-user.target" ];
        wants = [ "network-online.target" ];
        after = [
          "network-online.target"
          "nix-daemon.service"
        ];
        serviceConfig.Type = "oneshot";
        script = lib.escapeShellArgs (
          [
            (lib.getExe (
              pkgs.writeShellApplication {
                name = "upstream-sigs";
                runtimeInputs = [
                  config.nix.package
                  pkgs.coreutils
                  pkgs.findutils
                  pkgs.gawk
                ];
                text = builtins.readFile ./erofs-store-mount.d/upstream-sigs.sh;
              }
            ))
            "https://cache.nixos.org"
            "/var/lib/ndh/layer-upstream-sigs.stamp"
          ]
          ++ lowerdirsBlock
        );
      };

      fileSystems =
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
          ${storeLayers.storeMountPoint} = {
            overlay = {
              lowerdir = lowerdirsBlock;
              upperdir = "${storeLayers.rwMountPoint}/upper";
              workdir = "${storeLayers.rwMountPoint}/work";
            };
            neededForBoot = true;
          };
        };
    })
    (lib.mkIf (config.ndh.erofsStore.storageMode == "loop") {
      boot.initrd.kernelModules = lib.mkAfter [ "loop" ];

      fileSystems = {
        "/nix/.ro-store" = {
          device = config.ndh.erofsStore.loopImage;
          fsType = "erofs";
          options = [
            "loop"
            "ro"
          ];
          neededForBoot = true;
        };
        ${storeLayers.storeMountPoint} = {
          overlay = {
            lowerdir = [ "/nix/.ro-store" ];
            upperdir = "${storeLayers.rwMountPoint}/upper";
            workdir = "${storeLayers.rwMountPoint}/work";
          };
          neededForBoot = true;
        };
      };
    })
  ];
}
