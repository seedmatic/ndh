#!/usr/bin/env bash
set -euo pipefail

REPO_ROOT="${1:-$PWD}"
VERSION_ARG="${2:-}"
FILE="$REPO_ROOT/pkgs/cra.nix"

if [[ ! -f "$FILE" ]]; then
  echo "cra.nix not found at $FILE (run from repo root, or pass repo root as arg 1)" >&2
  exit 1
fi

if [[ -n "$VERSION_ARG" ]]; then
  VERSION="${VERSION_ARG#v}"
else
  echo "Fetching latest Cra release tag from GitHub..."
  VERSION=$(curl -fsSL https://api.github.com/repos/crabrowser/cra/releases/latest \
    | python3 -c 'import sys,json; print(json.load(sys.stdin)["tag_name"].lstrip("v"))')
fi

echo "Bumping Cra to $VERSION"

ARM_URL="https://github.com/crabrowser/cra/releases/download/v${VERSION}/Cra.dmg"
INTEL_URL="https://github.com/crabrowser/cra/releases/download/v${VERSION}/Cra-Intel.dmg"

echo "Prefetching aarch64 DMG..."
ARM_HASH=$(nix-prefetch-url "$ARM_URL")
echo "Prefetching x86_64 (Intel) DMG..."
INTEL_HASH=$(nix-prefetch-url "$INTEL_URL")

python3 - "$FILE" "$VERSION" "$ARM_HASH" "$INTEL_HASH" <<'PY'
import re, sys
path, version, arm, intel = sys.argv[1:]
s = open(path).read()
s = re.sub(r'version\s*=\s*"[^"]*"\s*;', f'version = "{version}";', s, count=1)
s = re.sub(
    r'(sha256\s*=\s*\n\s*if stdenv\.hostPlatform\.isAarch64 then\n\s+)"[^"]+"(\n\s+else\n\s+)"[^"]+"',
    r'\g<1>"' + arm + r'"\g<2>"' + intel + r'"',
    s, count=1)
open(path, 'w').write(s)
print("Updated", path)
PY

echo "Done. Review with: git diff pkgs/cra.nix"
echo "Then rebuild with: nix build .#cra"