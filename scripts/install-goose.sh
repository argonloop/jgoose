#!/bin/sh
# Installs a released Goose compiler (github.com/aardappel/goose) for CI.
# Usage: scripts/install-goose.sh [version] [dest]   (default: $GOOSE_VERSION or v2026.6, $HOME/goose-toolchain)
# Prints the directory to put on PATH (also appended to $GITHUB_PATH when set).
set -eu
VER=${1:-${GOOSE_VERSION:-v2026.6}}
DEST=${2:-$HOME/goose-toolchain}
case "$(uname -s)-$(uname -m)" in
    Linux-x86_64)  PLAT=linux-x64 ;;
    Darwin-arm64)  PLAT=macos-arm64 ;;
    Darwin-x86_64) PLAT=macos-x64 ;;
    *) echo "install-goose.sh: no Goose release for $(uname -s) $(uname -m)" >&2; exit 1 ;;
esac
NAME="goose-$VER-$PLAT.tar.gz"
BASE="https://github.com/aardappel/goose/releases/download/$VER"
TMP=$(mktemp -d)
curl -fsSL "$BASE/$NAME" -o "$TMP/$NAME"
curl -fsSL "$BASE/SHA256SUMS" -o "$TMP/SHA256SUMS"
want=$(grep " $NAME\$" "$TMP/SHA256SUMS" | cut -d' ' -f1)
got=$(if command -v sha256sum >/dev/null; then sha256sum "$TMP/$NAME"; else shasum -a 256 "$TMP/$NAME"; fi | cut -d' ' -f1)
[ -n "$want" ] && [ "$want" = "$got" ] || { echo "install-goose.sh: checksum mismatch for $NAME" >&2; exit 1; }
mkdir -p "$DEST"
tar -xzf "$TMP/$NAME" -C "$DEST"
rm -rf "$TMP"
DIR="$DEST/goose-$VER-$PLAT"
[ -x "$DIR/goose" ] || { echo "install-goose.sh: $DIR/goose missing" >&2; exit 1; }
[ -n "${GITHUB_PATH:-}" ] && echo "$DIR" >> "$GITHUB_PATH"
echo "$DIR"
