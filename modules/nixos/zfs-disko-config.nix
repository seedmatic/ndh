{
  lib,
  hostProfile ? { },
  installRootMountPoint ? "/mnt/zfs-root",
  diskImageSize ? "100G",
  # Dedicated EFI-only boot disk — holds systemd-boot + kernel + initrd only.
  # All ZFS data lives on the tank disks, keeping them uniform and seedable.
  bootDiskImageSize ? "${toString (import ./zfs-partition-layout.nix).bootDiskSizeMiB}M",
  espStartMiB ? (import ./zfs-partition-layout.nix).espStartMiB,
  espSizeMiB ? (import ./zfs-partition-layout.nix).espSizeMiB,
  zfsStartMiB ? (
    (import ./zfs-partition-layout.nix).espStartMiB + (import ./zfs-partition-layout.nix).espSizeMiB + 1
  ),
  zfsPoolDiskMap ? null,
  # The cluster ZFS dataset layout (catalog.datasets) rke2lab's dataplan contributes — materialised
  # under the pool as the rke2lab/* subtree. Defaults empty so a catalog-less eval degrades safely.
  datasetLayout ? {
    entries = [ ];
  },
  disks ? {
    # boot: dedicated EFI boot disk (vda). ZFS data disks start at vdb.
    # This keeps all tank disks uniform — no dual boot+data role on tank1.
    boot = "/dev/vda";
    tank1 = "/dev/vdb";
    tank2 = "/dev/vdc";
    tank3 = "/dev/vdd";
    recover = "/dev/vde";
  },
  ...
}:
let
  partLayout = import ./zfs-partition-layout.nix;
  storeLayers = import ./erofs-store-layers.nix;
  zfsPoolDiskMapEffective =
    if zfsPoolDiskMap != null then zfsPoolDiskMap else import ./zfs-pool-disk-map.nix;
  zstdLevel = hostProfile.nixosZstdCompressionLevel or 1;
  zfsCompression = "zstd-${toString zstdLevel}";

  # Materialise rke2lab's dataplan (catalog.datasets.entries) into the disko dataset attrset — the
  # rke2lab/* subtree, replacing the former hand-listed rke2/* literal (single source: seed-master's
  # DataplanLayout). Each entry's `options` (e.g. mountpoint=legacy for the guest/CSI-owned leaves)
  # is a ZFS property map, NOT a disko mountpoint, so these never enter the host fstab.
  clusterDatasets = builtins.listToAttrs (
    map (e: {
      name = e.path;
      value = {
        type = e.type;
      }
      // lib.optionalAttrs ((e.options or { }) != { }) { options = e.options; };
    }) (datasetLayout.entries or [ ])
  );
  espEndMiB = espStartMiB + espSizeMiB;
  # GPT type code BF01 shorthand expanded to canonical Solaris/ZFS GUID.
  zfsPartitionType = partLayout.zfsPartitionTypeGuid;

  mkEspPartition =
    {
      label,
      mountpoint ? null,
    }:
    {
      start = "${toString espStartMiB}MiB";
      end = "${toString espEndMiB}MiB";
      inherit label;
      type = "EF00";
      content = {
        type = "filesystem";
        format = "vfat";
      }
      // lib.optionalAttrs (mountpoint != null) {
        inherit mountpoint;
      };
    };

  # Dedicated EFI-only boot disk. Holds systemd-boot + kernel + initrd.
  # No ZFS partition — all data lives on the uniform tank disks.
  mkBootDisk =
    { device }:
    {
      type = "disk";
      inherit device;
      imageSize = bootDiskImageSize;
      content = {
        type = "gpt";
        partitions = {
          esp = mkEspPartition {
            label = "esp-boot";
            mountpoint = "/boot";
          };
        };
      };
    };

  mkPoolDisk =
    {
      name,
      device,
      espLabel,
      pool,
      espMountpoint ? null,
    }:
    {
      type = "disk";
      inherit device;
      imageSize = diskImageSize;
      content = {
        type = "gpt";
        partitions = {
          esp = mkEspPartition {
            label = espLabel;
            mountpoint = espMountpoint;
          };
          zfs = {
            start = "${toString zfsStartMiB}MiB";
            end = "-1MiB";
            label = name;
            type = zfsPartitionType;
            content = {
              type = "zfs";
              inherit pool;
            };
          };
        };
      };
    };

  zfsPoolDisks = lib.listToAttrs (
    map (spec: {
      name = spec.disk;
      value = mkPoolDisk {
        name = spec.disk;
        espLabel = "esp-${spec.disk}";
        device = disks.${spec.disk};
        pool = spec.pool;
      };
    }) zfsPoolDiskMapEffective
  );

  config = {
    enableConfig = false;
    devices = {
      disk =
        zfsPoolDisks
        # Include dedicated boot disk only when provided in disks attrset.
        // lib.optionalAttrs (disks ? boot) {
          boot = mkBootDisk { device = disks.boot; };
        };

      zpool = {
        tank = {
          type = "zpool";
          mode = "raidz1";
          rootFsOptions = {
            acltype = "posixacl";
            atime = "off";
            compression = zfsCompression;
            xattr = "sa";
          };
          options = {
            ashift = "12";
            # Automatically expand pool when vdev partitions grow (e.g. after
            # Tart resizes disk images + systemd-repart grows the partition).
            autoexpand = "on";
          };
          # The rke2lab/* cluster subtree is materialised from the dataplan (clusterDatasets, above);
          # the nerd/* host trees stay hand-declared here. `//` merges the two.
          datasets = clusterDatasets // {
            "nerd" = {
              type = "zfs_fs";
            };
            "nerd/root" = {
              type = "zfs_fs";
              mountpoint = "/";
              options = {
                "nixos:mount-overlay" = "false";
              };
            };
            "nerd/nix" = {
              type = "zfs_fs";
              mountpoint = "/nix";
              options = {
                # The store payload lives on the EROFS lower layers, not on ZFS;
                # this dataset only carries the overlay upper + work dirs and the
                # /nix directory tree.  Caching data blocks here only feeds
                # arc_prune, so keep metadata only.  Compression stays at the
                # pool default (zstd): store content is largely compressible
                # (binaries, debug info) and zfs_compressed_arc_enabled caches
                # compressed blocks, which reduces ARC memory pressure.
                primarycache = "metadata";
                "nixos:mount-overlay" = "true";
              };
            };
            # Writable upper of /nix/store.  The bulk of the store is the stack
            # of read-only EROFS layers, each on its own disk (see
            # erofs-store-layers.nix), packed on the host instead of being
            # unpacked file-by-file in the nested guest; only what is written
            # after bringup lands here.
            "${storeLayers.rwDataset}" = {
              type = "zfs_fs";
              mountpoint = storeLayers.rwMountPoint;
              options = {
                # Store files are typically small (<64K) and write-once, so 16K
                # cuts write amplification vs the 128K default.  Unlike the
                # former install-time-only store dataset, this one is read back
                # The EROFS lower layers hold the immutable store; only paths
                # added after bringup land here, and they are rarely re-read.
                # primarycache=metadata avoids feeding arc_prune with data blocks
                # that the host macOS page cache already covers, while keeping
                # directory metadata hot.  Compression stays at the pool default
                # (zstd) for space efficiency; compressed ARC reduces memory.
                # sync inherits from the pool (see above).
                recordsize = "16K";
                primarycache = "metadata";
                "nixos:mount-overlay" = "false";
              };
            };
            "nerd/nix/var" = {
              type = "zfs_fs";
              mountpoint = "/nix/var";
              options = {
                "nixos:mount-overlay" = "false";
              };
            };
            "nerd/nix/var/nix" = {
              type = "zfs_fs";
              mountpoint = "/nix/var/nix";
              options = {
                "nixos:mount-overlay" = "false";
              };
            };
            "nerd/nix/var/nix/db" = {
              type = "zfs_fs";
              mountpoint = "/nix/var/nix/db";
              options = {
                # Nix database: SQLite with frequent small random writes.
                # 8K recordsize matches SQLite page size (default 4K-8K).
                # sync=standard: database integrity is critical, keep ZIL enabled.
                # logbias=latency: prioritize consistency over throughput.
                # primarycache=metadata: SQLite has its own cache (PRAGMA cache_size);
                # caching data blocks in ARC only duplicates that cache and churns
                # arc_prune under build load.  Metadata (inodes/dir blocks) is
                # enough for Nix path lookups.  See zfs-tuning.md.
                recordsize = "8K";
                sync = "standard";
                logbias = "latency";
                primarycache = "metadata";
                "nixos:mount-overlay" = "false";
              };
            };
            "nerd/nix/var/nix/profiles" = {
              type = "zfs_fs";
              mountpoint = "/nix/var/nix/profiles";
              options = {
                # Profiles: mostly symlinks and small metadata operations.
                # Inherit pool defaults; keep it simple.
                "nixos:mount-overlay" = "false";
              };
            };
            "nerd/nix/var/nix/gcroots" = {
              type = "zfs_fs";
              mountpoint = "/nix/var/nix/gcroots";
              options = {
                # GC roots: thousands of symlinks, metadata-heavy workload.
                # Smaller recordsize reduces overhead for tiny symlink targets.
                recordsize = "8K";
                "nixos:mount-overlay" = "false";
              };
            };
            "nerd/nix/builds" = {
              type = "zfs_fs";
              mountpoint = "/nix/var/nix/builds";
              options = {
                # Build dirs hold large sparse raw QEMU disk images (3-4G per vdev).
                # 1M recordsize aligns with QEMU virtio-blk sequential write patterns.
                # compression=off: guest ZFS already compresses; double-zstd is pure waste.
                # sync=disabled: build dirs are ephemeral — losing them on crash is fine.
                # primarycache=none: these files are never re-read; keep ARC free.
                recordsize = "1M";
                compression = "off";
                sync = "disabled";
                primarycache = "none";
                "nixos:mount-overlay" = "false";
              };
            };
            # Source of Incus's `default` storage pool (incus.nix); Incus takes it empty and
            # lays its own children under it, which inherit the cache policy.
            # primarycache=metadata: the VM disks are opened by Tart with caching=cached, so
            # macOS already caches these blocks; caching their data in the ARC too only
            # pins guest memory that the host never gets back.
            "nerd/incus" = {
              type = "zfs_fs";
              options = {
                primarycache = "metadata";
              };
            };
            "nerd/var" = {
              type = "zfs_fs";
            };
            "nerd/var/cache" = {
              type = "zfs_fs";
              mountpoint = "/var/cache";
              options = {
                "nixos:mount-overlay" = "false";
              };
            };
            "nerd/var/log" = {
              type = "zfs_fs";
              mountpoint = "/var/log";
              options = {
                "nixos:mount-overlay" = "true";
              };
            };
            "nerd/var/lib" = {
              type = "zfs_fs";
            };
            "nerd/var/lib/buildkit" = {
              type = "zfs_fs";
              mountpoint = "/var/lib/buildkit";
              options = {
                "nixos:mount-overlay" = "false";
              };
            };
            "nerd/var/lib/containerd" = {
              type = "zfs_fs";
              mountpoint = "/var/lib/containerd";
              options = {
                "nixos:mount-overlay" = "false";
              };
            };
            # "nerd/var/lib/docker" = {
            #   type = "zfs_fs";
            #   mountpoint = "/var/lib/docker";
            #   options = { "nixos:mount-overlay" = "false"; };
            # };
            "nerd/var/lib/incus" = {
              type = "zfs_fs";
              mountpoint = "/var/lib/incus";
              options = {
                "nixos:mount-overlay" = "true";
              };
            };
            "nerd/var/lib/lxc" = {
              type = "zfs_fs";
              mountpoint = "/var/lib/lxc";
              options = {
                "nixos:mount-overlay" = "false";
              };
            };
            "nerd/var/lib/nixos-containers" = {
              type = "zfs_fs";
              mountpoint = "/var/lib/nixos-containers";
              options = {
                "nixos:mount-overlay" = "true";
              };
            };
            "nerd/var/lib/nix-snapshotter" = {
              type = "zfs_fs";
              mountpoint = "/var/lib/nix-snapshotter";
              options = {
                "nixos:mount-overlay" = "false";
              };
            };
            "nerd/var/tmp" = {
              type = "zfs_fs";
              mountpoint = "/var/tmp";
              options = {
                "nixos:mount-overlay" = "false";
              };
            };
            "nerd/persist" = {
              type = "zfs_fs";
              mountpoint = "/persist";
              options = {
                "nixos:mount-overlay" = "false";
              };
            };
            "nerd/srv" = {
              type = "zfs_fs";
              mountpoint = "/srv";
              options = {
                "nixos:mount-overlay" = "false";
              };
            };
          };
        };
        recover = {
          type = "zpool";
          mode = "";
          rootFsOptions = {
            acltype = "posixacl";
            atime = "off";
            compression = zfsCompression;
            xattr = "sa";
          };
          options = {
            ashift = "12";
            autoexpand = "on";
          };
          datasets = {
            "recover" = {
              type = "zfs_fs";
            };
          };
        };
      };
    };
  };

  addDatasetOptions =
    dataset:
    let
      # canmount=noauto keeps `zfs mount -a` from mounting host datasets
      # inside privileged guests that share /dev/zfs (e.g. incus containers
      # whose zfs-mount.service would otherwise shadow incus bind-mounts at
      # /srv/host/*). The host itself uses explicit `mount -t zfs -o zfsutil`
      # via fileSystems entries, which ignores canmount — so the host keeps
      # mounting normally. canmount is non-inheritable in ZFS, so it must be
      # set per-dataset; this helper applies it uniformly.
      opts = (dataset.options or { }) // {
        "com.sun:auto-snapshot" = "false";
        canmount = "noauto";
      };
      dsWithOpts = dataset // {
        options = opts;
      };
    in
    dsWithOpts;

  addPostMountHook =
    dataset:
    let
      hasExplicitMountpoint = dataset ? mountpoint && dataset.mountpoint != null;
      overlayEnabled =
        (dataset.options or { }) ? "nixos:mount-overlay"
        && (dataset.options."nixos:mount-overlay" == "true");
      dsWithOpts = addDatasetOptions dataset;
    in
    if overlayEnabled then
      dsWithOpts
      // {
        postMountHook = ''
          mkdir -p "${installRootMountPoint}${dataset.mountpoint}/workdir"
          mkdir -p "${installRootMountPoint}${dataset.mountpoint}/upper"
        '';
      }
    else
      dsWithOpts;

  datasetsWithHooks =
    datasets:
    lib.mapAttrs (
      _: ds:
      let
        ds' = if ds ? datasets then ds // { datasets = datasetsWithHooks ds.datasets; } else ds;
      in
      addPostMountHook ds'
    ) datasets;

  zpoolWithDatasetHooks = lib.mapAttrs (
    poolName: pool:
    pool
    // {
      datasets = datasetsWithHooks (pool.datasets or { });
    }
  ) config.devices.zpool;

  configWithDatasetsHooks =
    config:
    config
    // {
      devices = config.devices // {
        zpool = zpoolWithDatasetHooks;
      };
    };
in
(configWithDatasetsHooks config)
