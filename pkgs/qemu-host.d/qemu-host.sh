# qemu-host <machine> [options]: run one of the fleet's Intel iMacs (hosts/<machine>/imac.nix) in
# qemu-system-x86_64 (TCG) on the operator's darwin host, to bootstrap it as on the real link.
# Templated by ./default.nix: @profiles@ (the iMacs' facts), @ovmfCode@/@ovmfVars@ (the firmware).
set -euo pipefail

profiles=@profiles@
marker=/run/current-system/etc/ndh/rescue-mode.json

usage() {
  cat >&2 <<EOF
usage: qemu-host <machine> <mode> [--disk FILE|/dev/diskN] [--res WxH] [--headless]
       qemu-host --list
  machine   one of: $(yq -r 'keys | join(" ")' "$profiles")
  mode      what the machine boots; the internal disk is always attached (the install target):
    internal                  the internal disk
    external FILE|/dev/diskN  an external USB disk or image (bringup disk, rescue boot partition)
    iso FILE                  a generic live ISO on the optical drive (e.g. NixOS minimal)
    netboot                   from the rescue link: the NIC on this host's rescue interface (ndhrescue), served
                              by the rescue generation's BSDP/DHCP + TFTP as the real machine is;
                              the kernel's netconsole stream lands in the rescue generation's log for it
  --disk      internal disk (default: a sparse raw image in the machine's state dir, created on first run)
  --res       display resolution (default: the iMac's own); a smaller one makes the console text larger
  --headless  no window (serial and monitor stay on their sockets)
Runs only on the rescue generation of this darwin host: ndh-switch --netrescue|--netinstall <host> <rev>.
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

disk="" headless=0 res=""
while (($#)); do
  case $1 in
  --disk)
    [[ -n ${2:-} ]] || usage
    disk=$2
    shift 2
    ;;
  --res)
    [[ ${2:-} =~ ^[0-9]+x[0-9]+$ ]] || usage
    res=$2
    shift 2
    ;;
  --headless) headless=1 && shift ;;
  *) usage ;;
  esac
done

[[ -r $marker ]] || die "this host is not on its rescue generation ($marker missing): ndh-switch --netrescue|--netinstall <host> <rev>"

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

# One NIC per segment. The rescue link's NIC comes first (eth0 in stage 1, net.ifnames=0) and sits on the
# host's rescue interface (ndhrescue, modules/darwin/rescue-mode.nix): the rescue generation's own BSDP/DHCP,
# TFTP and netconsole serve it, as they serve the real machine.
nic=$(profile qemu.nic)
link() { yq -r ".$1" "$marker"; }
mac=$(link "machines.\"$machine\".mac")
[[ $mac != null ]] || die "$machine has no reservation on the rescue link ($marker)"
server=$(link serverIp) socket=$(link rescueSocket)
[[ -S $socket ]] || die "the rescue interface is not up ($socket missing): launchctl print system/org.nixos.ndhrescue"
netboot=""
if [[ $mode == netboot ]]; then
  netboot=",bootindex=0"
  echo "qemu-host: netboot from $server; netconsole: tail -f $(link "machines.\"$machine\".netconsoleLog")"
fi
# The Wi-Fi on the home LAN: a wired stand-in (no Wi-Fi in qemu), the router as gateway.
lan="user,id=net1,net=$(profile lan.cidr),host=$(profile lan.gateway),dhcpstart=$(profile lan.ip)"
args+=(
  -netdev "stream,id=net0,addr.type=unix,addr.path=$socket" -device "$nic,netdev=net0,mac=$mac$netboot"
  -netdev "$lan" -device "$nic,netdev=net1,mac=$(profile lan.mac)"
)
echo "qemu-host: rescue link $mac -> $(link "machines.\"$machine\".ip") (server $server on $socket)"
echo "qemu-host: LAN $(profile lan.mac) -> $(profile lan.ip) (gateway $(profile lan.gateway))"

if ((headless)); then
  args+=(-display none)
else
  xres=$(profile qemu.display.xres) yres=$(profile qemu.display.yres)
  [[ -z $res ]] || { xres=${res%x*} yres=${res#*x}; }
  args+=(-vga none -device "$(profile qemu.display.device),xres=$xres,yres=$yres" -display cocoa)
fi

echo "qemu-host: $machine ($(profile model)), rescue generation (server $(yq -r .serverIp "$marker"))"
echo "qemu-host: boot $mode${media:+ ($media)}; internal disk $disk ($format)"
echo "qemu-host: serial  socat - UNIX-CONNECT:$serial"
echo "qemu-host: monitor socat - UNIX-CONNECT:$monitor"
qemu-system-x86_64 "${args[@]}"
