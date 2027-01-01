# NixOS-specific nix daemon configuration: build users, sandbox, kvm,
# auto-optimise. trusted-users is common (modules/.common.d/nixpkgs.nix); the build-users-group guard too
# (modules/.common.d/build-users-group.nix). Substituter + trusted-public-key emission lives in
# modules/.common.d/cache-trust.nix (walks the catalog automatically).
{
  config,
  lib,
  options,
  pkgs,
  ...
}:
let
  ndhPrefix = import ./systemd/ndh-prefix.nix { inherit lib; };
  # Whether this guest has KVM is decided when the VM is LAUNCHED (Tart's --nested, which
  # NESTED_VIRT overrides at runtime), not when it is evaluated. So the evaluated settings never
  # advertise kvm; a boot-time unit states what the running VM actually has, in a file the
  # daemon includes. The Mac's buildMachines line states the INTENT (tart vmRunNestedVirt): a
  # kvm build sent while the override is on fails on this side, loudly, instead of running TCG.
  kvmConf = "/run/ndh/nix-kvm.conf";
  # The daemon includes a file of this directory, so only root may write in it: declared here once, and no other
  # rule may declare it otherwise (its subdirectories, /run/ndh/ssh among them, may be another account's).
  runDir = dirOf kvmConf;
  runDirRule = "d ${runDir} 0755 root root - -";
  runDirOthers = lib.filter (
    r: r != runDirRule && builtins.elemAt (lib.splitString " " (lib.trim r) ++ [ "" ]) 1 == runDir
  ) config.systemd.tmpfiles.rules;
  defaultFeatures = (options.nix.settings.type.getSubOptions [ ]).system-features.default;
in
{
  nix.settings = {
    # Go's garbage collector crashes under qemu-user (x86_64-linux on an
    # aarch64 host) with "lfstack.push invalid packing". Disabling GC for
    # Go builds (GOGC=off) is the documented workaround (QEMU issue #2560,
    # Go issue #69255): the builder runs x86_64 Go under binfmt/qemu, so
    # pass GOGC through the sandbox and disable it in the daemon's env.
    impure-env = [ "GOGC=off" ];
    auto-optimise-store = false; # Manual optimise keeps build latency predictable during development.
    # Builds run as the nixbldN users. NixOS emits no build-users-group here, so
    # Nix fell back to a default that depends on the daemon's uid; stated, it is
    # a reviewed fact. Nix takes the group's MEMBERS as build users: only the
    # nixbldN accounts may be members: Nix would build as any other member, and kill its
    # processes (an ssh session) before each build.
    build-users-group = "nixbld";
    sandbox = true;
    # mkForce: NixOS DEFINES its feature list (kvm included) rather than defaulting it, so a plain
    # definition would be concatenated to it.
    system-features = lib.mkForce (lib.remove "kvm" defaultFeatures);
    # The store is bounded: below 10 G free, a build collects unrooted paths until 30 G are. Unbounded, a guest that
    # builds for others filled its pool to 0 B (bioskop-nixos, 2026-10-23: 168 G of unrooted erofs layers), and every
    # build then failed. As darwin's (modules/darwin/core.nix); a cluster builder sizes its own (mkDefault).
    min-free = lib.mkDefault (10 * 1024 * 1024 * 1024);
    max-free = lib.mkDefault (30 * 1024 * 1024 * 1024);
  };

  # ndh's own file only: an include of a file nothing declares is a way into the daemon's settings (trusted-users,
  # builders) that no review sees. checks.<system>.nix-conf-no-foreign-include holds it.
  nix.extraOptions = ''
    !include ${kvmConf}
    !include /run/ndh/ndh-attic-substituters.conf
  '';

  # Pass GOGC=off into the build sandbox (see impure-env above) so Go
  # builds under qemu-user do not crash the collector.
  systemd.services.nix-daemon.environment.GOGC = "off";

  systemd.tmpfiles.rules = [ runDirRule ];
  assertions = [
    {
      assertion = runDirOthers == [ ];
      message = "${runDir}: root's alone (${runDirRule}), the nix daemon includes a file of it; other rules: ${lib.concatStringsSep "; " runDirOthers}";
    }
  ];

  systemd.services.${ndhPrefix.mkNdhUnitName "nix-kvm-features"} = {
    description = "State whether this boot has /dev/kvm, for the nix daemon";
    wantedBy = [ "multi-user.target" ];
    before = [ "nix-daemon.service" ];
    requiredBy = [ "nix-daemon.service" ];
    after = [ "systemd-udev-settle.service" ];
    serviceConfig = {
      Type = "oneshot";
      RemainAfterExit = true;
    };
    script = ''
      ${pkgs.coreutils}/bin/install -d -m 0755 -o root -g root ${runDir}
      if [ -c /dev/kvm ]; then
        printf 'extra-system-features = kvm\n' > ${kvmConf}.new
      else
        : > ${kvmConf}.new
      fi
      ${pkgs.coreutils}/bin/chmod 0644 ${kvmConf}.new
      ${pkgs.coreutils}/bin/mv -f ${kvmConf}.new ${kvmConf}
    '';
  };

  # systemd's default rule leaves /dev/kvm world-writable (0666). Nix 2.34 mounts /dev/kvm into
  # EVERY sandbox once kvm is among the daemon's features (linux-derivation-builder.cc reads the
  # store's systemFeatures, not the derivation's), but the sandbox drops every supplementary group
  # (setgroups(0, 0)): a build holds only its primary gid, build-users-group. So the kvm group
  # keeps the device, and an ACL opens it to that gid alone — not to a login user. RUN applies it
  # on every event for the node, so a re-trigger or a module reload re-applies it.
  services.udev.extraRules = ''
    KERNEL=="kvm", GROUP="kvm", MODE="0660", RUN+="${pkgs.acl}/bin/setfacl -m g:${config.nix.settings.build-users-group}:rw /dev/kvm"
  '';
}
