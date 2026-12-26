#!/usr/bin/env bash
# Build a flat apt repository from the rem kernel packages.
set -euo pipefail

ARTIFACTS="${1:?artifact directory}"
OUT="${2:?output directory}"
KEY_ID="${APT_SIGNING_KEY:-}"

rm -rf "$OUT"
mkdir -p "$OUT"

version=""
for isa in v2 v3; do
  image="$(echo "$ARTIFACTS"/linux-image-rem-${isa}_*_amd64.deb)"
  headers="$(echo "$ARTIFACTS"/linux-headers-rem-${isa}_*_amd64.deb)"
  [[ -f "$image" ]] || { echo "missing package: linux-image-rem-${isa}" >&2; exit 1; }
  [[ -f "$headers" ]] || { echo "missing package: linux-headers-rem-${isa}" >&2; exit 1; }
  cp "$image" "$headers" "$OUT/"
  if [[ -z "$version" ]]; then
    version="$(dpkg-deb -f "$image" Version)"
  fi
done

for isa in v2 v3; do
  meta="$(mktemp -d)"
  mkdir -p "$meta/DEBIAN"
  cat > "$meta/DEBIAN/control" <<EOF
Package: linux-rem-$isa
Version: $version
Architecture: amd64
Maintainer: rem kernel build <rem-kernel@local>
Section: kernel
Priority: optional
Depends: linux-image-rem-$isa (= $version), linux-headers-rem-$isa (= $version)
Description: rem $isa kernel
 Installs the rem $isa kernel image, modules, and headers.
EOF
  dpkg-deb --root-owner-group --build "$meta" "$OUT/linux-rem-${isa}_${version}_amd64.deb" >/dev/null
  rm -rf "$meta"
done

(
  cd "$OUT"
  dpkg-scanpackages --multiversion . /dev/null > Packages
  gzip -9c Packages > Packages.gz
  apt-ftparchive release . > Release
)

if [[ -n "$KEY_ID" ]]; then
  gpg --batch --yes --default-key "$KEY_ID" --detach-sign --armor -o "$OUT/Release.gpg" "$OUT/Release"
  gpg --batch --yes --default-key "$KEY_ID" --clearsign -o "$OUT/InRelease" "$OUT/Release"
fi

echo "apt repository written to $OUT for $version"
