#!/usr/bin/env bash
set -euo pipefail

STAGE="${1:?stage directory}"
ISA="${2:?isa}"
VERSION="${3:?package version}"
RELEASE="${4:?kernel release}"
OUT="${5:?output directory}"

make_apk() {
  local name="$1" payload="$2" desc="$3"
  local work
  work="$(mktemp -d)"
  mkdir -p "$work/data"
  cp -a "$payload"/. "$work/data/"
  local size
  size="$(du -sb "$work/data" | awk '{print $1}')"
  cat > "$work/data/.PKGINFO" <<EOF
pkgname = $name
pkgver = ${VERSION}-r0
pkgdesc = $desc
url = https://github.com/rem-kernel/linux-rem
builddate = $(date +%s)
packager = rem kernel build <rem-kernel@local>
size = $size
arch = x86_64
license = GPL-2.0-only
EOF
  (
    cd "$work/data"
    tar -czf "$OUT/${name}-${VERSION}-r0.apk" .PKGINFO *
  )
  rm -rf "$work"
}

make_apk "linux-rem-$ISA" "$STAGE/image" "rem $ISA kernel"
make_apk "linux-rem-$ISA-headers" "$STAGE/headers" "rem $ISA kernel headers"
