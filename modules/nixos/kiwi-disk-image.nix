# Kiwi (iMac8,1, x86_64) bringup disk image.
#
# Produces a single raw disk image containing a bootable NixOS (kiwi) system on
# ZFS (single disk, systemd-boot, ESP + pool `tank`), built on an aarch64 host
# (bioskop) by running the install in a guest VM booted with qemu-system-x86_64
# under TCG.  The store is a two-layer EROFS stack (kiwi-erofs-layers.nix):
# the kiwi-netboot closure as base, the installed kiwi minus that base above
# it.  No fleet runtime, no cluster mode.
#
# Cross-arch: the guest runs natively as x86_64 (qemu-system-x86_64, TCG);
# the kernel/initrd come from the x86_64 package set, while qemu/virtiofsd and
# the disk-image plumbing come from the aarch64 host package set.
{
  lib,
  hostPkgs,
  guestPkgs,
  sopsNix,
  # Toplevel of the kiwi-netboot system: its closure is the base EROFS layer.
  netbootSystemPath,
  # Path to nix-bash-trampoline.sh, forwarded to the erofs packer.
  nixBashTrampoline,
  # ZFS pool + ESP label for the EXTERNAL bringup disk.
  # Distinct from the internal disk (pool "tank", ESP "kiwi-ESP") so the
  # external pool can be imported alongside / recreated later without a name
  # collision.
  poolName ? "kiwi",
  espLabel ? "kiwi-ESP-ext",
  # Extra NixOS modules appended to the guest system (e.g. netconsole,
  # cross-kernel override).  Defaults to none.
  extraModules ? [ ],
  # Disable sops secret installation during the build (the host key is not
  # available in the build VM); secrets are installed at first boot.
  disableSopsDuringBuild ? true,
  diskSizeMiB ? 16384,
  memSize ? 4096,
  vmCpuCores ? 4,
  name ? "kiwi-disk-image",
  hostLabel ? "kiwi",
  pauseAfterInstall ? false,
  shellBoot ? false,
}:
let
  # Guest system configuration for the external bringup disk.
  guestConfig = lib.nixosSystem {
    system = "x86_64-linux";
    pkgs = guestPkgs;
    modules = [
      sopsNix.nixosModules.sops
      ../../hosts/kiwi/nixos.nix
      ../../hosts/kiwi/hardware-configuration.nix
      {
        config.kiwi.poolName = poolName;
        config.kiwi.espLabel = espLabel;
      }
    ]
    ++ extraModules;
  };
  installSystemPath = guestConfig.config.system.build.toplevel;

  # EROFS layer stack, packed on the host (aarch64) and dd'd into one zvol per
  # layer (kiwi has one physical disk).  Same shape as bringup-zfs-disk-image.nix.
  kiwiStoreLayers = import ./kiwi-erofs-layers.nix;

  kiwiNetbootClosureInfo = hostPkgs.closureInfo { rootPaths = [ netbootSystemPath ]; };
  kiwiInstalledClosureInfo = hostPkgs.closureInfo { rootPaths = [ installSystemPath ]; };

  # What the installer replays into the target Nix database: the UNION of the
  # stack, since the delta layer is not dependency-closed on its own.
  kiwiUnionClosureInfo = hostPkgs.closureInfo {
    rootPaths = [
      netbootSystemPath
      installSystemPath
    ];
  };

  storeLayerDeltaScript = hostPkgs.replaceVars ./erofs-store-image.d/delta.sh {
    inherit nixBashTrampoline;
    loggerTag = "nixos.erofsStoreLayerDelta";
  };

  kiwiDeltaStorePaths = hostPkgs.runCommand "io.seedmatic.ndh-nix-store-erofs-host-delta-paths" { } ''
    ${hostPkgs.bash}/bin/bash ${storeLayerDeltaScript} \
      ${kiwiNetbootClosureInfo}/store-paths \
      ${kiwiInstalledClosureInfo}/store-paths \
      "$out"
  '';

  storeLayerContent = {
    store = {
      storePathsFile = "${kiwiNetbootClosureInfo}/store-paths";
      rootPath = netbootSystemPath;
    };
    store-002 = {
      storePathsFile = "${kiwiDeltaStorePaths}";
      rootPath = installSystemPath;
    };
  };

  storeLayerBindings = map (
    layer: layer // storeLayerContent.${layer.imageName}
  ) kiwiStoreLayers.layers;

  storeImages = lib.listToAttrs (
    map (binding: {
      name = binding.imageName;
      value = import ./erofs-store-image.nix {
        pkgs = hostPkgs;
        inherit lib nixBashTrampoline;
        closureInfo = kiwiUnionClosureInfo;
        inherit (binding) label uuid storePathsFile;
        name = "io.seedmatic.ndh-nix-store-erofs-${binding.name}";
      };
    }) storeLayerBindings
  );

  # Guest disko configuration (single disk, external pool + ESP).
  kiwiDiskoCfg = import ../../hosts/kiwi/disko.nix {
    lib = lib;
    disk = "/dev/vda";
    inherit poolName espLabel;
  };
  diskoConfiguration = kiwiDiskoCfg.disko.devices;

  # Data-only file (no exec); built on the host arch to avoid requiring
  # guest-arch binfmt on the builder (Exec format error).
  diskoConfigFile = hostPkgs.writeText "kiwi-disko.nix" (
    "{ lib, ... }:\n" + lib.generators.toPretty { } { disko.devices = diskoConfiguration; }
  );

  # Built on the host arch (hostPkgs) so the builder does not need guest-arch
  # binfmt; the generated script is arch-independent text (#!/usr/bin/env bash)
  # and runs inside the guest VM using guest tools from PATH.
  diskoFormatScript = hostPkgs.callPackage "${hostPkgs.disko}/share/disko/cli.nix" {
    inherit lib;
    mode = "format";
    diskoFile = diskoConfigFile;
    rootMountPoint = "/mnt";
    noDeps = true;
  };
  diskoMountScript = hostPkgs.callPackage "${hostPkgs.disko}/share/disko/cli.nix" {
    inherit lib;
    mode = "mount";
    diskoFile = diskoConfigFile;
    rootMountPoint = "/mnt";
    noDeps = true;
  };
  diskoUnmountScript = hostPkgs.callPackage "${hostPkgs.disko}/share/disko/cli.nix" {
    inherit lib;
    mode = "unmount";
    diskoFile = diskoConfigFile;
    rootMountPoint = "/mnt";
    noDeps = true;
  };

  diskoFormatExe = lib.getExe diskoFormatScript;
  diskoMountExe = lib.getExe diskoMountScript;
  diskoUnmountExe = lib.getExe diskoUnmountScript;

  # Guest tools available in the build VM.
  toolsPackages = with guestPkgs; [
    coreutils
    disko
    nix
    parted
    gptfdisk
    dosfstools
    zfs
    kmod
    systemd
    util-linux
    # Monitoring / debugging tools for the operator in the guest (socat on the
    # host connects to shell.sock for the debug shell).
    htop
    iftop
    iotop
    nload
    tcpdump
    strace
    lsof
  ];
  tools = lib.makeBinPath (toolsPackages ++ [ guestConfig.config.system.build.nixos-install ]);
  nixosInstallExe = "${guestConfig.config.system.build.nixos-install}/bin/nixos-install";

  # The builders are tart/vz guests without nested virt (no /dev/kvm), and an
  # aarch64 host cannot accelerate an x86_64 guest anyway: run under TCG, and
  # take KVM only when an x86_64 builder happens to expose /dev/kvm.
  hostQemuWrapper = hostPkgs.writeShellScript "qemu-system-x86_64-accel" ''
    accel=tcg
    ${lib.optionalString hostPkgs.stdenv.hostPlatform.isx86_64 ''
      if [ -w /dev/kvm ]; then accel=kvm:tcg; fi
    ''}
    exec ${hostPkgs.qemu}/bin/qemu-system-x86_64 -machine accel=$accel "$@"
  '';

  virtiofsdWrapper = hostPkgs.writeShellScriptBin "virtiofsd" ''
    exec ${hostPkgs.virtiofsd}/bin/virtiofsd "$@"
  '';

  # Guest kernel + zfs module.
  kernelZfsModulePackage = builtins.getAttr guestPkgs.zfs.kernelModuleAttribute guestConfig.config.boot.kernelPackages;
  modulesTree = guestPkgs.aggregateModules (
    with guestConfig.config.boot;
    [
      (lib.getOutput "modules" kernelPackages.kernel)
      kernelZfsModulePackage
    ]
  );

  vmToolsBase = guestPkgs.vmTools.override {
    customQemu = "${hostQemuWrapper}";
    virtiofsd = virtiofsdWrapper;
    kernel = guestConfig.config.boot.kernelPackages.kernel;
    kernelModules = modulesTree;
    rootModules = [
      "zfs"
      "fuse"
      "9p"
      "9pnet_virtio"
      "virtio_blk"
      "virtio_pci"
      "virtio_console"
      "virtiofs"
      "ext4"
      "vfat"
      "loop"
    ];
  };

  # Built on the host arch (hostPkgs) so the builder does not need guest-arch
  # binfmt (Exec format error); the emitted script keeps a guest-arch shebang
  # (guestPkgs.bash) so it runs inside the guest VM.
  buildCommandScript = hostPkgs.writeTextFile {
    name = "kiwi-diskdump-command";
    executable = true;
    checkPhase = "";
    text = ''
      #!${guestPkgs.bash}/bin/bash
      set -euxo pipefail
      export PATH="${tools}:$PATH"
      pause_after_install=${if pauseAfterInstall then "true" else "false"}

      # disko scripts use /usr/bin/env as interpreter; the minimal VM has none.
      mkdir -p /usr/bin
      ln -sf ${guestPkgs.coreutils}/bin/env /usr/bin/env

      # Mount the host-shared xchg dir (debug shell / pause lock).
      mkdir -p /tmp/xchg
      mount -t 9p -o trans=virtio xchg /tmp/xchg 2>/dev/null || true

      # Interactive debug shell on /dev/hvc0 (connect: socat UNIX-CONNECT:.../shell.sock).
      # Force interactive mode (-i) and pass the tool PATH so readline/editing
      # and the monitoring tools (htop, iftop, ...) are available.
      if [ -c /dev/hvc0 ]; then
        setsid env PATH="${tools}:$PATH" ${guestPkgs.bashInteractive}/bin/bash -i <> /dev/hvc0 >&0 2>&1 &
      fi

      # udev: disko resolves partitions via /dev/disk/by-partlabel, and zvol_wait
      # (called by disko during format) needs /dev/zvol/... symlinks, which are
      # created by zfs's udev rules.  Install them before starting udevd.
      mkdir -p /etc/udev /etc/udev/rules.d /dev/.mdadm
      cp ${guestPkgs.zfs}/lib/udev/rules.d/*.rules /etc/udev/rules.d/ 2>/dev/null || true
      ${guestPkgs.systemd}/lib/systemd/systemd-udevd --daemon
      # ZFS kernel module.
      modprobe zfs || ${guestPkgs.kmod}/bin/modprobe zfs || true
      udevadm trigger --action=add || true
      udevadm settle --timeout=120 || true

      mkdir -p /mnt

      # Format the single disk (creates pool + datasets).
      ${diskoFormatExe}

      # Mount datasets (legacy mountpoints) manually.
      mkdir -p /mnt
      mount -t zfs ${poolName}/root /mnt
      mkdir -p /mnt/home /mnt/nix /mnt/boot
      mount -t zfs ${poolName}/home /mnt/home
      mount -t zfs ${poolName}/nix /mnt/nix
      mount /dev/disk/by-partlabel/${espLabel} /mnt/boot

      # EROFS layers, one ZFS volume (zvol) each: dd the pre-built images
      # (vdb = base, vdc = delta) into their zvols, mount them, then overlay
      # them newest first (overlayfs stacks lowerdir from the rightmost).
      dd if=/dev/vdb of=/dev/zvol/${poolName}/nix-store-min bs=4M conv=fsync,sparse status=progress
      dd if=/dev/vdc of=/dev/zvol/${poolName}/nix-store-host bs=4M conv=fsync,sparse status=progress
      mkdir -p /mnt/nix/store /mnt/nix/.ro-store.minimal /mnt/nix/.ro-store.host /mnt/nix/.rw-store/upper /mnt/nix/.rw-store/work
      mount -t erofs /dev/zvol/${poolName}/nix-store-min /mnt/nix/.ro-store.minimal -o ro
      mount -t erofs /dev/zvol/${poolName}/nix-store-host /mnt/nix/.ro-store.host -o ro
      mount -t overlay overlay -o lowerdir=/mnt/nix/.ro-store.host:/mnt/nix/.ro-store.minimal,upperdir=/mnt/nix/.rw-store/upper,workdir=/mnt/nix/.rw-store/work /mnt/nix/store

      # Register in the target database, not the build VM's, to reuse the EROFS layers.
      nix-store --store 'local?root=/mnt' --option build-users-group "" --load-db < ${closureInfo}/registration

      # Install the kiwi system.
      ${nixosInstallExe} \
        --root /mnt \
        --system ${installSystemPath} \
        --no-root-password \
        --substituters "" \
        --no-channel-copy

      # Shell boot (debug): replace BOOTX64.EFI with edk2-uefi-shell so
      # OVMF lands in the shell; systemd-boot is preserved as systemd-bootx64.efi.
      ${
        if shellBoot then
          ''
            if [ -f /mnt/boot/EFI/BOOT/BOOTX64.EFI ]; then
              cp /mnt/boot/EFI/BOOT/BOOTX64.EFI /mnt/boot/EFI/BOOT/systemd-bootx64.efi
            fi
            mkdir -p /mnt/boot/EFI/BOOT
            cp ${guestPkgs.edk2-uefi-shell}/shell.efi /mnt/boot/EFI/BOOT/BOOTX64.EFI
            printf 'echo "kiwi debug: EFI shell ready. Type help for commands."\n' > /mnt/boot/startup.nsh
            echo "[kiwi] Shell boot enabled: BOOTX64.EFI replaced with edk2-uefi-shell"
          ''
        else
          ""
      }


      # Optional inspection pause (debug shell still attached via hvc0).
      if [ "$pause_after_install" = "true" ]; then
        touch /tmp/xchg/pause.lock
        echo "[kiwi] PAUSED for inspection; connect via shell.sock; resume: rm /tmp/xchg/pause.lock"
        while [ -f /tmp/xchg/pause.lock ]; do sleep 2; done
        echo "[kiwi] resumed"
      fi

      umount /mnt/nix/store || true
      umount /mnt/nix/.ro-store.host || true
      umount /mnt/nix/.ro-store.minimal || true
      umount /mnt/boot || true
      umount /mnt/nix || true
      umount /mnt/home || true
      umount /mnt || true
    '';
  };
  buildCommand = "${buildCommandScript}";

  # Closure registration for target store DB: the union of the layer stack.
  closureInfo = kiwiUnionClosureInfo;

  # runInLinuxVM forces requiredSystemFeatures = [ "kvm" ], which no tart/vz
  # builder advertises; the VM runs under TCG (hostQemuWrapper), so drop it.
  builtDiskImages =
    lib.overrideDerivation
      (vmToolsBase.runInLinuxVM (
        guestPkgs.runCommand name
          {
            QEMU_OPTS = "-drive file=$out/disk.raw,if=virtio,format=raw,cache=unsafe,aio=threads,werror=report,file.locking=off";
            NIX_BUILD_CORES = toString vmCpuCores;
            inherit memSize;
            preVM = ''
              mkdir -p "$PWD/xchg"
              mkdir -p "$out"
              truncate -s ${toString diskSizeMiB}M "$out/disk.raw"
              QEMU_OPTS+=" -device virtio-serial"
              QEMU_OPTS+=" -chardev socket,id=shell-sock,path=$PWD/shell.sock,server=on,wait=off"
              QEMU_OPTS+=" -device virtconsole,chardev=shell-sock,name=shell"
              QEMU_OPTS+=" -fsdev local,id=fsdev-xchg,path=$PWD/xchg,security_model=none"
              QEMU_OPTS+=" -device virtio-9p-pci,fsdev=fsdev-xchg,mount_tag=xchg"
              # EROFS layer images as virtio drives (raw), in stack order: the
              # guest sees /dev/vdb (base) and /dev/vdc (delta); the install
              # script copies each into its zvol.
              QEMU_OPTS+=" -drive file=${storeImages.store},if=virtio,format=raw,readonly=on"
              QEMU_OPTS+=" -drive file=${storeImages.store-002},if=virtio,format=raw,readonly=on"
            '';
            postVM = ''
              echo "postVM done; disk exists:"
              ls -la "$out/disk.raw"
            '';
          }
          ''
            source ${buildCommand}
          ''
      ))
      (_: {
        requiredSystemFeatures = [ ];
      });
in
{
  # Detach references (image is raw bytes).
  diskImages =
    guestPkgs.runCommand "${name}-detached"
      {
        __structuredAttrs = true;
        unsafeDiscardReferences.out = true;
      }
      ''
        mkdir -p "$out"
        cp -r --sparse=always ${builtDiskImages}/. "$out"/
      '';
}
