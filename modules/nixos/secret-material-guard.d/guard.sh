#!/usr/bin/env bash
# Refuses secret material in what a bringup image is made of: a store layer's paths, or the files the
# install writes into the target root. The question is the canonical pre-commit's
# (secret_material_guard): a private-key header followed within two lines by a base64 body line, or
# an age secret key. Its literals are broken here so this file does not match itself.
#
# A match is refused unless every key it holds is in the allow-list — PUBLIC test and example keys that
# upstream packages ship (nixpkgs' NixOS tests, pycryptodomex's, Go's testdata…), each reviewed when
# added. A key is named by the sha256 of its secret: a private-key block's base64 body, its lines
# joined, or an age secret key as is. So a rebuild or a version bump that keeps a package's test keys
# passes, while a file holding one unknown key next to known ones is refused. What it prints is the
# PATH and the sha256 of each unknown key, never a line of the file: the value is the secret.
#
# What it does NOT see, so that "the guard passed" is read as no more than it is: content inside
# compressed or archived files (.gz, .zip, .jar, .whl, a squashfs, a nested image), and a key whose
# body lines end in CRLF (the body rule anchors on a line end). It is a line scan of plain files.
# It never passes on a doubt: a subtree it cannot list, or a file it cannot read, refuses the image.
#
# guard.sh --paths-file FILE         every path listed in FILE, recursively
# guard.sh --root DIR [--prune P]…   DIR, recursively, minus each pruned subtree
set -euo pipefail

allow_list='@allowList@'
grep='@grep@' awk='@awk@' sha256sum='@sha256sum@' find='@find@' xargs='@xargs@' bash='@bash@'

declare -a roots=() prunes=()
case "${1:-}" in
  --paths-file) mapfile -t roots < "$2"; shift 2 ;;
  --root)
    roots=("$2"); shift 2
    while [ "${1:-}" = --prune ]; do prunes+=("$2"); shift 2; done ;;
  *) echo "secret-material-guard: --paths-file FILE | --root DIR [--prune P]..." >&2; exit 2 ;;
esac
[ "$#" -eq 0 ] || { echo "secret-material-guard: unexpected argument '$1'" >&2; exit 2; }

work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT

# Every file to scan, listed first, so that a subtree find cannot read is a REFUSAL, not a gap.
declare -a prune_args=()
for p in "${prunes[@]}"; do prune_args+=(-path "$p" -prune -o); done
if ! "$find" "${roots[@]}" "${prune_args[@]}" -type f -print0 > "$work/files" 2> "$work/find.err"; then
  echo "secret-material-guard: REFUSED — part of what it must scan cannot be listed:" >&2
  sed 's/^/  /' "$work/find.err" >&2
  exit 1
fi

# The candidates: any file naming either marker anywhere; the exact rule below decides. grep's own
# "no match" (1) is not a failure, an unreadable file (2) is: each batch maps the first to success.
# shellcheck disable=SC2016  # expanded by the batch's bash, not here
if ! "$xargs" -0 -r "$bash" -c '"$0" -laE "PRIVATE[ ]KEY|AGE-SECRET[-]KEY-1" -- "$@"; s=$?; [ "$s" -le 1 ]' "$grep" \
  < "$work/files" > "$work/candidates" 2> "$work/grep.err"; then
  echo "secret-material-guard: REFUSED — a file it must scan cannot be read:" >&2
  sed 's/^/  /' "$work/grep.err" >&2
  exit 1
fi
candidates() { cat "$work/candidates"; }

# Each key a candidate holds, one per line: a private-key header followed within two lines by a base64
# body line starts a key, whose following base64 lines are its continuation; an age secret key is one
# key. Only the keys go to sha256sum, one at a time; nothing of them is printed.
# shellcheck disable=SC2016  # awk program, not shell
keys_awk='
  function age(line,   t) {
    t = line
    while (match(t, /AGE-SECRET[-]KEY-1[A-Z0-9]{50,}/)) {
      print substr(t, RSTART, RLENGTH)
      t = substr(t, RSTART + RLENGTH)
    }
  }
  function flush() { if (body != "") print body; body = "" }
  { age($0) }
  body != "" {
    if ($0 ~ /^[A-Za-z0-9+\/=]+$/) { body = body $0; next }
    flush()
  }
  /BEGIN [A-Z]*[ ]?PRIVATE[ ]KEY/ { hdr = NR; next }
  hdr && NR <= hdr + 2 && /^[A-Za-z0-9+\/=]{40,}$/ { body = $0; hdr = 0; next }
  END { flush() }'

refused=0
while IFS= read -r f; do
  if ! "$awk" "$keys_awk" "$f" > "$work/keys"; then
    echo "secret-material-guard: REFUSED $f cannot be read for its keys" >&2
    refused=1
    continue
  fi
  while IFS= read -r key; do
    sum=$(printf '%s' "$key" | "$sha256sum")
    sum=${sum%% *}
    if ! "$grep" -q "^$sum " "$allow_list"; then
      echo "secret-material-guard: REFUSED $f holds private key material (key sha256 $sum)" >&2
      refused=1
    fi
  done < "$work/keys"
done < <(candidates)

if [ "$refused" = 1 ]; then
  cat >&2 <<'EOF'
secret-material-guard: the image is NOT built. A file above holds a private key or an age secret
in the clear, and nothing that holds one may be packed into a disk image. If it is a PUBLIC test or
example key of an upstream package, add its key sha256 and its path to the allow-list
(modules/nixos/secret-material-guard.d/public-test-keys.sha256), for 🛡️ to review.
EOF
  exit 1
fi
