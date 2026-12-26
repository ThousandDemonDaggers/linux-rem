#!/usr/bin/env bash
set -euo pipefail

STAGE="${1:?stage directory}"
ISA="${2:?isa}"
VERSION="${3:?package version}"
RELEASE="${4:?kernel release}"
OUT="${5:?output directory}"

if ! command -v rpmbuild >/dev/null 2>&1; then
  echo "rpmbuild missing; skipping rpm packages for rem-$ISA" >&2
  exit 0
fi

TOP="$(mktemp -d)"
mkdir -p "$TOP"/{BUILD,RPMS,SOURCES,SPECS,SRPMS}
RPMVER="${VERSION//-/_}"

make_rpm() {
  local name="$1" payload="$2" summary="$3"
  local spec="$TOP/SPECS/${name}.spec"
  cat > "$spec" <<EOF
Name: $name
Version: $RPMVER
Release: 1
Summary: $summary
License: GPL-2.0-only
BuildArch: x86_64
AutoReqProv: no
%description
$summary
%install
mkdir -p %{buildroot}
cp -a "$payload"/. %{buildroot}/
%files
/
%post
if [ "$name" = "kernel-rem-$ISA" ]; then
  depmod -a $RELEASE || true
  if command -v dracut >/dev/null 2>&1; then
    dracut --force /boot/initramfs-$RELEASE.img $RELEASE || true
  fi
fi
%postun
if [ "$name" = "kernel-rem-$ISA" ]; then
  if [ "\$1" -eq 0 ] || [ "\$1" -eq 1 ]; then
    rm -f /boot/initramfs-$RELEASE.img
  fi
fi
EOF
  rpmbuild --define "_topdir $TOP" --define "_build_id_links none" -bb "$spec" >/dev/null
}

make_rpm "kernel-rem-$ISA" "$STAGE/image" "rem $ISA kernel image and modules"
make_rpm "kernel-headers-rem-$ISA" "$STAGE/headers" "rem $ISA kernel headers"
find "$TOP/RPMS" -name '*.rpm' -exec cp {} "$OUT/" \;
rm -rf "$TOP"
