#!/usr/bin/env bash
set -euo pipefail

STAGE="${1:?stage directory}"
ISA="${2:?isa}"
VERSION="${3:?package version}"
RELEASE="${4:?kernel release}"
OUT="${5:?output directory}"

make_txz() {
  local name="$1" payload="$2"
  local work
  work="$(mktemp -d)"
  cp -a "$payload"/. "$work/"
  mkdir -p "$work/install"
  cat > "$work/install/slack-desc" <<EOF
$name: $name (rem $ISA kernel)
$name:
$name: Kernel rem $ISA built from the signed CachyOS linux release.
$name:
EOF
  (
    cd "$work"
    tar --xz -cf "$OUT/${name}-${VERSION}-x86_64-1.txz" .
  )
  rm -rf "$work"
}

make_txz "kernel-rem-$ISA" "$STAGE/image"
make_txz "kernel-headers-rem-$ISA" "$STAGE/headers"
