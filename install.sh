#!/bin/sh
# jgoose installer for macOS and Linux.
#
#   ./install.sh                      # from a repo checkout: installs dist/jgoose-<ver>-<platform>.tar.gz
#   ./install.sh path/to/jgoose-*.tar.gz
#   curl -fsSL https://raw.githubusercontent.com/argonloop/jgoose/master/install.sh | sh
#                                     # downloads the latest GitHub release of $JGOOSE_REPO
#
# Environment:
#   JGOOSE_INSTALL_DIR   where the binary goes (default: ~/.local/bin)
#   JGOOSE_REPO          GitHub owner/repo for downloads (default: argonloop/jgoose)
#   JGOOSE_VERSION       release to download, e.g. 0.3.1 (default: latest)
set -eu

REPO=${JGOOSE_REPO:-argonloop/jgoose}
DEST=${JGOOSE_INSTALL_DIR:-$HOME/.local/bin}

say() { printf '%s\n' "$*"; }
die() { printf 'install.sh: %s\n' "$*" >&2; exit 1; }

case "$(uname -s)" in
    Darwin) PLAT=macos-universal ;;
    Linux)
        case "$(uname -m)" in
            x86_64|amd64) PLAT=linux-x86_64 ;;
            aarch64|arm64) PLAT=linux-arm64 ;;
            *) die "unsupported Linux CPU: $(uname -m) (x86_64 and arm64 are built)" ;;
        esac ;;
    *) die "unsupported OS: $(uname -s) (macOS and Linux only)" ;;
esac

sha256() { if command -v sha256sum >/dev/null; then sha256sum "$1"; else shasum -a 256 "$1"; fi | cut -d' ' -f1; }

TMP=$(mktemp -d)
trap 'rm -rf "$TMP"' EXIT

# 1. Find the archive: argument, local dist/, or a download.
TARBALL=""
if [ $# -gt 0 ]; then
    TARBALL=$1
    [ -f "$TARBALL" ] || die "no such file: $TARBALL"
else
    HERE=$(cd "$(dirname "$0")" 2>/dev/null && pwd || true)
    if [ -n "$HERE" ] && [ -d "$HERE/dist" ]; then
        TARBALL=$(ls -t "$HERE"/dist/jgoose-*-"$PLAT".tar.gz 2>/dev/null | head -1 || true)
    fi
fi
if [ -z "$TARBALL" ]; then
    command -v curl >/dev/null || die "curl is required to download jgoose"
    if [ -n "${JGOOSE_VERSION:-}" ]; then TAG="v$JGOOSE_VERSION"
    else
        TAG=$(curl -fsSL "https://api.github.com/repos/$REPO/releases/latest" | sed -n 's/.*"tag_name": *"\([^"]*\)".*/\1/p' | head -1)
        [ -n "$TAG" ] || die "no release found at github.com/$REPO (set JGOOSE_REPO or pass a .tar.gz)"
    fi
    NAME="jgoose-${TAG#v}-$PLAT.tar.gz"
    BASE="https://github.com/$REPO/releases/download/$TAG"
    say "Downloading $NAME ..."
    curl -fSL --progress-bar "$BASE/$NAME" -o "$TMP/$NAME" || die "download failed: $BASE/$NAME"
    if curl -fsSL "$BASE/SHA256SUMS" -o "$TMP/SHA256SUMS" 2>/dev/null; then
        want=$(grep " $NAME\$" "$TMP/SHA256SUMS" | cut -d' ' -f1)
        [ -z "$want" ] || [ "$want" = "$(sha256 "$TMP/$NAME")" ] || die "checksum mismatch for $NAME"
    fi
    TARBALL="$TMP/$NAME"
else
    # Verify and extract the same private copy of the local archive.
    LOCAL_COPY="$TMP/local.tar.gz"
    cat < "$TARBALL" > "$LOCAL_COPY" || die "could not copy archive: $TARBALL"
    SUMS="$(dirname "$TARBALL")/SHA256SUMS"
    if [ -f "$SUMS" ]; then
        want=$(grep " $(basename "$TARBALL")\$" "$SUMS" | cut -d' ' -f1)
        [ -z "$want" ] || [ "$want" = "$(sha256 "$LOCAL_COPY")" ] || die "checksum mismatch for $TARBALL"
    fi
    TARBALL="$LOCAL_COPY"
fi

# 2. Unpack and install.
tar -xzf "$TARBALL" -C "$TMP"
BIN=$(find "$TMP" -type f -name jgoose | head -1)
[ -n "$BIN" ] || die "archive has no jgoose binary"
mkdir -p "$DEST"
install -m 755 "$BIN" "$DEST/jgoose.new" 2>/dev/null || { cp "$BIN" "$DEST/jgoose.new"; chmod 755 "$DEST/jgoose.new"; }
[ "$(uname -s)" = Darwin ] && xattr -d com.apple.quarantine "$DEST/jgoose.new" 2>/dev/null || true
mv -f "$DEST/jgoose.new" "$DEST/jgoose"

VER=$("$DEST/jgoose" --version 2>/dev/null || echo "jgoose")
say "Installed $VER -> $DEST/jgoose"
case ":$PATH:" in
    *":$DEST:"*) ;;
    *) say "Note: $DEST is not on your PATH. Add this to your shell profile:"
       say "    export PATH=\"$DEST:\$PATH\"" ;;
esac
say "Set an API key (OPENROUTER_API_KEY, ANTHROPIC_API_KEY or OPENAI_API_KEY), then run: jgoose"
