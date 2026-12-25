#!/usr/bin/env bash
set -euo pipefail

fail() {
	printf 'netrescue: %s\n' "$*" >&2
	exit 1
}

payload="$1"
kernel="$(uname -r)"
[[ -d "$payload/kernel-modules/lib/modules/$kernel" ]] ||
	fail "Rescue payload has no modules for running kernel $kernel."
[[ -f "$payload/kernel" ]] || fail "Rescue payload has no kernel image."
if ! closure="$(readlink /nixos-closure)"; then
	fail "Installed closure has not been selected."
fi
runtimeRoot=/run/ndh-netrescue
view="/sysroot$runtimeRoot/booted-system"

# Copy into the propagated /run tmpfs: switch-root frees the initrd's store.
mkdir -p "/sysroot$runtimeRoot/kernel" "$view"
cp -R -- "$payload/." "/sysroot$runtimeRoot/kernel/"

shopt -s nullglob
for entry in "/sysroot$closure"/*; do
	name="${entry##*/}"
	case "$name" in kernel | kernel-modules | kernel-params | initrd | append-initrd-secrets | boot.json) continue ;; esac
	ln -sfn "$closure/$name" "$view/$name"
done
ln -sfn "$runtimeRoot/kernel/kernel" "$view/kernel"
ln -sfn "$runtimeRoot/kernel/kernel-modules" "$view/kernel-modules"
cat /proc/cmdline >"$view/kernel-params"
ln -sfn "$runtimeRoot/booted-system" /sysroot/run/booted-system

# The installed userspace must not update the read-only ESP during rescue.
seedOverride=/sysroot/run/systemd/system/systemd-boot-random-seed.service.d
mkdir -p "$seedOverride"
printf '[Unit]\nConditionPathExists=!/run/ndh-netrescue/booted-system\n' >"$seedOverride/90-ndh-netrescue.conf"

printf 'netrescue: retained kernel %s and its modules for stage 2\n' "$kernel" >&2
