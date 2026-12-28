# Operator-side tool: reboot kiwi (over SSH) into a chosen boot source.
#   internal - clear any pending one-shot, boot the normal order (internal disk)
#   external - arm the external recovery entry (systemd-boot one-shot + EFI BootNext), then reboot
#   netboot  - reboot only: the Apple firmware has no remote network BootNext, hold N at the chime
{ pkgs }:
pkgs.writeShellApplication {
  name = "kiwi-boot-next";
  runtimeInputs = [
    pkgs.openssh
    pkgs.coreutils
  ];
  text = ''
    usage() {
      echo "usage: kiwi-boot-next internal|external|netboot [--host HOST] [--no-reboot]" >&2
      echo "env: KIWI_BOOT_HOST (default kiwi), KIWI_EXTERNAL_ESP_UUID (12CE-A600)," >&2
      echo "     KIWI_EXTERNAL_ENTRY (kiwi-netboot-split.conf), KIWI_EXTERNAL_BOOTNUM (0004)," >&2
      echo "     KIWI_EFIBOOTMGR (/var/lib/ndh-external-recovery/efibootmgr/bin/efibootmgr)" >&2
      exit 2
    }

    [[ $# -ge 1 ]] || usage
    mode="$1"
    shift
    host="''${KIWI_BOOT_HOST:-kiwi}"
    reboot=1
    while [[ $# -gt 0 ]]; do
      case "$1" in
        --host) host="''${2:?--host needs a value}"; shift 2 ;;
        --no-reboot) reboot=0; shift ;;
        *) usage ;;
      esac
    done
    case "$mode" in
      internal | external | netboot) ;;
      *) usage ;;
    esac

    ssh -o BatchMode=yes -o ConnectTimeout=10 "root@$host" bash -s -- \
      "$mode" "$reboot" \
      "''${KIWI_EXTERNAL_ESP_UUID:-12CE-A600}" \
      "''${KIWI_EXTERNAL_ENTRY:-kiwi-netboot-split.conf}" \
      "''${KIWI_EXTERNAL_BOOTNUM:-0004}" \
      "''${KIWI_EFIBOOTMGR:-/var/lib/ndh-external-recovery/efibootmgr/bin/efibootmgr}" <<'REMOTE'
    set -euo pipefail
    mode="$1" reboot="$2" esp_uuid="$3" entry="$4" bootnum="$5" manager="$6"
    printf 'Previous boot ID: '
    cat /proc/sys/kernel/random/boot_id

    case "$mode" in
      external)
        unshare --mount --propagation private bash -s -- "$esp_uuid" "$entry" <<'EFI'
    set -euo pipefail
    esp=/mnt/ndh-external-esp-check
    install -d -m 0700 "$esp"
    mount -t vfat -o fmask=0077,dmask=0077 "/dev/disk/by-uuid/$1" "$esp"
    # type-1 entry (loader/entries) or UKI (EFI/Linux)
    test -s "$esp/loader/entries/$2" || test -s "$esp/EFI/Linux/$2"
    bootctl --esp-path="$esp" set-oneshot "$2"
    EFI
        "$manager" --bootnext "$bootnum"
        "$manager" | grep -E '^BootNext:|^BootOrder:|Kiwi external recovery'
        test "$("$manager" | sed -n 's/^BootNext: //p')" = "$bootnum"
        ;;
      internal)
        if [ -x "$manager" ]; then
          "$manager" --delete-bootnext || true
        fi
        ;;
      netboot)
        echo 'netboot: hold N right after the chime.'
        ;;
    esac

    sync
    if [ "$reboot" = 1 ]; then
      systemctl reboot --no-block
    else
      echo 'armed; not rebooting (--no-reboot).'
    fi
    REMOTE
  '';
}
