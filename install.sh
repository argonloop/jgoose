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

sha256() {
    if command -v sha256sum >/dev/null; then sha256sum; else shasum -a 256; fi
}

TMP=$(mktemp -d)
trap 'rm -rf "$TMP"' EXIT
ARCHIVE="$TMP/archive.tar.gz"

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
    curl -fSL --progress-bar "$BASE/$NAME" -o "$ARCHIVE" || die "download failed: $BASE/$NAME"
    SUMS="$TMP/SHA256SUMS"
    curl -fsSL "$BASE/SHA256SUMS" -o "$SUMS" || die "download failed: $BASE/SHA256SUMS"
else
    NAME=${TARBALL##*/}
    case "$TARBALL" in
        */*) SUMS="${TARBALL%/*}/SHA256SUMS" ;;
        *) SUMS=./SHA256SUMS ;;
    esac
    # Verify and extract the same private copy, even if the source path changes.
    cat < "$TARBALL" > "$ARCHIVE" || die "could not copy archive: $TARBALL"
fi
[ -f "$SUMS" ] && [ -r "$SUMS" ] || die "checksum manifest missing or unreadable: $SUMS"

# sha256sum and shasum write a digest, a space, a mode marker, and the filename.
want=$(LC_ALL=C ARCHIVE_NAME="$NAME" awk '
    {
        sep = index($0, " ")
        marker = substr($0, sep + 1, 1)
        if (sep && (marker == " " || marker == "*") &&
            substr($0, sep + 2) == ENVIRON["ARCHIVE_NAME"]) {
            count++
            digest = substr($0, 1, sep - 1)
        }
    }
    END {
        if (count != 1 || length(digest) != 64 || digest ~ /[^0-9A-Fa-f]/) exit 1
        print tolower(digest)
    }
' < "$SUMS") || die "expected exactly one valid SHA-256 entry for $NAME in $SUMS"
got=$(sha256 < "$ARCHIVE") || die "could not compute SHA-256 for $NAME"
[ "$want" = "${got%% *}" ] || die "checksum mismatch for $NAME"

# 2. Unpack and install.
tar -xzf "$ARCHIVE" -C "$TMP"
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
