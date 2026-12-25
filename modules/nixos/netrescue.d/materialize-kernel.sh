#!/usr/bin/env bash
set -euo pipefail

modules="$1/lib/modules/$2"
image="$3"
out="$4"

[[ -d "$modules" ]] || { printf 'netrescue: missing runtime module tree %s\n' "$modules" >&2; exit 1; }
[[ -f "$image" ]] || { printf 'netrescue: missing kernel image %s\n' "$image" >&2; exit 1; }

mkdir -p "$out/kernel-modules/lib/modules/$2"
shopt -s nullglob dotglob
for entry in "$modules"/*; do
	# Header/source links are build inputs, not runtime module dependencies.
	case "${entry##*/}" in build | source) continue ;; esac
	cp -RL -- "$entry" "$out/kernel-modules/lib/modules/$2/"
done
cp -- "$image" "$out/kernel"
