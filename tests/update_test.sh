#!/usr/bin/env bash
# e2e for `jgoose update` (offline): copies of the binary in a script-style folder, a Homebrew-style folder and a source
# checkout. The real install.sh comes from a local server; its `curl` is a stub that hands out a fake 9.9.9 release.
set -u
. "$(dirname "$0")/fixtures/clean_env.sh"
root=$(pwd)
bin="$root/jgoose"
[ -x "$bin" ] || { echo "FAIL jgoose binary missing (goose build jgoose.goose)"; exit 1; }
work=$(cd "$(mktemp -d)" && pwd -P)
source "$root/tests/fixtures/start_fake_provider.sh"
trap 'stop_fake_provider; tmux -L "upd$$" kill-server 2>/dev/null; chmod -R u+w "$work"; rm -rf "$work"' EXIT
fails=0
check() { if [ "$1" = 0 ]; then echo "ok   $2"; else echo "FAIL $2"; [ $# -gt 2 ] && echo "  got: ${3:0:1200}"; fails=$((fails+1)); fi; }
has() { case "$1" in *"$2"*) return 0;; *) return 1;; esac; }

export JGOOSE_HOME="$work/home" FIX="$work/fix"
unset JGOOSE_VERSION JGOOSE_REPO JGOOSE_INSTALL_DIR
mkdir -p "$work/my bin" "$work/stubs" "$FIX/pkg" "$work/web" "$work/Cellar/jgoose/0.6.0/bin" "$work/src" "$work/ro"
for d in "my bin" Cellar/jgoose/0.6.0/bin src ro; do cp "$bin" "$work/$d/jgoose"; done
touch "$work/src/jgoose.goose"; cp "$bin" "$work/my bin/jg"

case "$(uname -s):$(uname -m)" in
    Darwin:*) plat=macos-universal ;;
    *:x86_64|*:amd64) plat=linux-x86_64 ;;
    *) plat=linux-arm64 ;;
esac
printf '#!/bin/sh\necho "jgoose 9.9.9"\n' > "$FIX/pkg/jgoose"; chmod +x "$FIX/pkg/jgoose"
tar -czf "$FIX/jgoose-9.9.9-$plat.tar.gz" -C "$FIX" pkg
sha() { if command -v sha256sum >/dev/null; then sha256sum "$@"; else shasum -a 256 "$@"; fi; }
sums() { (cd "$FIX" && sha "jgoose-9.9.9-$plat.tar.gz" > SHA256SUMS); }
sums
cat > "$work/stubs/curl" <<'STUB'
#!/bin/sh
out= url=
while [ $# -gt 0 ]; do case "$1" in -o) out=$2; shift ;; https://*) url=$1 ;; esac; shift; done
case "$url" in
    */releases/latest) echo '{"tag_name": "v9.9.9"}' ;;
    https://github.com/argonloop/jgoose/releases/download/v9.9.9/*) cp "$FIX/${url##*/}" "$out" ;;
    *) exit 22 ;;
esac
STUB
printf '#!/bin/sh\necho "$*" >> "$FIX/brew.log"\n' > "$work/stubs/brew"
chmod +x "$work/stubs/"*
export PATH="$work/stubs:$PATH"

cp "$root/install.sh" "$work/web/install.sh"; echo '<html>not a script</html>' > "$work/web/bad.sh"
export FAKE_FILES="$work/web"
start_fake_provider "$work/requests.log" || { echo "FAIL the local server did not start"; exit 1; }
site="http://127.0.0.1:$port/files"
export JGOOSE_INSTALL_URL="$site/install.sh"
mine="$work/my bin/jgoose"
same() { cmp -s "$bin" "$mine"; }

# ---- nothing happens without a yes ----
o=$("$mine" update 2>&1 </dev/null); rc=$?
[ $rc = 1 ] && same && has "$o" "--yes"; check $? "without a terminal it changes nothing and names --yes" "$o"
has "$o" "classical TLS"; check $? "it says that the download uses classical TLS" "$o"
if command -v tmux >/dev/null; then
    tmux -L "upd$$" new-session -d -x 200 -y 30 "'$mine' update; echo rc=\$?; sleep 30"
    for _ in $(seq 50); do s=$(tmux -L "upd$$" capture-pane -p); has "$s" "[y/N]" && break; sleep 0.1; done
    tmux -L "upd$$" send-keys n Enter
    for _ in $(seq 50); do s=$(tmux -L "upd$$" capture-pane -p); has "$s" "rc=" && break; sleep 0.1; done
    has "$s" "with the latest release?" && has "$s" "Nothing was changed" && has "$s" "rc=1" && same; check $? "answering n changes nothing" "$s"
    # Ctrl+C reaches the installer and jgoose alike: the installer ends by it, jgoose stays to say so
    printf '#!/bin/sh\necho installer-started\nsleep 30\n' > "$work/web/slow.sh"
    tmux -L "upd$$" new-session -d -s slow -x 200 -y 30 "trap : INT; JGOOSE_INSTALL_URL='$site/slow.sh' '$mine' update --yes; echo rc=\$?; sleep 30"
    for _ in $(seq 50); do s=$(tmux -L "upd$$" capture-pane -p -t slow); has "$s" "installer-started" && break; sleep 0.1; done
    tmux -L "upd$$" send-keys -t slow C-c
    for _ in $(seq 50); do s=$(tmux -L "upd$$" capture-pane -p -t slow); has "$s" "rc=" && break; sleep 0.1; done
    has "$s" "installer failed" && has "$s" "rc=1" && same; check $? "Ctrl+C during the installer stops the installer, and jgoose reports the failure" "$s"
fi

# ---- a bad download leaves the old copy ----
o=$(JGOOSE_INSTALL_URL="$site/none.sh" "$mine" update --yes 2>&1 </dev/null); rc=$?
[ $rc = 1 ] && same && has "$o" "HTTP 404" && has "$o" "JGOOSE_REPO= JGOOSE_VERSION= JGOOSE_INSTALL_DIR='$work/my bin' sh"; check $? "a missing installer: old copy kept, command to paste shown" "$o"
o=$(JGOOSE_INSTALL_URL="$site/bad.sh" "$mine" update --yes 2>&1 </dev/null); rc=$?
[ $rc = 1 ] && same; check $? "a page that is not a script is not run" "$o"
echo "0000000000000000000000000000000000000000000000000000000000000000  jgoose-9.9.9-$plat.tar.gz" > "$FIX/SHA256SUMS"
o=$("$mine" update --yes 2>&1 </dev/null); rc=$?
[ $rc = 1 ] && same && has "$o" "checksum mismatch" && has "$o" "installer failed"; check $? "a wrong checksum: old copy kept" "$o"
sums

# ---- other ways it was installed ----
o=$("$work/Cellar/jgoose/0.6.0/bin/jgoose" update 2>&1 </dev/null); rc=$?
[ $rc = 0 ] && [ "$(cat "$FIX/brew.log")" = "$(printf 'update\nupgrade argonloop/tap/jgoose')" ]; check $? "a Homebrew copy is updated by brew" "$o"
ln -s "$work/Cellar/jgoose/0.6.0/bin/jgoose" "$work/stubs/jgoose-link"; : > "$FIX/brew.log"
"$work/stubs/jgoose-link" update >/dev/null 2>&1 </dev/null; [ -s "$FIX/brew.log" ]; check $? "also through brew's symlink"
o=$("$work/src/jgoose" update --yes 2>&1 </dev/null); rc=$?
[ $rc = 1 ] && has "$o" "git pull" && cmp -s "$bin" "$work/src/jgoose"; check $? "a source build is left alone" "$o"
o=$("$work/my bin/jg" update --yes 2>&1 </dev/null); rc=$?
[ $rc = 1 ] && has "$o" "renamed" && same; check $? "a renamed copy is left alone" "$o"
if [ "$(id -u)" != 0 ]; then
    chmod a-w "$work/ro"; o=$("$work/ro/jgoose" update --yes 2>&1 </dev/null); rc=$?
    [ $rc = 1 ] && has "$o" "may not write"; check $? "a folder without write access: says so" "$o"
fi

# ---- the update ----
# neither a pinned version nor another repo in the environment changes what it installs
export JGOOSE_VERSION=0.5.0 JGOOSE_REPO=someone/else
# a file as the jgoose home: an installer saved there first could not work
echo sentinel > "$work/home-file"
o=$(JGOOSE_HOME="$work/home-file" "$mine" update --yes 2>&1 </dev/null); rc=$?
[ $rc = 0 ] && [ "$("$mine" --version)" = "jgoose 9.9.9" ]; check $? "install.sh replaces the copy in its own folder, spaces included" "$o"
[ "$(cat "$work/home-file")" = sentinel ]; check $? "it does not need or touch the jgoose home"
o=$("$bin" update --help 2>&1); has "$o" "usage: jgoose update"; check $? "--help" "$o"

if [ $fails = 0 ]; then echo "update_test: all passed"; else echo "$fails failed"; exit 1; fi
