#!/usr/bin/env bash
set -euo pipefail

fail() {
	printf 'netrescue: %s\n' "$*" >&2
	exit 1
}

profile=/nix/var/nix/profiles/system
if ! closure="$(resolve-in-root /sysroot "$profile")"; then
	fail "Cannot resolve installed profile $profile; check tank/nix and the installed EROFS layers."
fi
case "$closure" in
/nix/store/*)
	[[ "${closure#/nix/store/}" != */* ]] || fail "Installed profile does not point to a store root: $closure"
	;;
*) fail "Installed profile does not point to a store root: $closure" ;;
esac

for entry in init prepare-root; do
	if ! resolved="$(resolve-in-root /sysroot "$closure/$entry")"; then
		fail "Installed system $closure is missing $entry in the mounted store."
	fi
	[[ -x "/sysroot$resolved" ]] || fail "Installed system $closure has no executable $entry."
done

kernel="$(uname -r)"
if ! modules="$(resolve-in-root /sysroot "$closure/kernel-modules/lib/modules/$kernel")"; then
	fail "Installed system has no modules for running kernel $kernel; use a netrescue UKI with a compatible kernel."
fi
[[ -d "/sysroot$modules" ]] || fail "Installed system's modules for kernel $kernel are not a directory."

printf 'netrescue: booting installed system %s (kernel %s)\n' "$closure" "$kernel" >&2
ln -sfn "$closure" /nixos-closure
printf 'NEW_INIT=\n' >/etc/switch-root.conf
