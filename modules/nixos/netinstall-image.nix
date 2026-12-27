# Shared netinstall artifacts and disk-image materialization for EROFS/ZFS hosts.
#
# NixOS and iMac closures are shared; the host delta contains the installed system.
{
  lib,
  hostPkgs,
  guestPkgs,
  ndhStoreApi,
  guestSystem,
  nixosSystemPath,
  imacSystemPath,
  # Path to nix-bash-trampoline.sh, forwarded to the erofs packer.
  nixBashTrampoline,
  # External image callers supply a distinct pool and ESP label.
  poolName ? "tank",
  espLabel ? "${hostLabel}-ESP",
  # Disable sops secret installation during the build (the host key is not
  # available in the build VM); secrets are installed at first boot.
  disableSopsDuringBuild ? true,
  diskSizeMiB ? 16384,
  memSize ? 4096,
  vmCpuCores ? 4,
  name ? "netinstall-disk-image",
  hostLabel ? guestSystem.config.networking.hostName,
  pauseAfterInstall ? false,
  shellBoot ? false,
  installDisk ? "/dev/sda",
}:
let
  # The installed target, independent of the netinstall live system.
  guestConfig = guestSystem;
  installSystemPath = guestConfig.config.system.build.toplevel;
  # Finalization runs from the streamed host layer, not the network initrd.
  installationTools = hostPkgs.buildEnv {
    name = ndhStoreApi.prefixedName "netinstall-finalization-tools";
    paths = with guestPkgs; [
      bash
      coreutils
      nix
      util-linux
      guestConfig.config.system.build.nixos-install
    ];
    pathsToLink = [ "/bin" ];
  };

  storeLayers = import ./netinstall-store-layers.nix;

  nixosClosureInfo = hostPkgs.closureInfo { rootPaths = [ nixosSystemPath ]; };
  imacClosureInfo = hostPkgs.closureInfo { rootPaths = [ imacSystemPath ]; };
  sharedClosureInfo = hostPkgs.closureInfo {
    rootPaths = [
      nixosSystemPath
      imacSystemPath
    ];
  };
  hostClosureInfo = hostPkgs.closureInfo {
    rootPaths = [
      installSystemPath
      installationTools
    ];
  };

  # What the installer replays into the target Nix database: the UNION of the
  # stack, since the delta layer is not dependency-closed on its own.
  unionClosureInfo = hostPkgs.closureInfo {
    rootPaths = [
      nixosSystemPath
      imacSystemPath
      installSystemPath
      installationTools
    ];
  };

  storeLayerDeltaScript = hostPkgs.replaceVars ./erofs-store-image.d/delta.sh {
    inherit nixBashTrampoline;
    loggerTag = "nixos.erofsStoreLayerDelta";
  };

  imacDeltaStorePaths = ndhStoreApi.runCommand "nix-store-erofs-imac-delta-paths" { } ''
    ${hostPkgs.bash}/bin/bash ${storeLayerDeltaScript} \
      ${nixosClosureInfo}/store-paths \
      ${imacClosureInfo}/store-paths \
      "$out"
  '';
  hostDeltaStorePaths = ndhStoreApi.runCommand "nix-store-erofs-host-delta-paths" { } ''
    ${hostPkgs.bash}/bin/bash ${storeLayerDeltaScript} \
      ${sharedClosureInfo}/store-paths \
      ${hostClosureInfo}/store-paths \
      "$out"
  '';

  storeLayerContent = {
    store = {
      storePathsFile = "${nixosClosureInfo}/store-paths";
    };
    store-002 = {
      storePathsFile = "${imacDeltaStorePaths}";
    };
    store-003 = {
      storePathsFile = "${hostDeltaStorePaths}";
    };
  };

  storeLayerBindings = map (layer: layer // storeLayerContent.${layer.imageName}) storeLayers.layers;

  storeImages = lib.listToAttrs (
    map (binding: {
      name = binding.imageName;
      value = import ./erofs-store-image.nix {
        pkgs = hostPkgs;
        inherit lib nixBashTrampoline;
        closureInfo = unionClosureInfo;
        inherit (binding) label uuid storePathsFile;
        name = "io.seedmatic.ndh-nix-store-erofs-${binding.name}";
      };
    }) storeLayerBindings
  );

  # Build VM disko configuration (single disk, pool + ESP).
  diskoCfg = import ./netinstall-disko.nix {
    lib = lib;
    disk = "/dev/vda";
    inherit poolName espLabel;
  };
  diskoConfiguration = diskoCfg.disko.devices;

  # Data-only file (no exec); built on the host arch to avoid requiring
  # guest-arch binfmt on the builder (Exec format error).
  diskoConfigFile = ndhStoreApi.writeText "netinstall-image-disko.nix" (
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

  installFinalizeScript = ndhStoreApi.installScript {
    name = "netinstall-finalize-${hostLabel}";
    source = hostPkgs.replaceVars ./netinstall.d/finalize.sh {
      inherit
        poolName
        espLabel
        installSystemPath
        installationTools
        ;
      espMountOptions = lib.concatStringsSep "," diskoConfiguration.disk.main.content.partitions.ESP.content.mountOptions;
      mountLayers = lib.concatMapStringsSep "\n" (layer: ''
        mkdir -p /mnt${layer.roMountPoint}
        mount -t erofs /dev/zvol/${poolName}/${layer.zvolName} /mnt${layer.roMountPoint} -o ro
      '') storeLayers.layers;
      lowerdir = lib.concatStringsSep ":" (
        lib.reverseList (map (layer: "/mnt${layer.roMountPoint}") storeLayers.layers)
      );
      rwMountPoint = storeLayers.rwMountPoint;
      registration = "${unionClosureInfo}/registration";
    };
    mode = "0755";
  };
  installScript = ndhStoreApi.installScript {
    name = "netinstall";
    source = ./netinstall.d/install.sh;
    mode = "0755";
  };
  receiveScript = ndhStoreApi.installScript {
    name = "netinstall-receive";
    source = ./netinstall.d/receive.sh;
    mode = "0755";
  };
  installDiskoFormat = hostPkgs.callPackage "${hostPkgs.disko}/share/disko/cli.nix" {
    inherit lib;
    mode = "format";
    diskoFile = ndhStoreApi.writeText "netinstall-disko-${hostLabel}.nix" (
      "{ lib, ... }:\n"
      + lib.generators.toPretty { } {
        disko.devices =
          (import ./netinstall-disko.nix {
            inherit lib poolName espLabel;
            disk = installDisk;
          }).disko.devices;
      }
    );
    rootMountPoint = "/mnt";
    noDeps = true;
  };

  # The builders are tart/vz guests without nested virt (no /dev/kvm), and an
  # aarch64 host cannot accelerate an x86_64 guest anyway: run under TCG, and
  # take KVM only when the *actual* build host is x86_64 and exposes /dev/kvm.
  # hostPkgs' platform is NOT a reliable signal here: when cross-building the
  # x86_64 image on an aarch64 builder, hostPkgs is x86_64-linux but the host
  # kernel is aarch64, so /dev/kvm (aarch64 nested virt) cannot run an x86_64
  # guest — qemu would try KVM, fail with "kvm version too old", and fall back
  # to TCG (slow, degraded).  Probe the real host arch at runtime instead.
  hostQemuWrapper = hostPkgs.writeShellScript "qemu-system-x86_64-accel" ''
    accel=tcg
    if [ "$(uname -m)" = "x86_64" ] && [ -w /dev/kvm ]; then accel=kvm:tcg; fi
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
    name = "netinstall-diskdump-command";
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

      # EROFS layers, one ZFS volume (zvol) each: dd the pre-built images
      # (vdb = NixOS, vdc = iMac, vdd = host) into their zvols, then overlay
      # them newest first (overlayfs stacks lowerdir from the rightmost).
      ${lib.concatStringsSep "\n" (
        lib.imap0 (index: layer: ''
          dd if=/dev/${builtins.elemAt [ "vdb" "vdc" "vdd" ] index} \
            of=/dev/zvol/${poolName}/${layer.zvolName} bs=4M conv=fsync,sparse status=progress
        '') storeLayers.layers
      )}
      source ${installFinalizeScript}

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

      umount /mnt/nix/store
      ${lib.concatMapStringsSep "\n" (layer: ''
        umount /mnt${layer.roMountPoint}
      '') (lib.reverseList storeLayers.layers)}
      umount /mnt/boot || true
      umount /mnt/nix || true
      umount /mnt/home || true
      umount /mnt || true
    '';
  };
  buildCommand = "${buildCommandScript}";

  # Closure registration for target store DB: the union of the layer stack.
  closureInfo = unionClosureInfo;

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
              # guest sees /dev/vdb (NixOS), /dev/vdc (iMac), /dev/vdd (host); the install
              # script copies each into its zvol.
              ${lib.concatMapStringsSep "\n" (layer: ''
                QEMU_OPTS+=" -drive file=${storeImages.${layer.imageName}},if=virtio,format=raw,readonly=on"
              '') storeLayers.layers}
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
  installBundle =
    assert !shellBoot;
    ndhStoreApi.runCommand "${hostLabel}-install-bundle"
      {
        nativeBuildInputs = [ hostPkgs.coreutils ];
        passthru = {
          system = installSystemPath;
          images = storeImages;
          inherit installDisk;
          scripts = {
            format = installDiskoFormat;
            finalize = installFinalizeScript;
          };
        };
      }
      ''
        mkdir -p "$out"
        install -m 0755 ${installScript} "$out/install.sh"
        install -m 0755 ${receiveScript} "$out/receive.sh"
        install -m 0755 ${installFinalizeScript} "$out/finalize.sh"
        install -m 0755 ${lib.getExe installDiskoFormat} "$out/format.sh"
        cp ${unionClosureInfo}/registration "$out/registration"
        printf '%s\n' ${lib.escapeShellArg (toString installSystemPath)} > "$out/system-path"
        cat > "$out/manifest.env" <<EOF
        expected_disk=${lib.escapeShellArg installDisk}
        EOF
        ${lib.concatMapStringsSep "\n" (layer: ''
          image=${storeImages.${layer.imageName}}
          size=$(stat -Lc %s "$image")
          if ((size > ${toString layer.sizeBytes})); then
            echo "${layer.name} EROFS exceeds its zvol capacity" >&2
            exit 1
          fi
          hash=$(sha256sum "$image" | cut -d ' ' -f 1)
          ln -s "$image" "$out/${layer.name}.erofs"
          printf '%s\t%s\t%s\t%s\t%s\n' ${lib.escapeShellArg layer.name} \
            ${lib.escapeShellArg "/dev/zvol/${poolName}/${layer.zvolName}"} \
            "$size" "$hash" ${toString layer.sizeBytes} >> "$out/layers.tsv"
          printf '%s\n' ${lib.escapeShellArg "${layer.name}.erofs"} >> "$out/layer-files"
        '') storeLayers.layers}
      '';

  # Detach references (image is raw bytes). Built on the host arch (hostPkgs)
  # so the detached copy runs natively on the builder without needing
  # guest-arch binfmt (Exec format error), mirroring kiwi-disk-image.nix.
  diskImages =
    hostPkgs.runCommand "${name}-detached"
      {
        __structuredAttrs = true;
        unsafeDiscardReferences.out = true;
      }
      ''
        mkdir -p "$out"
        cp -r --sparse=always ${builtDiskImages}/. "$out"/
      '';
}
