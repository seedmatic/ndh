# Single source of truth for the ZFS ARC tuning.
#
# ARC size: half of the machine's RAM, clamped to [1 GiB, 6 GiB]; the ARC
# floor (zfs_arc_min) is a quarter of that cap, at most 512 MiB.  A 1 GiB cap
# kept arc_prune at 100% CPU during builds; a larger one only duplicates blocks
# the host already caches (caching=cached) and takes memory from builds.
# `sizedParams` evaluates the formula when the RAM is known at eval time
# (linux-builder, kiwi); `runtimeCommands` evaluates the same formula at boot
# from /proc/meminfo (NixOS guests, whose RAM is set on the darwin side).
# `clampLow = false` drops the 1 GiB lower bound for small bare-metal machines,
# where it would hand ZFS more than half of the RAM.
#
# `params` holds the size-independent tuning: dnode_limit_percent=5 and
# prefetch_disable=1 keep the metadata scan small.  Do NOT raise
# vm.vfs_cache_pressure alongside: the aggressive reclaim it triggers is what
# makes arc_prune spin on ZFS.
{ lib }:
let
  floorMiB = 1024;
  ceilMiB = 6144;
  minMiB = 512;
  mib = 1024 * 1024;
  render = fmt: params: lib.mapAttrsToList (name: value: fmt name (toString value)) params;
  params = {
    zfs_arc_dnode_limit_percent = 5;
    zfs_prefetch_disable = 1;
    zfs_arc_meta_balance = 200;
  };
in
{
  inherit params;

  # Full parameter set for a machine with `memMiB` of RAM.
  sizedParams =
    {
      memMiB,
      clampLow ? true,
    }:
    let
      halfMiB = memMiB / 2;
      maxMiB = lib.min ceilMiB (if clampLow then lib.max floorMiB halfMiB else halfMiB);
    in
    params
    // {
      zfs_arc_max = maxMiB * mib;
      zfs_arc_min = lib.min minMiB (maxMiB / 4) * mib;
    };

  # boot.extraModprobeConfig lines.
  modprobeConfig = params: lib.concatLines (render (n: v: "options zfs ${n}=${v}") params);

  # boot.kernelParams entries.
  kernelParams = render (n: v: "zfs.${n}=${v}");

  # Shell lines applying `params` to the running kernel and sizing the ARC
  # from this machine's RAM (non-fatal).  zfs_arc_min stays at most a quarter
  # of zfs_arc_max, so min-then-max order is always accepted by the kernel.
  runtimeCommands = params: ''
    zfsparam() {
      if [ -w "/sys/module/zfs/parameters/$1" ]; then
        printf '%s' "$2" > "/sys/module/zfs/parameters/$1" 2>/dev/null || true
      fi
    }
    ${lib.concatLines (render (n: v: "zfsparam ${n} ${v}") params)}
    mem_mib=$(( $(awk '/^MemTotal:/ { print $2 }' /proc/meminfo) / 1024 ))
    arc_max_mib=$(( mem_mib / 2 ))
    [ "$arc_max_mib" -lt ${toString floorMiB} ] && arc_max_mib=${toString floorMiB}
    [ "$arc_max_mib" -gt ${toString ceilMiB} ] && arc_max_mib=${toString ceilMiB}
    arc_min_mib=$(( arc_max_mib / 4 ))
    [ "$arc_min_mib" -gt ${toString minMiB} ] && arc_min_mib=${toString minMiB}
    zfsparam zfs_arc_min $(( arc_min_mib * ${toString mib} ))
    zfsparam zfs_arc_max $(( arc_max_mib * ${toString mib} ))
  '';
}
