# ndh-switch: switch ONE machine to a pushed, merged revision of ndh. The sessions' only switch verb: the raw
# darwin-rebuild / nixos-rebuild / home-manager switch stay denied to them by the managed list.
#
# The flake is always github:seedmatic/ndh/<sha>, so a working tree, a dirty tree or an unpushed commit cannot be
# switched to: GitHub cannot serve them. The revision must also be merged into develop or main (we switch from
# develop to validate). The machines come from the list the package generates from the catalog
# (catalog/machines.nix), which the fleet loop reads too.
# The ancestry is read from the canonical remote, fixed at build time: a fork would pass the check, and GitHub serves
# a fork network's commits under github:seedmatic/ndh/<sha>.
# Run from darwin.bioskop: the guests are evaluated there and pushed (keys.yaml's IFD is aarch64-darwin).
# For 🎛️, who watches each switch and recovers: it prints and logs the generation it leaves (`previous:`), then probes
# the machine every $probe_every s until T0+$probe_until s, ending `reachable` or `UNREACHABLE: recover now` (exit 6).
set -euo pipefail

state="${XDG_STATE_HOME:-$HOME/.local/state}/ndh-switch"
cache="${XDG_CACHE_HOME:-$HOME/.cache}/ndh-switch/ndh.git"
machine="" rev="" dry=0 variant="" netboot_target=""

log() { # $1 = outcome
  mkdir -p "$state"
  printf '%s %s %s %s\n' "$(date -u +%Y-%m-%dT%H:%M:%SZ)" "${machine:--}" "${rev:--}" "$1" >>"$state/log"
  logger -t ndh-switch "${machine:--} ${rev:--} $1" 2>/dev/null || true
}

refuse() {
  echo "ndh-switch: refused: $*" >&2
  log "refused: $*"
  exit 3
}

usage() {
  echo "usage: ndh-switch [--dry-run] [--netrescue|--netinstall --netboot-target TARGET] <machine> <rev>   (machines: $(yq -r '[.[].name] | join(" ")' "$machines"))" >&2
  exit 2
}

while [[ ${1:-} == --* ]]; do
  case $1 in
    --dry-run) dry=1 ;;
    --netrescue|--netinstall) variant=${1#--} ;;
    --netboot-target)
      (($# >= 2)) || usage
      netboot_target=$2
      [[ $netboot_target =~ ^[a-zA-Z_][a-zA-Z0-9_-]*$ ]] || refuse "invalid netboot target: $netboot_target"
      shift
      ;;
    *) usage ;;
  esac
  shift
done
(($# == 2)) || usage
machine=$1 rev=$2
[[ -z $netboot_target || -n $variant ]] || refuse "--netboot-target requires --netrescue or --netinstall"
[[ -z $variant || -n $netboot_target ]] || refuse "--$variant requires --netboot-target TARGET (no default target)"

host=$(uname -n)
host=${host%%.*}
[[ $host == "$seat" ]] || refuse "runs from darwin.$seat only, not $host"
[[ $rev =~ ^[0-9a-f]{40}$ ]] || refuse "not a full revision: $rev"
entry=$(m=$machine yq -e -o=json -I=0 '.[] | select(.name == strenv(m))' "$machines") ||
  refuse "unknown machine: $machine"

[[ -d $cache ]] || git init -q --bare "$cache"
git -C "$cache" fetch -q --filter=blob:none "$remote" +refs/heads/develop:refs/heads/develop +refs/heads/main:refs/heads/main ||
  refuse "cannot fetch develop and main from $remote"
on=""
for branch in develop main; do
  if git -C "$cache" merge-base --is-ancestor "$rev" "refs/heads/$branch" 2>/dev/null; then
    on=$branch
    break
  fi
done
[[ -n $on ]] || refuse "$rev is not merged into develop or main of $remote"

flake="github:seedmatic/ndh/$rev"
kind=$(yq -r .kind <<<"$entry")
# netrescue / netinstall are variant generations (flake outputs <server>-<variant>-<target>) of a darwin
# host; the next plain switch, or a return to an earlier generation, drops them.
[[ -z $variant ]] || [[ $kind == darwin ]] || refuse "--$variant is for darwin hosts, not $machine ($kind)"
target=$machine
[[ -z $variant ]] || target=$machine-$variant
if [[ -n $netboot_target ]]; then
  nix eval --raw "$flake#netbootTargets.$netboot_target.configurations.$variant" >/dev/null ||
    refuse "cannot resolve netboot target $netboot_target ($variant) at $rev"
  target=$target-$netboot_target
fi
ssh_name=$(yq -r .ssh <<<"$entry")
mapfile -t ssh_opts < <(yq -r '.ssh_opts[]' <<<"$entry")

case $kind in
  nixos) cmd=(nixos-rebuild switch --flake "$flake#$machine" --target-host "root@$ssh_name") ;;
  darwin)
    # macOS's own setuid sudo, and nix-darwin does not restart the daemon when only nix.conf changes.
    remote_cmd="/usr/bin/sudo /run/current-system/sw/bin/darwin-rebuild switch --flake '$flake#$target' && /usr/bin/sudo launchctl kickstart -k system/org.nixos.nix-daemon"
    if [[ -z $ssh_name ]]; then
      cmd=(bash -c "$remote_cmd")
    else
      cmd=(ssh "${ssh_opts[@]}" "$ssh_name" "$remote_cmd")
    fi
    ;;
  *) refuse "unknown kind for $machine: $kind" ;;
esac

on_machine() { # $@ = a fixed command, run on the machine: over ssh unless it is this seat
  case $kind in
    nixos) ssh -o BatchMode=yes -o ConnectTimeout=10 "root@$ssh_name" "$*" ;;
    darwin)
      if [[ -z $ssh_name ]]; then
        "$@"
      else
        ssh -o BatchMode=yes -o ConnectTimeout=10 "${ssh_opts[@]}" "$ssh_name" "$*"
      fi
      ;;
  esac
}

generation() { on_machine readlink -f /run/current-system; }

revision() { # the ndh revision the running generation was built from (system.configurationRevision)
  case $kind in
    nixos) on_machine nixos-version --configuration-revision ;;
    darwin) on_machine /run/current-system/sw/bin/darwin-version --configuration-revision ;;
  esac
}

echo "ndh-switch: $machine -> $flake#$target (on $on)"
echo "+ ${cmd[*]}"
if ((dry)); then
  log "dry-run ($on)"
  exit 0
fi
previous=$(generation) || refuse "cannot read the running generation of $machine: no way back known, not switching"
previous_rev=$(revision 2>/dev/null) || previous_rev=""
if [[ $previous_rev =~ ^[0-9a-f]{40}$ ]]; then
  back="ndh-switch $machine $previous_rev"
else
  back="revision unknown: by generation only"
fi
echo "previous: $previous (revision ${previous_rev:-unknown})"
log "started ($on), previous: $previous (revision ${previous_rev:-unknown})"
status=0
if "${cmd[@]}"; then
  log "switched ($on)"
else
  status=$?
  log "failed: exit $status"
fi

start=$SECONDS
while :; do
  if current=$(generation 2>/dev/null); then
    echo "reachable: $current"
    log "reachable: $current"
    break
  fi
  if ((SECONDS - start >= probe_until)); then
    echo "UNREACHABLE: recover now (previous: $previous)" >&2
    echo "recover: $back" >&2
    log "UNREACHABLE after ${probe_until}s: recover now (previous: $previous; $back)"
    exit 6
  fi
  sleep "$probe_every"
done
exit "$status"
