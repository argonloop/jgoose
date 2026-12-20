#!/bin/sh
# Builds static OpenSSL (>= 3.5, for X25519MLKEM768 hybrid post-quantum key exchange)
# and a minimal static libcurl (http/https only) for macOS arm64 and x86_64 into
#   build/tlsdeps/<arch>/{include,lib}
# Idempotent: an arch is skipped when its stamp file matches the pinned versions.
# Usage: scripts/build-tls-deps.sh [arm64] [x86_64]   (default: both)
set -eu
cd "$(dirname "$0")/.."
ROOT=$(pwd)

OPENSSL_VER=3.5.10
OPENSSL_SHA=809c73022dfbda5dc7c6c6908cb838d59cbbace61c02f4e6b5cbf0b3c456ca03
CURL_VER=8.24.0
CURL_SHA=fc2186817a3966cc99567da5d7284bcd5ed0538d654a634f666ebeeeebe4b174
MACOS_MIN=12.0

OUT="$ROOT/build/tlsdeps"
SRC="$OUT/src"
ARCHS=${*:-arm64 x86_64}
STAMP="openssl-$OPENSSL_VER curl-$CURL_VER macos-$MACOS_MIN sectrust"
JOBS=$(sysctl -n hw.ncpu 2>/dev/null || echo 4)
mkdir -p "$SRC"

fetch() {  # fetch <url> <file> <sha256>
    f="$SRC/$2"
    if [ ! -f "$f" ] || ! echo "$3  $f" | shasum -a 256 -c - >/dev/null 2>&1; then
        echo "   fetch $2"
        curl -fsSL --retry 3 -o "$f.part" "$1"
        echo "$3  $f.part" | shasum -a 256 -c - >/dev/null || { echo "sha256 mismatch: $2" >&2; rm -f "$f.part"; exit 1; }
        mv "$f.part" "$f"
    fi
}

fetch "https://github.com/openssl/openssl/releases/download/openssl-$OPENSSL_VER/openssl-$OPENSSL_VER.tar.gz" \
    "openssl-$OPENSSL_VER.tar.gz" "$OPENSSL_SHA"
fetch "https://curl.se/download/curl-$CURL_VER.tar.xz" "curl-$CURL_VER.tar.xz" "$CURL_SHA"

for arch in $ARCHS; do
    P="$OUT/$arch"
    if [ -f "$P/.stamp" ] && [ "$(cat "$P/.stamp")" = "$STAMP" ]; then
        echo "== tlsdeps $arch: up to date ($STAMP)"; continue
    fi
    echo "== tlsdeps $arch: $STAMP"
    rm -rf "$P"; W="$OUT/work-$arch"; rm -rf "$W"; mkdir -p "$W" "$P"
    case $arch in
        arm64) ossl_target=darwin64-arm64-cc; host=aarch64-apple-darwin ;;
        x86_64) ossl_target=darwin64-x86_64-cc; host=x86_64-apple-darwin ;;
        *) echo "unknown arch: $arch" >&2; exit 2 ;;
    esac
    flags="-arch $arch -mmacosx-version-min=$MACOS_MIN -O2"

    tar -xzf "$SRC/openssl-$OPENSSL_VER.tar.gz" -C "$W"
    (cd "$W/openssl-$OPENSSL_VER" &&
        ./Configure "$ossl_target" no-shared no-tests no-docs no-apps no-module no-engine no-dso \
            --prefix="$P" --libdir=lib --openssldir=/etc/ssl -mmacosx-version-min=$MACOS_MIN -O2 >/dev/null &&
        make -j"$JOBS" >/dev/null && make install_sw >/dev/null)

    tar -xJf "$SRC/curl-$CURL_VER.tar.xz" -C "$W"
    (cd "$W/curl-$CURL_VER" &&
        CFLAGS="$flags" LDFLAGS="-arch $arch -mmacosx-version-min=$MACOS_MIN" PKG_CONFIG_PATH="$P/lib/pkgconfig" \
        ./configure --host="$host" --prefix="$P" --disable-shared --enable-static \
            --with-openssl="$P" --without-ca-bundle --without-ca-path --without-ca-fallback --with-apple-sectrust \
            --disable-ldap --disable-ldaps --disable-rtsp --disable-dict --disable-telnet --disable-tftp \
            --disable-pop3 --disable-imap --disable-smtp --disable-gopher --disable-mqtt --disable-ftp \
            --disable-file --disable-smb --disable-manual --disable-docs --disable-ntlm \
            --without-libpsl --without-libidn2 --without-brotli --without-zstd --without-nghttp2 \
            --without-libssh2 --without-librtmp --without-apple-idn --with-zlib >/dev/null &&
        make -j"$JOBS" -C lib >/dev/null && make -C lib install >/dev/null && make -C include install >/dev/null &&
        make install-binSCRIPTS >/dev/null)
    [ -f "$P/lib/libcurl.a" ] || { echo "libcurl build failed for $arch" >&2; exit 1; }
    rm -rf "$W"
    echo "$STAMP" > "$P/.stamp"
done
