#!/usr/bin/env bash
set -euo pipefail

fail() {
	printf 'netrescue: %s\n' "$*" >&2
	exit 1
}

closure="$1"
package="$2"
[[ -f "$closure/store-paths" && -f "$closure/registration" ]] || fail "Repair closure metadata is missing."
while IFS= read -r path; do
	[[ "$path" =~ ^/nix/store/[0-9a-z]{32}-[^/]+$ ]] || fail "Invalid repair closure path: $path."
	[[ -e "$path" || -L "$path" ]] || fail "Missing repair closure path: $path."
	if [[ ! -e "/sysroot$path" && ! -L "/sysroot$path" ]]; then
		cp -a -- "$path" /sysroot/nix/store/
	fi
done <"$closure/store-paths"
[[ -x "/sysroot$package/bin/netrescue-repair" ]] || fail "Repair executable was not retained."

# Register only in the rescue's RAM-backed Nix database, not the live installation.
chroot /sysroot /nix/var/nix/profiles/system/sw/bin/nix-store \
	--store local --load-db <"$closure/registration"
mkdir -p /sysroot/nix/var/nix/gcroots /sysroot/run/ndh-netrescue/bin
ln -sfn "$package" /sysroot/nix/var/nix/gcroots/ndh-netrescue-repair
ln -sfn "$package/bin/netrescue-repair" /sysroot/run/ndh-netrescue/bin/netrescue-repair
printf 'netrescue: retained and registered repair tool %s\n' "$package" >&2
