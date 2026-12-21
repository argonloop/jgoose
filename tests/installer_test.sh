#!/bin/sh
# Exercise archive selection offline without the Goose compiler.
set -eu

installer=$(cd "$(dirname "$0")/.." && pwd)/install.sh
tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT
case "$(uname -s)-$(uname -m)" in
    Darwin-*) platform=macos-universal ;;
    Linux-x86_64|Linux-amd64) platform=linux-x86_64 ;;
    Linux-aarch64|Linux-arm64) platform=linux-arm64 ;;
    *) printf 'FAIL unsupported installer test platform\n'; exit 1 ;;
esac

cd "$tmp"
mkdir bin dist payload
cp "$installer" ./install.sh
# A matching filename must have no effect on release installs.
touch "dist/jgoose-0.0.0-$platform.tar.gz"
printf '%s\n' '#!/bin/sh' 'echo fixture-version' > payload/jgoose
tar -czf release.tar.gz -C payload jgoose

export JGOOSE_REPO=fixture/jgoose JGOOSE_INSTALL_DIR="$tmp/installed"
export PATH="$tmp/bin:$PATH" TEST_PLATFORM="$platform"
unset JGOOSE_VERSION
cat > bin/curl <<'MOCK'
#!/bin/sh
set -eu
case "$*" in
    '-fsSL https://api.github.com/repos/fixture/jgoose/releases/latest')
        printf '%s\n' '{"tag_name": "v2.0.0"}' ;;
    "-fSL --progress-bar https://github.com/fixture/jgoose/releases/download/v${JGOOSE_VERSION:-2.0.0}/jgoose-${JGOOSE_VERSION:-2.0.0}-$TEST_PLATFORM.tar.gz -o "*)
        cp release.tar.gz "$5" ;;
    "-fsSL https://github.com/fixture/jgoose/releases/download/v${JGOOSE_VERSION:-2.0.0}/SHA256SUMS -o "*)
        exit 22 ;; # Simulate a release without a checksum asset.
    *) printf 'Unexpected curl arguments: %s\n' "$*" >&2; exit 1 ;;
esac
MOCK
chmod +x bin/curl

check_installed() {
    [ "$("$JGOOSE_INSTALL_DIR/jgoose" --version)" = fixture-version ]
    rm "$JGOOSE_INSTALL_DIR/jgoose"
    printf 'ok %s\n' "$1"
}

# Use a pipe so sh receives the installer in the same way as curl | sh.
cat ./install.sh | sh
check_installed 'latest release through stdin'
cat ./install.sh | JGOOSE_VERSION=1.2.3 sh
check_installed 'pinned release through stdin'
JGOOSE_VERSION=1.2.3 sh ./install.sh
check_installed 'pinned release from script file'
printf '%s\n' '#!/bin/sh' 'exit 1' > bin/curl
sh ./install.sh ./release.tar.gz
check_installed 'explicit local archive without curl'
