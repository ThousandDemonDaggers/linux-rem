#!/usr/bin/env bash
set -euo pipefail

STAGE="${1:?stage directory}"
ISA="${2:?isa}"
VERSION="${3:?package version}"
RELEASE="${4:?kernel release}"
OUT="${5:?output directory}"

make_void() {
  local name="$1" payload="$2" desc="$3"
  if command -v xbps-create >/dev/null 2>&1; then
    local work props
    work="$(mktemp -d)"
    props="$(mktemp -d)"
    cp -a "$payload"/. "$work/"
    cat > "$props/props.plist" <<EOF
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
  <key>architecture</key><string>x86_64</string>
  <key>pkgname</key><string>$name</string>
  <key>pkgver</key><string>${name}-${VERSION}_1</string>
  <key>short_desc</key><string>$desc</string>
  <key>homepage</key><string>https://github.com/rem-kernel/linux-rem</string>
  <key>license</key><string>GPL-2.0-only</string>
  <key>maintainer</key><string>rem kernel build &lt;rem-kernel@local&gt;</string>
</dict>
</plist>
EOF
    xbps-create -A x86_64 -n "${name}-${VERSION}_1" -s "$desc" --compression zstd "$work"
    find . -maxdepth 1 -name "${name}-${VERSION}_1*.xbps" -exec mv {} "$OUT/" \;
    rm -rf "$work" "$props"
    return
  fi
  local archive="$OUT/${name}-${VERSION}-x86_64.void.tar.zst"
  tar --zstd -C "$payload" -cf "$archive" .
}

make_void "linux-rem-$ISA" "$STAGE/image" "rem $ISA kernel"
make_void "linux-rem-$ISA-headers" "$STAGE/headers" "rem $ISA kernel headers"
