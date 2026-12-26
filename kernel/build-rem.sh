#!/usr/bin/env bash
# Build the rem kernel from the latest signed CachyOS linux release.
# Packages are v2 and v3.
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
HELPER="$ROOT/kernel/lib/support.py"
MODE="${1:-build}"
ISA="${ISA:-}"
RECIPE_STAMP="v2-v3-only-1"

if [[ -z "${WORK_ROOT:-}" ]]; then
  WORK_ROOT="$ROOT/out/kernel-build"
fi

JOBS="${JOBS:-$(nproc)}"
ARCH=x86_64
CACHY_CONFIG_URL="${CACHY_CONFIG_URL:-}"
CACHY_KEYS=(
  E18447AC260021D31F3FF6C4C8A2A4774B8B63C4
  E8B9AA39F054E30E8290D492C3C4820857F654FE
  FA8F4EED8E0A3C02E087A18E886DC30D41BCA90F
)

log() { printf '==> %s\n' "$*" >&2; }
die() { printf 'error: %s\n' "$*" >&2; exit 1; }
need() { command -v "$1" >/dev/null 2>&1 || die "missing command: $1"; }

json_field() {
  python3 - "$1" "$2" <<'PY'
import json, sys
print(json.load(open(sys.argv[1], encoding="utf-8"))[sys.argv[2]])
PY
}

latest_json() {
  mkdir -p "$WORK_ROOT/reports"
  python3 "$HELPER" latest > "$WORK_ROOT/reports/latest.json"
}

load_latest() {
  if [[ ! -s "$WORK_ROOT/reports/latest.json" ]] || ! python3 - "$WORK_ROOT/reports/latest.json" <<'PY'
import json, sys
data = json.load(open(sys.argv[1], encoding="utf-8"))
raise SystemExit(0 if data.get("patches_ref") and "api.github.com" in data.get("config_url", "") else 1)
PY
  then
    latest_json
  fi
  CACHY_TAG="$(json_field "$WORK_ROOT/reports/latest.json" tag)"
  KERNEL_VERSION="$(json_field "$WORK_ROOT/reports/latest.json" version)"
  CACHY_TAGREL="$(json_field "$WORK_ROOT/reports/latest.json" tagrel)"
  PACKAGE_VERSION="$(json_field "$WORK_ROOT/reports/latest.json" package_version)"
  TARBALL_URL="$(json_field "$WORK_ROOT/reports/latest.json" tarball_url)"
  SIGNATURE_URL="$(json_field "$WORK_ROOT/reports/latest.json" signature_url)"
  TARBALL_NAME="$(json_field "$WORK_ROOT/reports/latest.json" tarball_name)"
  CACHYOS_COMMIT="$(json_field "$WORK_ROOT/reports/latest.json" cachyos_commit)"
  LINUX_CACHYOS_COMMIT="$(json_field "$WORK_ROOT/reports/latest.json" linux_cachyos_commit)"
  KERNEL_PATCHES_COMMIT="$(json_field "$WORK_ROOT/reports/latest.json" kernel_patches_commit)"
  PATCHES_BASE_URL="$(json_field "$WORK_ROOT/reports/latest.json" patches_base_url)"
  PATCHES_REF="$(json_field "$WORK_ROOT/reports/latest.json" patches_ref)"
  if [[ -z "$CACHY_CONFIG_URL" ]]; then
    CACHY_CONFIG_URL="$(json_field "$WORK_ROOT/reports/latest.json" config_url)"
  fi
}

import_cachy_keys() {
  local keydir="$WORK_ROOT/keys"
  mkdir -p "$keydir"
  if [[ ! -f "$keydir/imported" ]]; then
    log "importing CachyOS release keys"
    for key in "${CACHY_KEYS[@]}"; do
      gpg --batch --keyserver hkps://keys.openpgp.org --recv-keys "$key" >/dev/null 2>&1 || \
        gpg --batch --keyserver hkps://keyserver.ubuntu.com --recv-keys "$key" >/dev/null 2>&1 || true
      gpg --batch --list-keys "$key" >/dev/null 2>&1 || die "CachyOS key import failed: $key"
    done
    touch "$keydir/imported"
  fi
}

curl_retry() {
  local token="${GH_TOKEN:-${GITHUB_TOKEN:-}}"
  local args=(-fL --retry 12 --retry-delay 0 --retry-max-time 300)
  if [[ -n "$token" ]]; then
    args+=(-H "Authorization: Bearer $token")
  fi
  curl "${args[@]}" "$@"
}

download_github_file() {
  local url="$1"
  local dest="$2"
  local label="$3"
  curl_retry -H "Accept: application/vnd.github.raw" -o "$dest.partial" "$url" \
    || die "$label download failed: $url"
  [[ -s "$dest.partial" ]] || die "$label is empty: $url"
  mv "$dest.partial" "$dest"
}

download_patch() {
  local path="$1"
  local dest="$2"
  download_github_file \
    "$PATCHES_BASE_URL/$path?ref=$PATCHES_REF" \
    "$dest" \
    "CachyOS patch"
}

download_required_patches() {
  local series="$1"
  local dest="$WORK_ROOT/downloads/patches-$series"
  mkdir -p "$dest"
  download_patch "sched/0001-bore-cachy.patch" "$dest/0001-bore-cachy.patch"
  download_patch "misc/0001-acpi-call.patch" "$dest/0001-acpi-call.patch"
}

stage_patches() {
  local series="$1"
  local staged="$WORK_ROOT/patches-$series-$PKG"
  local bore_dir="$WORK_ROOT/downloads/patches-$series"
  rm -rf "$staged"
  mkdir -p "$staged"
  download_required_patches "$series"
  python3 "$HELPER" select-bore \
    --series "$series" \
    --cachy-patch "$bore_dir/0001-bore-cachy.patch" \
    --tree "$TREE" \
    --output "$bore_dir/0001-bore.patch" \
    --report "$WORK_ROOT/reports/bore-$PKG.json"
  cp "$bore_dir/0001-bore.patch" "$staged/"
  cp "$WORK_ROOT/downloads/patches-$series/0001-acpi-call.patch" "$staged/"
  local extra
  for extra in "$ROOT/kernel/patches"/*.patch; do
    [[ -f "$extra" ]] || continue
    cp "$extra" "$staged/"
  done
}

download_source() {
  local dest="$WORK_ROOT/downloads/$TARBALL_NAME"
  local sig="$WORK_ROOT/downloads/$TARBALL_NAME.asc"
  mkdir -p "$WORK_ROOT/downloads"
  if [[ ! -f "$dest" ]]; then
    log "downloading $TARBALL_NAME"
    curl_retry -o "$dest.partial" "$TARBALL_URL"
    mv "$dest.partial" "$dest"
  fi
  curl_retry -o "$sig" "$SIGNATURE_URL"
  import_cachy_keys
  if ! gpg --batch --verify "$sig" "$dest"; then
    die "CachyOS signature verification failed for $TARBALL_NAME"
  fi
}

download_base_config() {
  local dest="$WORK_ROOT/downloads/base.config"
  mkdir -p "$WORK_ROOT/downloads"
  download_github_file "$CACHY_CONFIG_URL" "$dest" "CachyOS config"
}

extract_tree() {
  TREE="$WORK_ROOT/src/${CACHY_TAG}-${PKG}"
  if [[ -d "$TREE" && -f "$TREE/.rem-prepared" && "$(cat "$TREE/.rem-prepared")" == "$RECIPE_STAMP" ]]; then
    log "reusing prepared tree $TREE"
    return
  fi
  chmod -R u+w "$TREE" "$WORK_ROOT/src/$CACHY_TAG" 2>/dev/null || true
  rm -rf "$TREE" "$WORK_ROOT/src/$CACHY_TAG"
  mkdir -p "$WORK_ROOT/src"
  tar -C "$WORK_ROOT/src" -xf "$WORK_ROOT/downloads/$TARBALL_NAME"
  [[ -d "$WORK_ROOT/src/$CACHY_TAG" ]] || die "kernel tree $CACHY_TAG was not extracted"
  mv "$WORK_ROOT/src/$CACHY_TAG" "$TREE"
  git -C "$TREE" init -q
  git -C "$TREE" add -A
  git -C "$TREE" -c user.name=rem-kernel -c user.email=rem-kernel@local commit -q -m "$CACHY_TAG"
}

require_target() {
  case "$ISA" in
    v2|v3) ;;
    *) die "set ISA=v2 or ISA=v3" ;;
  esac
  PKG="$ISA"
  LOCALVERSION_SUFFIX="-rem-${PKG}"
  MARCH="x86-64-${ISA}"
  ISA_LEVEL="${ISA#v}"
}

align_clang_with_rustc() {
  local llvm major tool
  llvm="$(rustc -vV 2>/dev/null | awk '/LLVM version:/ { print $3 }')"
  major="${llvm%%.*}"
  [[ -n "$major" ]] || return 0
  command -v "clang-$major" >/dev/null 2>&1 || return 0
  command -v "ld.lld-$major" >/dev/null 2>&1 || return 0
  mkdir -p "$WORK_ROOT/toolchain-bin"
  ln -sfn "$(command -v "clang-$major")" "$WORK_ROOT/toolchain-bin/clang"
  ln -sfn "$(command -v "ld.lld-$major")" "$WORK_ROOT/toolchain-bin/ld.lld"
  for tool in llvm-ar llvm-nm llvm-objcopy llvm-objdump llvm-strip llvm-readelf llvm-link; do
    if command -v "$tool-$major" >/dev/null 2>&1; then
      ln -sfn "$(command -v "$tool-$major")" "$WORK_ROOT/toolchain-bin/$tool"
    fi
  done
  export PATH="$WORK_ROOT/toolchain-bin:$PATH"
  log "using clang $major to match rustc LLVM $llvm"
}

choose_toolchain() {
  if [[ "${REM_COMPILER:-}" == gcc ]]; then
    die "Rust Binder needs a Clang build"
  fi
  if command -v clang >/dev/null 2>&1 && command -v ld.lld >/dev/null 2>&1; then
    LLVM=1
    CC_BIN=clang
  else
    die "clang and ld.lld are required"
  fi
}

kmake() {
  local args=(ARCH="$ARCH" LOCALVERSION="$LOCALVERSION_SUFFIX")
  if [[ "${LLVM:-}" == 1 ]]; then
    args+=(LLVM=1 LLVM_IAS=1)
  fi
  make -C "$TREE" "${args[@]}" "$@"
}

require_rust() {
  need rustc
  need bindgen
  align_clang_with_rustc
  kmake rustavailable || die "Rust toolchain is not usable for this kernel"
}

apply_config() {
  local merged="$WORK_ROOT/reports/config-$PKG.merged"
  local series
  series="$(json_field "$WORK_ROOT/reports/latest.json" series)"
  python3 "$HELPER" merge-config \
    --base "$WORK_ROOT/downloads/base.config" \
    --fragment "$ROOT/kernel/config/rem.fragment" \
    --output "$merged"
  cp "$merged" "$TREE/.config"
  kmake olddefconfig
  # Keep the ISA level after olddefconfig. CachyOS trees still expose this symbol.
  if grep -q '^CONFIG_X86_64_VERSION=' "$TREE/.config" || grep -q 'X86_64_VERSION' "$TREE/arch/x86/Kconfig.cpu" 2>/dev/null; then
    "$TREE/scripts/config" --file "$TREE/.config" -d X86_NATIVE_CPU -e GENERIC_CPU --set-val X86_64_VERSION "$ISA_LEVEL" || true
  fi
  "$TREE/scripts/config" --file "$TREE/.config" \
    -d CC_OPTIMIZE_FOR_PERFORMANCE_O3 \
    -e CC_OPTIMIZE_FOR_PERFORMANCE \
    -d AUTOFDO_CLANG \
    -d PROPELLER_CLANG \
    -e CACHY -e DEBUG_INFO -e DEBUG_INFO_BTF \
    -e SCHED_BORE -e SCHED_CLASS_EXT \
    -e HZ_1000 --set-val HZ 1000 \
    -e PREEMPT -e PREEMPT_DYNAMIC -d PREEMPT_RT \
    -m TCP_CONG_BBR3 -e DEFAULT_CUBIC --set-str DEFAULT_TCP_CONG cubic \
    -e PCI_ACS_OVERRIDE \
    -e RUST -e ANDROID_BINDER_IPC_RUST \
    --set-str ANDROID_BINDER_DEVICES "binder,hwbinder,vndbinder" \
    -m ACPI_CALL \
    -d DEBUG_INFO_COMPRESSED_NONE -e DEBUG_INFO_COMPRESSED_ZSTD
  if [[ "${LLVM:-}" == 1 ]]; then
    "$TREE/scripts/config" --file "$TREE/.config" -d LTO_NONE -e LTO_CLANG_THIN -d LTO_CLANG_THIN_DIST -d LTO_CLANG_FULL
  else
    "$TREE/scripts/config" --file "$TREE/.config" -e LTO_NONE -d LTO_CLANG_THIN -d LTO_CLANG_THIN_DIST -d LTO_CLANG_FULL
  fi
  kmake olddefconfig
  python3 "$HELPER" verify-config --config "$TREE/.config" --isa "$ISA"
  mkdir -p "$WORK_ROOT/reports"
  cp "$WORK_ROOT/downloads/patches-$series/0001-bore.patch" \
    "$WORK_ROOT/reports/0001-bore.patch"
  cp "$WORK_ROOT/downloads/patches-$series/0001-acpi-call.patch" \
    "$WORK_ROOT/reports/0001-acpi-call.patch"
  cp "$ROOT/kernel/patches/0002-vmscan-direct-reclaim.patch" \
    "$WORK_ROOT/reports/0002-vmscan-direct-reclaim.patch"
  cp "$TREE/.config" "$WORK_ROOT/reports/config-rem-$PKG"
}

prepare() {
  require_target
  need git
  need curl
  need python3
  need tar
  need gpg
  need sha256sum
  need make
  need gcc
  need pahole
  mkdir -p "$WORK_ROOT/reports"
  load_latest
  download_source
  download_base_config
  extract_tree
  stage_patches "$(json_field "$WORK_ROOT/reports/latest.json" series)"
  python3 "$HELPER" apply --tree "$TREE" --patches "$WORK_ROOT/patches-$(json_field "$WORK_ROOT/reports/latest.json" series)-$PKG" \
    --report "$WORK_ROOT/reports/patch-$CACHY_TAG-$PKG.json"
  choose_toolchain
  require_rust
  apply_config
  KERNELRELEASE="$(kmake -s kernelrelease)"
  printf '%s\n' "$RECIPE_STAMP" > "$TREE/.rem-prepared"
  local series config_sha bore_sha acpi_sha vmscan_sha
  local bore_source bore_version pikaos_commit
  series="$(json_field "$WORK_ROOT/reports/latest.json" series)"
  config_sha="$(sha256sum "$WORK_ROOT/downloads/base.config" | awk '{ print $1 }')"
  bore_sha="$(sha256sum "$WORK_ROOT/downloads/patches-$series/0001-bore.patch" | awk '{ print $1 }')"
  acpi_sha="$(sha256sum "$WORK_ROOT/downloads/patches-$series/0001-acpi-call.patch" | awk '{ print $1 }')"
  vmscan_sha="$(sha256sum "$ROOT/kernel/patches/0002-vmscan-direct-reclaim.patch" | awk '{ print $1 }')"
  bore_source="$(json_field "$WORK_ROOT/reports/bore-$PKG.json" source)"
  bore_version="$(json_field "$WORK_ROOT/reports/bore-$PKG.json" version)"
  pikaos_commit="$(json_field "$WORK_ROOT/reports/bore-$PKG.json" pikaos_commit)"
  cat > "$WORK_ROOT/reports/manifest-$PKG.json" <<EOF
{
  "cachyos_tag": "$CACHY_TAG",
  "cachyos_commit": "$CACHYOS_COMMIT",
  "linux_cachyos_commit": "$LINUX_CACHYOS_COMMIT",
  "kernel_patches_commit": "$KERNEL_PATCHES_COMMIT",
  "kernel_version": "$KERNEL_VERSION",
  "package_version": "$PACKAGE_VERSION",
  "isa": "$ISA",
  "package": "$PKG",
  "kernel_release": "$KERNELRELEASE",
  "compiler": "$CC_BIN",
  "config_sha256": "$config_sha",
  "bore_source": "$bore_source",
  "bore_version": "$bore_version",
  "pikaos_commit": "$pikaos_commit",
  "bore_sha256": "$bore_sha",
  "acpi_call_sha256": "$acpi_sha",
  "vmscan_sha256": "$vmscan_sha",
  "tree": "$TREE"
}
EOF
  log "prepared $KERNELRELEASE from $CACHY_TAG with $CC_BIN"
}

build() {
  prepare
  need clang
  need ld.lld
  log "building $KERNELRELEASE with $JOBS jobs"
  export KCFLAGS="${KCFLAGS:-} -march=${MARCH}"
  export KCPPFLAGS="${KCPPFLAGS:-} -march=${MARCH}"
  kmake -j"$JOBS" bzImage modules
  log "disk after compile"
  df -h "$WORK_ROOT" >&2 || true
  du -sh "$TREE" >&2 || true
  package
}

install_modules() {
  local dest="$1"
  kmake INSTALL_MOD_PATH="$dest" INSTALL_MOD_STRIP=1 modules_install
  rm -f "$dest/lib/modules/$KERNELRELEASE/build" "$dest/lib/modules/$KERNELRELEASE/source"
  # Debian and the other formats look up the headers tree from this symlink.
  # The Arch packager moves the modules to /usr/lib/modules and keeps the link.
  ln -s "/usr/src/linux-headers-$KERNELRELEASE" "$dest/lib/modules/$KERNELRELEASE/build"
}

copy_headers_tree() {
  local headers="$1"
  mkdir -p "$headers"
  # Ship the files needed to build external modules, not the object tree.
  # Copying the full build tree filled the GitHub runner during packaging.
  # install-extmod-build expects the variables that the kernel Makefile exports.
  (
    cd "$TREE"
    export srctree="$(cd "$TREE" && pwd)" ARCH="$ARCH" SRCARCH=x86
    export CC="$CC_BIN" HOSTCC="${HOSTCC:-gcc}" MAKE=make
    scripts/package/install-extmod-build "$headers"
  )
  cp "$TREE/.config" "$headers/.config"
  cp "$TREE/Module.symvers" "$headers/Module.symvers"
}

package() {
  local release="$KERNELRELEASE"
  local stage="$WORK_ROOT/pkg/$release"
  local out="$WORK_ROOT/artifacts"
  rm -rf "$stage"
  mkdir -p "$stage/image/boot" "$stage/headers/usr/src" "$out"
  install_modules "$stage/image"
  cp "$TREE/arch/x86/boot/bzImage" "$stage/image/boot/vmlinuz-$release"
  cp "$TREE/System.map" "$stage/image/boot/System.map-$release"
  cp "$TREE/.config" "$stage/image/boot/config-$release"
  local headers="$stage/headers/usr/src/linux-headers-$release"
  copy_headers_tree "$headers"
  # The headers package ships the module build tree under /usr/src.
  # The staged packages no longer need the object files. Free that space
  # before the packagers copy the payloads.
  kmake clean
  log "disk after staging packages"
  df -h "$WORK_ROOT" >&2 || true
  du -sh "$stage" >&2 || true

  "$ROOT/kernel/pack/deb.sh" "$stage" "$PKG" "$PACKAGE_VERSION" "$release" "$out"
  "$ROOT/kernel/pack/rpm.sh" "$stage" "$PKG" "$PACKAGE_VERSION" "$release" "$out"
  "$ROOT/kernel/pack/arch.sh" "$stage" "$PKG" "$PACKAGE_VERSION" "$release" "$out"
  "$ROOT/kernel/pack/alpine.sh" "$stage" "$PKG" "$PACKAGE_VERSION" "$release" "$out"
  "$ROOT/kernel/pack/slackware.sh" "$stage" "$PKG" "$PACKAGE_VERSION" "$release" "$out"
  "$ROOT/kernel/pack/void.sh" "$stage" "$PKG" "$PACKAGE_VERSION" "$release" "$out"
  "$ROOT/kernel/pack/gentoo.sh" "$TREE" "$PKG" "$PACKAGE_VERSION" "$release" "$out"
  (
    cd "$out"
    sha256sum ./* > SHA256SUMS
  )
  log "packages written to $out"
}

latest() {
  need python3
  latest_json
  load_latest
  printf '%s\n' "$PACKAGE_VERSION"
}

case "$MODE" in
  latest)
    latest
    ;;
  prepare)
    prepare
    ;;
  build)
    build
    ;;
  *)
    die "usage: ISA=v2|v3 $0 [latest|prepare|build]"
    ;;
esac
