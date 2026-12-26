#!/bin/sh
# Add the rem kernel apt repository.
set -eu

REPO="${1:-}"
ISA="${2:-}"
if [ -z "$REPO" ] || [ -z "$ISA" ]; then
  echo "usage: add-repo.sh OWNER/REPO v2|v3" >&2
  exit 1
fi

case "$ISA" in
  v2|v3) ;;
  *)
    echo "package must be v2 or v3" >&2
    exit 1
    ;;
esac

KEY_URL="https://github.com/${REPO}/releases/download/packages/rem-kernel-archive-key.asc"
LIST="/etc/apt/sources.list.d/rem-kernel.list"
KEYRING="/usr/share/keyrings/rem-kernel-archive-keyring.gpg"

if [ "$(id -u)" -ne 0 ]; then
  echo "run as root" >&2
  exit 1
fi

if command -v curl >/dev/null 2>&1; then
  curl -fsSL "$KEY_URL" | gpg --dearmor --yes -o "$KEYRING"
elif command -v wget >/dev/null 2>&1; then
  wget -qO- "$KEY_URL" | gpg --dearmor --yes -o "$KEYRING"
else
  echo "curl or wget is required" >&2
  exit 1
fi
printf 'deb [signed-by=%s] https://github.com/%s/releases/download/packages ./\n' "$KEYRING" "$REPO" > "$LIST"
apt-get update
echo "repository added. Install with: apt-get install linux-rem-${ISA}"
