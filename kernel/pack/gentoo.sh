#!/usr/bin/env bash
set -euo pipefail

TREE="${1:?kernel tree}"
ISA="${2:?isa}"
VERSION="${3:?package version}"
RELEASE="${4:?kernel release}"
OUT="${5:?output directory}"

work="$(mktemp -d)"
pkg="sys-kernel/rem-kernel-${ISA}"
mkdir -p "$work/$pkg" "$work/config"
cp "$TREE/.config" "$work/config/config-rem-$ISA"
cat > "$work/$pkg/rem-kernel-${ISA}-${VERSION}.ebuild" <<EOF
# Copyright 2026 rem kernel
# Distributed under the terms of the GNU General Public License v2

EAPI=8
inherit kernel-build

DESCRIPTION="rem ${ISA} kernel"
HOMEPAGE="https://github.com/rem-kernel/linux-rem"
SRC_URI="https://github.com/CachyOS/linux/releases/download/cachyos-${VERSION%-*}/cachyos-${VERSION%-*}-${VERSION##*-}.tar.gz -> \${P}.tar.gz"
S="\${WORKDIR}/cachyos-${VERSION%-*}-${VERSION##*-}"
LICENSE="GPL-2"
KEYWORDS="~amd64"

src_prepare() {
	default
	cp "\${FILESDIR}/config-rem-${ISA}" .config || true
}
EOF
cp "$work/config/config-rem-$ISA" "$work/$pkg/config-rem-$ISA"
tar --xz -C "$work" -cf "$OUT/rem-kernel-${ISA}-${VERSION}-gentoo.tar.xz" .
rm -rf "$work"
