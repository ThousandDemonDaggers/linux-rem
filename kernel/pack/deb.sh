#!/usr/bin/env bash
set -euo pipefail

STAGE="${1:?stage directory}"
ISA="${2:?isa}"
VERSION="${3:?package version}"
RELEASE="${4:?kernel release}"
OUT="${5:?output directory}"

write_deb() {
  local root="$1" name="$2" description="$3"
  mkdir -p "$root/DEBIAN"
  cat > "$root/DEBIAN/control" <<EOF
Package: $name
Version: $VERSION
Architecture: amd64
Maintainer: rem kernel build <rem-kernel@local>
Section: kernel
Priority: optional
Depends: kmod, initramfs-tools
Description: $description
 Built from the signed CachyOS linux release with the rem recipe.
EOF
  if [[ "$name" == linux-headers-rem-$ISA ]]; then
    sed -i '/^Depends:/d' "$root/DEBIAN/control"
  fi
  if [[ "$name" == linux-image-rem-$ISA ]]; then
    cat > "$root/DEBIAN/postinst" <<EOF
#!/bin/sh
set -e
version=$RELEASE
depmod -a "\$version"
if command -v update-initramfs >/dev/null 2>&1; then
  if [ ! -f "/boot/initrd.img-\$version" ]; then
    update-initramfs -c -k "\$version"
  else
    update-initramfs -u -k "\$version"
  fi
fi
if command -v update-grub >/dev/null 2>&1; then
  update-grub
fi
exit 0
EOF
    chmod 755 "$root/DEBIAN/postinst"
    cat > "$root/DEBIAN/postrm" <<EOF
#!/bin/sh
set -e
version=$RELEASE
case "\$1" in
  remove|purge|upgrade)
    if command -v update-initramfs >/dev/null 2>&1; then
      update-initramfs -d -k "\$version" || true
    fi
    rm -f "/boot/initrd.img-\$version"
    if command -v update-grub >/dev/null 2>&1; then
      update-grub || true
    fi
    ;;
esac
exit 0
EOF
    chmod 755 "$root/DEBIAN/postrm"
  fi
  dpkg-deb --root-owner-group --build "$root" "$OUT/${name}_${VERSION}_amd64.deb" >/dev/null
}

write_deb "$STAGE/image" "linux-image-rem-$ISA" "rem $ISA kernel image and modules"
write_deb "$STAGE/headers" "linux-headers-rem-$ISA" "rem $ISA kernel headers"
