#!/@bash@
set -euo pipefail
export PATH="@runtimePath@:/run/current-system/sw/bin:$PATH"

rescueRoot="@rescueRoot@"
targetRoot="@targetRoot@"
pool="@poolName@"
snapshotPrefix="@snapshotPrefix@"
bootIdFile="@bootIdFile@"
resolveRuntime="@resolveRuntime@"

log() {
	printf 'netrescue-repair: %s\n' "$*" >&2
}

fail() {
	log "$*"
	exit 1
}

usage() {
	printf 'Usage: netrescue-repair {mount|enter|unmount|cleanup-snapshots BOOT_ID}\n'
}

require_rescue() {
	[[ -d "$rescueRoot/booted-system" ]] || fail "Run mount/enter from the stage-2 netrescue system."
	[[ "$(zpool get -H -o value readonly "$pool")" == off ]] || fail "Pool $pool must be writable."
}

unmount_system() {
	if ! mountpoint -q "$targetRoot"; then
		local targets
		targets="$(findmnt -rn -o TARGET)" || return
		while IFS= read -r target; do
			[[ "$target" != "$targetRoot/"* ]] || fail "Orphan mounts remain below $targetRoot; refusing to unmount an unrelated tree."
		done <<<"$targets"
		log "$targetRoot is already unmounted."
		return
	fi
	local source
	source="$(findmnt -rn -M "$targetRoot" -o SOURCE)" || return
	[[ "$(findmnt -rn -M "$targetRoot" -o FSTYPE)" == zfs ]] ||
		fail "$targetRoot is not a ZFS installation; refusing to unmount it."
	[[ "$source" == "$pool/root" || "$source" == "$pool/root[/]" ]] ||
		fail "$targetRoot is not the installed $pool/root; refusing to unmount it."
	umount -R "$targetRoot" || return
	log "Unmounted $targetRoot."
}

cleanup_needed=false
cleanup() {
	local status=$?
	trap - EXIT
	if [[ "$cleanup_needed" == true ]] && [[ "$status" != 0 || "$action" == _enter ]]; then
		if ! unmount_system; then
			log "Automatic unmount failed; run netrescue-repair unmount after releasing busy files."
			status=1
		fi
	fi
	exit "$status"
}
trap cleanup EXIT

mount_system() {
	require_rescue
	! mountpoint -q "$targetRoot" || fail "$targetRoot is already mounted; unmount it before retrying."
	local targets source dataset
	targets="$(findmnt -rn -o TARGET)"
	while IFS= read -r target; do
		[[ "$target" != "$targetRoot/"* ]] || fail "A mount already exists below $targetRoot."
	done <<<"$targets"
	for dataset in root nix home; do
		mountpoint -q "$rescueRoot/datasets/$dataset" || fail "Missing live dataset mount: $dataset."
		source="$(findmnt -rn -M "$rescueRoot/datasets/$dataset" -o SOURCE)"
		[[ "$source" == "$pool/$dataset" ]] || fail "Unexpected source for live dataset $dataset: $source."
		[[ "$(findmnt -rn -M "$rescueRoot/datasets/$dataset" -o FSTYPE)" == zfs ]] ||
			fail "Live dataset $dataset is not mounted as ZFS."
	done
	mountpoint -q "$rescueRoot/datasets/boot" || fail "Missing writable maintenance ESP."
	[[ -S "$resolveRuntime/io.systemd.Resolve" ]] || fail "The rescue resolver is unavailable; check systemctl status systemd-resolved."
	mkdir -p "$targetRoot"
	cleanup_needed=true
	mount --bind "$rescueRoot/datasets/root" "$targetRoot"
	mkdir -p "$targetRoot/nix" "$targetRoot/home" "$targetRoot/boot"
	for dataset in nix home boot; do
		mount --bind "$rescueRoot/datasets/$dataset" "$targetRoot/$dataset"
	done
	@mountLayers@
	mkdir -p "$targetRoot@storeMountPoint@" "$targetRoot@rwMountPoint@/upper" "$targetRoot@rwMountPoint@/work"
	mount -t overlay overlay \
		-o "lowerdir=@lowerdir@,upperdir=$targetRoot@rwMountPoint@/upper,workdir=$targetRoot@rwMountPoint@/work" \
		"$targetRoot@storeMountPoint@"
	mkdir -p "$targetRoot/run"
	mount -t tmpfs -o mode=0755 tmpfs "$targetRoot/run"
	mkdir -p "$targetRoot/run/systemd/resolve"
	mount -o bind,ro "$resolveRuntime" "$targetRoot/run/systemd/resolve"
	log "Mounted the persistent installation at $targetRoot; the rescue store is unchanged."
}

cleanup_snapshots() {
	local bootId="$1" current snapshot source existing
	[[ "$bootId" =~ ^[0-9a-f]{32}$ ]] || fail "BOOT_ID must be the recorded 32-character lowercase hexadecimal rescue boot ID."
	current="$(<"$bootIdFile")"
	current="${current//-/}"
	[[ "$bootId" != "$current" ]] || fail "Refusing to remove the current boot's diagnostic snapshots; leave rescue and reboot first."
	[[ "$(zpool get -H -o value readonly "$pool")" == off ]] || fail "Pool $pool must be writable."
	local snapshots=(
		"$pool/root@$snapshotPrefix$bootId"
		"$pool/nix@$snapshotPrefix$bootId"
		"$pool/home@$snapshotPrefix$bootId"
	)
	local sources
	sources="$(findmnt -rn -o SOURCE)"
	for snapshot in "${snapshots[@]}"; do
		while IFS= read -r source; do
			case "$source" in
			"$snapshot" | "${snapshot}["*) fail "Snapshot $snapshot is mounted; no snapshots were removed." ;;
			esac
		done <<<"$sources"
	done
	existing="$(zfs list -H -t snapshot -o name -r "$pool")"
	for snapshot in "${snapshots[@]}"; do
		local found=false
		while IFS= read -r source; do
			[[ "$source" != "$snapshot" ]] || found=true
		done <<<"$existing"
		if [[ "$found" == true ]]; then
			zfs destroy "$snapshot"
			log "Removed $snapshot."
		else
			log "$snapshot is already absent."
		fi
	done
}

action="${1:---help}"
case "$action" in
-h | --help) usage; exit 0 ;;
mount | enter | unmount | _enter) [[ "$#" == 1 ]] || fail "Expected only the $action command." ;;
cleanup-snapshots) [[ "$#" == 2 ]] || fail "Expected cleanup-snapshots BOOT_ID." ;;
*) usage >&2; fail "Unknown command: $action." ;;
esac
[[ "$(id -u)" == 0 ]] || fail "Run netrescue-repair as root."
if [[ "$action" == enter ]]; then
	require_rescue
	exec unshare --fork --mount --propagation private -- "$0" _enter
fi
mkdir -p "$rescueRoot"
exec {repair_lock}>"$rescueRoot/repair.lock"
flock -n "$repair_lock" || fail "Another repair operation is running; finish it before retrying."
case "$action" in
mount) mount_system ;;
unmount) unmount_system ;;
_enter)
	mount_system
	nixos-enter --root "$targetRoot" --command 'export NIX_REMOTE=local; exec /nix/var/nix/profiles/system/sw/bin/bash --login'
	;;
cleanup-snapshots) cleanup_snapshots "$2" ;;
esac
