#!/usr/bin/env bash
# e2e for `jgoose doctor`, the request log (JGOOSE_DEBUG_LOG) and the documented exit codes.
# Real ./jgoose against tests/fixtures/fake_provider.py. Run from repo root after `goose build jgoose.goose`.
set -u
. "$(dirname "$0")/fixtures/clean_env.sh"
root=$(pwd)
bin="$root/jgoose"
[ -x "$bin" ] || { echo "FAIL jgoose binary missing (goose build jgoose.goose)"; exit 1; }
work=$(mktemp -d)
source "$root/tests/fixtures/start_fake_provider.sh"
trap 'stop_fake_provider; rm -rf "$work"' EXIT
start_fake_provider "$work/requests.log" || exit 1

fails=0
check() { if [ "$1" = 0 ]; then echo "ok   $2"; else echo "FAIL $2"; [ $# -gt 2 ] && echo "  got: $3"; fails=$((fails+1)); fi; }
has() { case "$1" in *"$2"*) return 0;; *) return 1;; esac; }

key=sk-test-SECRETKEY12345
export HOME="$work" JGOOSE_HOME="$work/.jgoose" JGOOSE_PROVIDER=openai OPENAI_API_KEY=$key JGOOSE_BASE_URL="http://127.0.0.1:$port/v1" JGOOSE_MODEL=fake-model
unset ANTHROPIC_API_KEY OPENROUTER_API_KEY JGOOSE_DEBUG_LOG
mkdir -p "$work/proj" "$JGOOSE_HOME"
cd "$work/proj"

# --- doctor ---
out=$("$bin" doctor 2>&1); rc=$?
has "$out" "provider" && has "$out" "openai" && has "$out" "fake-model"; check $? "doctor names the provider and the model" "$out"
has "$out" "API key" && ! has "$out" "$key" && ! has "$out" "SECRETKEY"; check $? "doctor says a key is set and never shows it" "$out"
has "$out" "post-quantum"; check $? "doctor shows the TLS library and the post-quantum policy" "$out"
has "$out" "sandbox"; check $? "doctor shows the sandbox backend" "$out"
has "$out" "~/.jgoose" && ! has "$out" "$work"; check $? "doctor shows the home folder as ~, not the full path" "$out"
echo "$out" | grep -q "^FAIL"; [ $? != 0 ] && [ $rc = 0 ]; check $? "nothing wrong: no FAIL line and exit 0" "rc=$rc $out"

echo x > "$work/afile"
out=$(JGOOSE_HOME="$work/afile" "$bin" doctor 2>&1); rc=$?
echo "$out" | grep -q "^FAIL .*home.*is not a folder" && ! has "$out" "does not exist yet" && [ $rc = 1 ]; check $? "a home that is a file is a FAIL line, not 'does not exist yet'" "rc=$rc $out"
mkdir -p "$work/home2"; echo x > "$work/home2/sessions"
out=$(JGOOSE_HOME="$work/home2" "$bin" doctor 2>&1); rc=$?
echo "$out" | grep -q "^FAIL .*sessions is not a folder" && [ $rc = 1 ]; check $? "a sessions entry that is a file is a FAIL line" "rc=$rc $out"
# a data directory inside the project stops jgoose: doctor says so as a failed check and reads nothing of it
mkdir -p "$work/proj/.data"; echo '{"provider": "openai", ' > "$work/proj/.data/config.json"
out=$(JGOOSE_HOME="$work/proj/.data" "$bin" doctor 2>&1); rc=$?
echo "$out" | grep -q "^FAIL home: the data directory .*/proj/\.data.* is inside the project .*/proj: .*Set JGOOSE_HOME to a folder outside the project" && ! echo "$out" | grep -q "^FAIL config" \
    && has "$out" "1 problem found" && [ $rc = 1 ] && [ ! -e "$work/proj/.data/sessions" ]
check $? "a data directory inside the project is a FAIL line, exit 1, and its config.json is not read" "rc=$rc $out"
rm -rf "$work/proj/.data"

out=$(OPENAI_API_KEY= "$bin" doctor 2>&1); rc=$?
echo "$out" | grep -q "^FAIL .*API key" && has "$out" "OPENAI_API_KEY" && [ $rc = 1 ]; check $? "a missing key is a FAIL line that names the variable, exit 1" "rc=$rc $out"

out=$(JGOOSE_PROVIDER=local JGOOSE_BASE_URL= OPENAI_API_KEY= "$bin" doctor 2>&1); rc=$?
has "$out" "not needed" && [ $rc = 0 ]; check $? "a local model needs no key" "rc=$rc $out"

mkdir -p "$JGOOSE_HOME/keys"; echo x > "$JGOOSE_HOME/keys/mlkem.key"; echo x > "$JGOOSE_HOME/keys/kem.pub"; chmod 755 "$JGOOSE_HOME/keys"; chmod 644 "$JGOOSE_HOME/keys/mlkem.key"
out=$("$bin" doctor 2>&1); rc=$?
echo "$out" | grep -q "^FAIL .*keys" && [ $rc = 1 ]; check $? "keys that others can read are a FAIL line, exit 1" "rc=$rc $out"
chmod 700 "$JGOOSE_HOME/keys"; chmod 600 "$JGOOSE_HOME/keys/mlkem.key"
out=$("$bin" doctor 2>&1); rc=$?
echo "$out" | grep -q "^ok .*keys.*saved encrypted" && [ $rc = 0 ]; check $? "keys only the owner can read pass" "rc=$rc $out"
rm "$JGOOSE_HOME/keys/kem.pub"
out=$("$bin" doctor 2>&1); rc=$?
echo "$out" | grep -q "^warn .*keys.*saved unencrypted" && ! has "$out" "saved encrypted"; check $? "a keys folder without a key pair does not claim encryption" "rc=$rc $out"
out=$(JGOOSE_ENCRYPT=1 "$bin" doctor 2>&1)
echo "$out" | grep -q "^ok .*keys.*JGOOSE_ENCRYPT=1"; check $? "... unless JGOOSE_ENCRYPT=1 will make one" "$out"
rm -rf "$JGOOSE_HOME/keys"; echo x > "$JGOOSE_HOME/keys"
out=$(JGOOSE_ENCRYPT=1 "$bin" doctor 2>&1); rc=$?
echo "$out" | grep -q "^FAIL .*keys is not a folder" && [ $rc = 1 ]; check $? "a keys entry that is a file is a FAIL line" "rc=$rc $out"
rm -f "$JGOOSE_HOME/keys"

# Signal link: PATH holds only the fakes or nothing, so an installed signal-cli does not change the result
mkdir -p "$work/sigbin" "$work/nobin"
printf '#!/bin/sh\n: > "%s/started"\n' "$work" > "$work/sigbin/signal-cli"; cp "$work/sigbin/signal-cli" "$work/sigbin/qrencode"
chmod +x "$work/sigbin/signal-cli" "$work/sigbin/qrencode"
out=$(PATH="$work/sigbin" "$bin" doctor 2>&1); rc=$?
echo "$out" | grep -q "^ok .*signal: not linked" && ! has "$out" " needs " && [ $rc = 0 ]; check $? "Signal not linked is ok, it is optional" "rc=$rc $out"
out=$(PATH="$work/nobin" "$bin" doctor 2>&1); rc=$?
echo "$out" | grep -q "^ok .*signal: not linked.*needs signal-cli and qrencode" && [ $rc = 0 ]; check $? "... and names the programs that linking needs" "rc=$rc $out"
mkdir -p "$JGOOSE_HOME/signal"; chmod 755 "$JGOOSE_HOME/signal"
out=$(PATH="$work/sigbin" "$bin" doctor 2>&1); rc=$?
echo "$out" | grep -q "^FAIL signal: .*mode 755.*chmod 700 ~/.jgoose/signal" && [ $rc = 1 ]; check $? "Signal keys that others can open are a FAIL line, exit 1" "rc=$rc $out"
chmod 700 "$JGOOSE_HOME/signal"
out=$(PATH="$work/sigbin" "$bin" doctor 2>&1); rc=$?
echo "$out" | grep -q "^ok .*signal: signal-cli found.*link itself is not checked" && [ $rc = 0 ]; check $? "a private Signal key folder passes" "rc=$rc $out"
out=$(PATH="$work/nobin" "$bin" doctor 2>&1); rc=$?
echo "$out" | grep -q "^warn signal: signal-cli is not installed" && [ $rc = 0 ]; check $? "a key folder without signal-cli is a warning" "rc=$rc $out"
out=$(PATH="$work/sigbin" JGOOSE_SIGNAL_ACCOUNT=+15550100123 JGOOSE_SIGNAL_OWNER=+15550199999 "$bin" doctor 2>&1)
has "$out" "JGOOSE_SIGNAL_ACCOUNT" && has "$out" "JGOOSE_SIGNAL_OWNER" && ! has "$out" "5550100123" && ! has "$out" "5550199999"; check $? "the Signal variables are named, the phone numbers are not shown" "$out"
[ ! -e "$work/started" ]; check $? "doctor does not start signal-cli"
# A private folder of another user needs root to set up. One that is private but not writable (500) or not searchable
# (600) gives the same FAIL line.
for m in 500 600; do
    chmod $m "$JGOOSE_HOME/signal"
    out=$(PATH="$work/sigbin" "$bin" doctor 2>&1); rc=$?
    echo "$out" | grep -q "^FAIL signal: .*must be readable, writable and searchable by you (mode $m.*chmod 700 ~/.jgoose/signal" && [ $rc = 1 ]; check $? "a private Signal key folder with mode $m is a FAIL line" "rc=$rc $out"
    chmod 700 "$JGOOSE_HOME/signal"
done
rm -rf "$JGOOSE_HOME/signal"; echo x > "$JGOOSE_HOME/signal"
out=$(PATH="$work/sigbin" "$bin" doctor 2>&1); rc=$?
echo "$out" | grep -q "^FAIL signal: .*is not a folder" && [ $rc = 1 ]; check $? "a signal entry that is a file is a FAIL line" "rc=$rc $out"
rm -f "$JGOOSE_HOME/signal"

echo '{"provider": "openai", ' > "$JGOOSE_HOME/config.json"
out=$("$bin" doctor 2>&1); rc=$?
echo "$out" | grep -q "^FAIL .*config" && [ $rc = 1 ]; check $? "a config.json that does not parse is a FAIL line, exit 1" "rc=$rc $out"
"$bin" -p hi >/dev/null 2>&1 </dev/null; check $([ $? = 2 ]; echo $?) "a turn with a config.json that does not parse is exit 2"
rm -f "$JGOOSE_HOME/config.json"

# jgoose makes its own folders private again, so the case is a folder of another owner
out=$(env -u JGOOSE_SANDBOX "$bin" doctor 2>&1)
echo "$out" | grep "environment" | grep -q "JGOOSE_SANDBOX"; [ $? != 0 ]; check $? "a variable jgoose sets itself is not listed as set by the user" "$out"
"$bin" -p >/dev/null 2>&1 </dev/null; check $([ $? = 2 ]; echo $?) "a missing prompt is exit 2"
"$bin" -p hi --resume no-such-session >/dev/null 2>&1 </dev/null; check $([ $? = 1 ]; echo $?) "a session that does not exist is exit 1"
sysdir=/sys; [ -d /sys ] || sysdir=/System
if [ "$(id -u)" = 0 ] || [ ! -d "$sysdir" ]; then echo "ok   skip: a home folder that cannot be written (root, or no system folder to try)"
else out=$(JGOOSE_HOME=$sysdir "$bin" doctor 2>&1); rc=$?
    echo "$out" | grep -q "^FAIL home" && [ $rc = 1 ]; check $? "a home folder that cannot be written is a FAIL line, exit 1" "rc=$rc $out"; fi

# --- request log ---
log="$work/debug.log"
out=$(JGOOSE_DEBUG_LOG="$log" "$bin" -p "hello PROMPTSECRET" 2>&1 </dev/null); rc=$?
[ $rc = 0 ] && [ -s "$log" ]; check $? "JGOOSE_DEBUG_LOG writes a log" "rc=$rc $out"
l=$(cat "$log" 2>/dev/null)
has "$l" "POST http://127.0.0.1:$port/v1/chat/completions" && has "$l" "200"; check $? "the log has the request, where it went and the status" "$l"
! has "$l" "$key" && ! has "$l" "SECRETKEY" && ! has "$l" "PROMPTSECRET" && ! has "$l" "pong"; check $? "the log holds no key, no prompt and no answer" "$l"
out=$(JGOOSE_DEBUG_LOG="$log" "$bin" -p "FAIL500" 2>&1 </dev/null)
has "$(cat "$log")" "500"; check $? "a failed request is in the log with its status" "$(cat "$log")"
[ "$(stat -c %a "$log" 2>/dev/null || stat -f %Lp "$log")" = 600 ]; check $? "only the owner can read the log"
out=$("$bin" -p "hello" 2>&1 </dev/null); n=$(wc -l < "$log")
out=$("$bin" -p "hello" 2>&1 </dev/null); [ "$(wc -l < "$log")" = "$n" ]; check $? "without the variable nothing is logged"

# --- exit codes (docs/troubleshooting.md) ---
"$bin" -p "hello" > /dev/null 2>&1 </dev/null; check $([ $? = 0 ]; echo $?) "exit 0: the turn finished"
"$bin" -p "FAIL500" > /dev/null 2>&1 </dev/null; check $([ $? = 1 ]; echo $?) "exit 1: the turn failed"
"$bin" --no-such-flag > /dev/null 2>&1 </dev/null; check $([ $? = 2 ]; echo $?) "exit 2: wrong usage"
rows=0; for c in 0 1 2; do grep -q "^| $c " "$root/docs/troubleshooting.md" 2>/dev/null || rows=1; done; [ "$rows" = 0 ]; check $? "docs/troubleshooting.md lists exit codes 0, 1 and 2"
"$bin" --help | grep -q "^  doctor "; check $? "--help lists doctor"

echo "$fails failed"
[ $fails = 0 ]
