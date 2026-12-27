#!/bin/sh
# Exercise the installer with an inert archive and a local release fixture.
set -eu
. "$(dirname "$0")/fixtures/clean_env.sh"
ROOT=$(cd "$(dirname "$0")/.." && pwd)
FIXTURE=$(mktemp -d)
trap 'rm -rf "$FIXTURE"' EXIT
export FIXTURE
export JGOOSE_INSTALL_DIR="$FIXTURE/bin"
export JGOOSE_REPO=example/jgoose JGOOSE_VERSION=1.2.3
export REAL_TAR
REAL_TAR=$(command -v tar)

case "$(uname -s):$(uname -m)" in
    Darwin:*) PLAT=macos-universal ;;
    Linux:x86_64|Linux:amd64) PLAT=linux-x86_64 ;;
    Linux:aarch64|Linux:arm64) PLAT=linux-arm64 ;;
    *) exit 1 ;;
esac
NAME="jgoose-$JGOOSE_VERSION-$PLAT.tar.gz"
LOCAL='bundle [1].tar.gz'
mkdir -p "$FIXTURE/stubs" "$FIXTURE/pkg" "$FIXTURE/checkout/dist"
printf '#!/bin/sh\nprintf "fixture version\\n"\n' > "$FIXTURE/pkg/jgoose"
chmod +x "$FIXTURE/pkg/jgoose"
tar -czf "$FIXTURE/$NAME" -C "$FIXTURE" pkg
cp "$FIXTURE/$NAME" "$FIXTURE/$LOCAL"
cp "$FIXTURE/$NAME" "$FIXTURE/checkout/dist/$NAME"
cp "$ROOT/install.sh" "$FIXTURE/checkout/install.sh"

cat > "$FIXTURE/stubs/curl" <<'STUB'
#!/bin/sh
shift
if [ "$1" = https://api.github.com/repos/example/jgoose/releases/latest ]; then
    echo '{"tag_name":"v1.2.3"}'
    exit 0
fi
[ "$1" != --progress-bar ] || shift
case "$1" in
    https://github.com/example/jgoose/releases/download/v1.2.3/*)
        [ "$2" = -o ] && cp "$FIXTURE/${1##*/}" "$3" ;;
    *) exit 1 ;;
esac
STUB
cat > "$FIXTURE/stubs/tar" <<'STUB'
#!/bin/sh
touch "$FIXTURE/extraction-reached"
[ "${ALLOW_EXTRACT:-0}" = 1 ] || exit 1
exec "$REAL_TAR" "$@"
STUB
chmod +x "$FIXTURE/stubs/"*
PATH="$FIXTURE/stubs:$PATH"
export PATH

reject() {
    label=$1 expected=$2
    shift 2
    rm -f "$FIXTURE/extraction-reached"
    if sh "$FIXTURE/checkout/install.sh" "$@" > "$FIXTURE/log" 2>&1 ||
        [ -e "$FIXTURE/extraction-reached" ] ||
        [ -e "$JGOOSE_INSTALL_DIR/jgoose" ] ||
        ! grep -F "$expected" "$FIXTURE/log" >/dev/null; then
        printf 'FAIL %s\n' "$label"
        cat "$FIXTURE/log"
        exit 1
    fi
    printf 'ok %s\n' "$label"
}

accept() {
    label=$1
    shift
    ALLOW_EXTRACT=1 sh "$FIXTURE/checkout/install.sh" "$@" > "$FIXTURE/log" 2>&1 &&
        grep -F 'Installed fixture version' "$FIXTURE/log" >/dev/null &&
        [ -x "$JGOOSE_INSTALL_DIR/jgoose" ] || {
            printf 'FAIL %s\n' "$label"
            cat "$FIXTURE/log"
            exit 1
        }
    rm "$JGOOSE_INSTALL_DIR/jgoose"
    printf 'ok %s\n' "$label"
}

SUMS="$FIXTURE/SHA256SUMS"
reject 'local archive without manifest' 'manifest missing or unreadable' "$FIXTURE/$LOCAL"
reject 'dist archive without manifest' 'manifest missing or unreadable' "$FIXTURE/checkout/dist/$NAME"
mkdir "$SUMS"
reject 'local manifest is not a file' 'manifest missing or unreadable' "$FIXTURE/$LOCAL"
rmdir "$SUMS"

# Generate manifests using the same tool and format as the local release builder.
(cd "$FIXTURE" && shasum -a 256 "$NAME") > "$SUMS"
reject 'manifest lists another basename' 'exactly one valid SHA-256 entry' "$FIXTURE/$LOCAL"
printf '%064d  %s\n' 0 "$LOCAL" > "$SUMS"
reject 'digest mismatch' 'checksum mismatch' "$FIXTURE/$LOCAL"
printf 'invalid  %s\n' "$LOCAL" > "$SUMS"
reject 'malformed digest' 'exactly one valid SHA-256 entry' "$FIXTURE/$LOCAL"
(cd "$FIXTURE" && shasum -a 256 "$LOCAL" "$LOCAL") > "$SUMS"
reject 'duplicate entries' 'exactly one valid SHA-256 entry' "$FIXTURE/$LOCAL"
(cd "$FIXTURE" && shasum -a 256 "$NAME" "$LOCAL") > "$SUMS"
accept 'literal basename with spaces and brackets' "$FIXTURE/$LOCAL"
cp "$SUMS" "$FIXTURE/checkout/dist/SHA256SUMS"
accept 'verified dist archive' "$FIXTURE/checkout/dist/$NAME"
# A matching dist archive must not override release downloads.
rm "$SUMS"

reject 'download without manifest' 'download failed: https://'
: > "$SUMS"
reject 'download manifest without entry' 'exactly one valid SHA-256 entry'
# Generate the binary marker variant with the same checksum tool as release CI when available.
if command -v sha256sum >/dev/null; then
    (cd "$FIXTURE" && sha256sum -b "$NAME") > "$SUMS"
else
    (cd "$FIXTURE" && shasum -a 256 -b "$NAME") > "$SUMS"
fi
accept 'verified download'

# Simulate curl | sh from a checkout with a matching dist archive.
cd "$FIXTURE/checkout"
for version in latest 1.2.3; do
    if [ "$version" = latest ]; then unset JGOOSE_VERSION; else export JGOOSE_VERSION="$version"; fi
    cat ./install.sh | ALLOW_EXTRACT=1 sh > "$FIXTURE/log" 2>&1
    grep -F "Downloading $NAME" "$FIXTURE/log" >/dev/null
    grep -F 'Installed fixture version' "$FIXTURE/log" >/dev/null
    rm "$JGOOSE_INSTALL_DIR/jgoose"
    printf 'ok %s release through stdin\n' "$version"
done
