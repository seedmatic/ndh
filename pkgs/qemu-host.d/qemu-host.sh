# qemu-host <machine> [options]: run one of the fleet's Intel iMacs (hosts/<machine>/imac.nix) in
# qemu-system-x86_64 (TCG) on the operator's darwin host, to bootstrap it as on the real link.
# Templated by ./default.nix: @profiles@ (the iMacs' facts), @ovmfCode@/@ovmfVars@ (the firmware).
set -euo pipefail

profiles=@profiles@
marker=/run/current-system/etc/ndh/rescue-mode.json

usage() {
  cat >&2 <<EOF
usage: qemu-host <machine> <mode> [--disk FILE|/dev/diskN] [--headless]
       qemu-host --list
  machine   one of: $(yq -r 'keys | join(" ")' "$profiles")
  mode      what the machine boots; the internal disk is always attached (the install target):
    internal                  the internal disk
    external FILE|/dev/diskN  an external USB disk or image (bringup disk, rescue boot partition)
    iso FILE                  a generic live ISO on the optical drive (e.g. NixOS minimal)
    netboot                   the rescue link of this host's rescue generation, reproduced inside qemu
                              (server address, served boot file, the machine's reserved MAC);
                              the kernel's netconsole stream is written to the machine's state dir
  --disk      internal disk (default: a sparse raw image in the machine's state dir, created on first run)
  --headless  no window (serial and monitor stay on their sockets)
Runs only on the rescue generation of this darwin host: ndh-switch --rescue <host> <rev>.
EOF
  exit 2
}

die() {
  echo "qemu-host: $*" >&2
  exit 1
}

[[ ${1:-} == --list ]] && {
  yq -r 'to_entries[] | .key + "  " + .value.model + "  " + (.value.memMiB | tostring) + " MiB"' "$profiles"
  exit 0
}
[[ -n ${1:-} && ${1:-} != -* ]] || usage
machine=$1
shift
yq -e ".\"$machine\"" "$profiles" >/dev/null 2>&1 || die "unknown machine '$machine' (qemu-host --list)"

mode=${1:-} media=""
case $mode in
internal | netboot) shift ;;
external | iso)
  [[ -n ${2:-} && ${2:-} != -* ]] || usage
  media=$2
  [[ -e $media ]] || die "$mode: $media not found"
  shift 2
  ;;
*) usage ;;
esac

disk="" headless=0
while (($#)); do
  case $1 in
  --disk)
    [[ -n ${2:-} ]] || usage
    disk=$2
    shift 2
    ;;
  --headless) headless=1 && shift ;;
  *) usage ;;
  esac
done

[[ -r $marker ]] || die "this host is not on its rescue generation ($marker missing): ndh-switch --rescue <host> <rev>"

profile() { yq -r ".\"$machine\".$1" "$profiles"; }

state="${XDG_STATE_HOME:-$HOME/.local/state}/ndh/qemu-host/$machine"
mkdir -p "$state"
serial="$state/serial.sock" monitor="$state/monitor.sock"
rm -f "$serial" "$monitor"

# The firmware's variable store is the machine's own, kept across runs (boot entries, like the real NVRAM).
[[ -f $state/OVMF_VARS.fd ]] || install -m 644 @ovmfVars@ "$state/OVMF_VARS.fd"

if [[ -z $disk ]]; then
  disk="$state/disk.raw"
  [[ -f $disk ]] || qemu-img create -q -f raw "$disk" "$(profile qemu.diskGiB)G"
fi
format=raw
[[ $disk == *.qcow2 ]] && format=qcow2

cores=$(profile cores)
args=(
  -name "$machine"
  -machine "$(profile qemu.machine),accel=tcg"
  -cpu "$(profile qemu.cpu)"
  -smp "$cores,cores=$cores,threads=1"
  -m "$(profile memMiB)"
  -drive "if=pflash,format=raw,readonly=on,file=@ovmfCode@"
  -drive "if=pflash,format=raw,file=$state/OVMF_VARS.fd"
  -device "ide-hd,bus=ide.1,drive=internal,bootindex=$([[ $mode == internal ]] && echo 0 || echo 1)"
  -drive "id=internal,if=none,format=$format,file=$disk,cache=unsafe"
  -usb -device usb-kbd -device usb-tablet
  -chardev "socket,id=serial0,path=$serial,server=on,wait=off"
  -serial chardev:serial0
  -monitor "unix:$monitor,server,nowait"
)
[[ $(profile qemu.appleSmc) == true ]] &&
  args+=(-device "isa-applesmc,osk=ourhardworkbythesewordsguardedpleasedontsteal(c)AppleComputerInc")
case $mode in
iso) args+=(
  -device ide-cd,bus=ide.0,drive=cdrom,bootindex=0
  -drive "id=cdrom,if=none,format=raw,readonly=on,file.locking=off,file=$media"
) ;;
# On the machine's own USB 2.0 (ICH9 EHCI, from -usb on q35): its initrd drives it (ehci_pci).
external) args+=(
  -device usb-storage,drive=external,bootindex=0
  -drive "id=external,if=none,format=raw,file=$media,cache=unsafe"
) ;;
esac

# One NIC per segment, each on its own qemu user network playing that segment's DHCP server with the
# machine's reservation as first lease. The rescue link's NIC comes first (eth0 in stage 1, net.ifnames=0).
nic=$(profile qemu.nic)
link() { yq -r ".$1" "$marker"; }
mac=$(link "machines.\"$machine\".mac")
[[ $mac != null ]] || die "$machine has no reservation on the rescue link ($marker)"
server=$(link serverIp)
rescue="user,id=net0,net=$(link subnetPrefix).0/24,host=$server,dhcpstart=$(link "machines.\"$machine\".ip")"
netboot=""
if [[ $mode == netboot ]]; then
  tftp=$(link tftpRoot) bootfile=$(link bootfile)
  [[ -f $tftp/$bootfile ]] || die "netboot: $tftp/$bootfile missing (the rescue activation syncs it)"
  rescue+=",tftp=$tftp,bootfile=$bootfile" netboot=",bootindex=0"
  # The netconsole stream to the server address reaches this host's loopback.
  socat -u "UDP-RECV:$(link "machines.\"$machine\".netconsolePort"),bind=127.0.0.1,reuseaddr" "OPEN:$state/netconsole.log,creat,append" &
  trap 'kill $! 2>/dev/null || true' EXIT
  echo "qemu-host: netboot from $server ($tftp/$bootfile); netconsole: tail -f $state/netconsole.log"
fi
# The Wi-Fi on the home LAN: a wired stand-in (no Wi-Fi in qemu), the router as gateway.
lan="user,id=net1,net=$(profile lan.cidr),host=$(profile lan.gateway),dhcpstart=$(profile lan.ip)"
args+=(
  -netdev "$rescue" -device "$nic,netdev=net0,mac=$mac$netboot"
  -netdev "$lan" -device "$nic,netdev=net1,mac=$(profile lan.mac)"
)
echo "qemu-host: rescue link $mac -> $(link "machines.\"$machine\".ip") (server $server)"
echo "qemu-host: LAN $(profile lan.mac) -> $(profile lan.ip) (gateway $(profile lan.gateway))"

if ((headless)); then
  args+=(-display none)
else
  args+=(-vga virtio -display cocoa)
fi

echo "qemu-host: $machine ($(profile model)), rescue generation (server $(yq -r .serverIp "$marker"))"
echo "qemu-host: boot $mode${media:+ ($media)}; internal disk $disk ($format)"
echo "qemu-host: serial  socat - UNIX-CONNECT:$serial"
echo "qemu-host: monitor socat - UNIX-CONNECT:$monitor"
qemu-system-x86_64 "${args[@]}"
