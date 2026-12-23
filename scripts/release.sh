#!/bin/sh
# Builds release binaries into dist/:
#   jgoose-<ver>-macos-universal.tar.gz   (arm64 + x86_64, static OpenSSL 3.5 + libcurl)
#   jgoose-<ver>-linux-x86_64.tar.gz      (static, musl, no runtime dependencies)
#   jgoose-<ver>-linux-arm64.tar.gz       (static, musl, no runtime dependencies)
# plus SHA256SUMS. Needs: goose, Xcode command line tools (macOS part), docker (Linux part).
# Usage: scripts/release.sh [macos] [linux]   (default: both)
set -eu
cd "$(dirname "$0")/.."
ROOT=$(pwd)
VER=$(sed -n 's/^let VERSION: const u8\[:\] = "\([^"]*\)".*/\1/p' src/types.goose)
[ -n "$VER" ] || { echo "cannot read version from src/types.goose" >&2; exit 1; }
TARGETS=${*:-macos linux}
B="$ROOT/build/release"
D="$ROOT/dist"
rm -rf "$B"; mkdir -p "$B" "$D"

# 1. One portable C file (program + Goose runtime), next to the native shim.
echo "== goose -> C (v$VER)"
goose -o "$B/jgoose.c" jgoose.goose --standalone
sed -i.bak 's|#include ".*native/shim.h"|#include "shim.h"|; s|#include ".*native/pqcrypto.h"|#include "pqcrypto.h"|' "$B/jgoose.c" && rm -f "$B/jgoose.c.bak"
cp native/shim.h native/anchor.c native/pqcrypto.h native/pqcrypto.c "$B/"

pack() {  # pack <name> <binary>
    dir="$B/$1"; mkdir -p "$dir"
    cp "$2" "$dir/jgoose"; chmod 755 "$dir/jgoose"
    cp README.md LICENSE "$dir/" 2>/dev/null || cp README.md "$dir/"
    COPYFILE_DISABLE=1 tar --no-xattrs --no-mac-metadata -C "$B" -czf "$D/$1.tar.gz" "$1" 2>/dev/null || tar -C "$B" -czf "$D/$1.tar.gz" "$1"
    echo "   -> dist/$1.tar.gz"
}

# What is linked into every binary, for the SBOM: the Goose runtime comes with the compiler.
GOOSE_VER=${GOOSE_VERSION:-$(goose --version 2>/dev/null | head -1)}
sbom() {  # sbom <name>, the components on stdin
    { echo "goose-runtime ${GOOSE_VER:-unknown}"; cat; } | scripts/sbom.sh "$VER" "$1" > "$D/$1.sbom.json"
    echo "   -> dist/$1.sbom.json"
}

for t in $TARGETS; do
case $t in
macos)
    echo "== macOS universal"
    # static OpenSSL >= 3.5 + libcurl (X25519MLKEM768 key exchange), see scripts/build-tls-deps.sh
    scripts/build-tls-deps.sh arm64 x86_64
    for arch in arm64 x86_64; do
        T="$ROOT/build/tlsdeps/$arch"
        cc -O2 -arch $arch -mmacosx-version-min=12.0 -w -DCURL_STATICLIB -I"$T/include" "$B/jgoose.c" "$B/anchor.c" "$B/pqcrypto.c" \
            -o "$B/jgoose-$arch" "$T/lib/libcurl.a" "$T/lib/libssl.a" "$T/lib/libcrypto.a" -lz -lm -pthread \
            -framework CoreFoundation -framework CoreServices -framework SystemConfiguration -framework Security
        if otool -L "$B/jgoose-$arch" | grep -Eq 'libcurl|libssl|libcrypto'; then
            echo "jgoose-$arch links a dynamic curl/ssl library" >&2; exit 1
        fi
    done
    lipo -create "$B/jgoose-arm64" "$B/jgoose-x86_64" -output "$B/jgoose-macos"
    pack "jgoose-$VER-macos-universal" "$B/jgoose-macos"
    sed -n 's/^OPENSSL_VER=\(.*\)/openssl \1/p; s/^CURL_VER=\(.*\)/curl \1/p' scripts/build-tls-deps.sh | sbom "jgoose-$VER-macos-universal"
    ;;
linux)
    for p in amd64:x86_64 arm64:arm64; do
        plat=${p%%:*}; name=${p##*:}
        echo "== Linux $name (static, docker --platform linux/$plat)"
        docker run --rm --platform "linux/$plat" -v "$B:/src" -w /src alpine:3.23 sh -ec '
            apk add -q build-base pkgconf curl-dev curl-static openssl-libs-static nghttp2-static \
                zlib-static brotli-static zstd-static c-ares-dev libidn2-static libunistring-static libpsl-static >/dev/null
            gcc -O2 -static -w jgoose.c anchor.c pqcrypto.c -o jgoose-linux-'"$name"' $(pkg-config --static --libs libcurl) -lcrypto -lm -pthread
            strip jgoose-linux-'"$name"'
            # the static libraries that were linked, as "name version"
            apk info -v 2>/dev/null | grep -E "^(musl|curl-static|openssl-libs-static|nghttp2-static|zlib-static|brotli-static|zstd-static|c-ares|libidn2-static|libunistring-static|libpsl-static)-[0-9]" \
                | sed -E "s/^(.*)-([0-9][^-]*-r[0-9]+)$/\1 \2/" > linked-'"$name"'.txt'
        pack "jgoose-$VER-linux-$name" "$B/jgoose-linux-$name"
        sbom "jgoose-$VER-linux-$name" < "$B/linked-$name.txt"
    done
    ;;
*) echo "unknown target: $t (macos | linux)" >&2; exit 2 ;;
esac
done

(cd "$D" && shasum -a 256 jgoose-$VER-*.tar.gz > SHA256SUMS)
echo "== done"; ls -lh "$D"
