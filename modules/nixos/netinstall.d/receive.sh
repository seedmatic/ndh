#!/usr/bin/env bash
set -euo pipefail

die() {
  echo "netinstall: $*" >&2
  exit 1
}

: "${NDH_INSTALL_DIR:?missing installation directory}"
# shellcheck source=/dev/null
matched=0
while IFS=$'\t' read -r layer volume size expected_hash capacity; do
  if [[ ${TAR_FILENAME:-} == "$layer.erofs" ]]; then
    matched=1
    break
  fi
done < "$NDH_INSTALL_DIR/layers.tsv"
((matched)) || die "unexpected archive member: ${TAR_FILENAME:-missing}"
((size > 0 && size <= capacity)) || die "$layer EROFS exceeds its zvol capacity"
[[ ${TAR_SIZE:-} == "$size" ]] || die "incorrect size for $layer EROFS"
[[ ! -e $NDH_INSTALL_DIR/state/$layer.done ]] || die "duplicate $layer EROFS"
[[ -b $volume ]] || die "missing zvol: $volume"
volume_size=$(blockdev --getsize64 "$volume")
((volume_size >= size)) || die "$volume is too small"

dd of="$volume" bs=4M conv=fsync status=progress
actual_hash=$(head -c "$size" "$volume" | sha256sum)
[[ ${actual_hash%% *} == "$expected_hash" ]] || die "$layer EROFS checksum mismatch"
touch "$NDH_INSTALL_DIR/state/$layer.done"
