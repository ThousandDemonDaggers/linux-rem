#!/usr/bin/env bash
set -euo pipefail

STAGE="${1:?stage directory}"
ISA="${2:?isa}"
VERSION="${3:?package version}"
RELEASE="${4:?kernel release}"
OUT="${5:?output directory}"

make_pkg() {
  local name="$1" payload="$2" desc="$3"
  local work
  work="$(mktemp -d)"
  cp -a "$payload"/. "$work/"
  # Arch kernels live under /usr/lib/modules and /boot.
  if [[ -d "$work/lib/modules" ]]; then
    mkdir -p "$work/usr/lib"
    rm -rf "$work/usr/lib/modules"
    mv "$work/lib/modules" "$work/usr/lib/modules"
    rm -rf "$work/lib"
  fi
  local size
  size="$(du -sb "$work" | awk '{print $1}')"
  cat > "$work/.PKGINFO" <<EOF
pkgname = $name
pkgbase = $name
pkgver = ${VERSION}-1
pkgdesc = $desc
url = https://github.com/rem-kernel/linux-rem
builddate = $(date +%s)
packager = rem kernel build <rem-kernel@local>
size = $size
arch = x86_64
license = GPL2
EOF
  (
    cd "$work"
    tar --zstd -cf "$OUT/${name}-${VERSION}-1-x86_64.pkg.tar.zst" .PKGINFO *
  )
  rm -rf "$work"
}

make_pkg "linux-rem-$ISA" "$STAGE/image" "rem $ISA kernel"
make_pkg "linux-rem-$ISA-headers" "$STAGE/headers" "rem $ISA kernel headers"
