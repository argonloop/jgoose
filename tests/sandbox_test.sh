#!/usr/bin/env bash
# End-to-end sandbox test (O5): real ./jgoose + fake provider, the bash tool runs scripted commands (BASHCMD:).
# Skips cleanly when no sandbox backend works (no sandbox-exec / bwrap).
set -u
root=$(pwd)
bin="$root/jgoose"
[ -x "$bin" ] || { echo "FAIL jgoose binary missing (goose build jgoose.goose)"; exit 1; }
if [ "$(uname)" = Darwin ]; then
    sandbox-exec -p '(version 1)(allow default)' /usr/bin/true 2>/dev/null || { echo "ok   skip: sandbox-exec unavailable"; exit 0; }
else
    bwrap --ro-bind / / --dev /dev --unshare-net true 2>/dev/null || { echo "ok   skip: bwrap unavailable"; exit 0; }
fi
work=$(mktemp -d)
outside="$HOME/.jgoose_sbtest_$$"
port=$((20000 + RANDOM % 20000))
python3 "$root/tests/fixtures/fake_provider.py" "$port" "$work/requests.log" &
srv=$!
trap 'kill $srv 2>/dev/null; rm -rf "$work"; rm -f "$outside"' EXIT
for _ in $(seq 50); do (echo > /dev/tcp/127.0.0.1/$port) 2>/dev/null && break; sleep 0.1; done

fails=0
check() { if [ "$1" = 0 ]; then echo "ok   $2"; else echo "FAIL $2"; [ $# -gt 2 ] && echo "  got: $3"; fails=$((fails+1)); fi; }
has() { case "$1" in *"$2"*) return 0;; *) return 1;; esac; }

export JGOOSE_HOME="$work/home" JGOOSE_PROVIDER=openai OPENAI_API_KEY=sk-test JGOOSE_BASE_URL="http://127.0.0.1:$port/v1" JGOOSE_MODEL=fake-model
unset ANTHROPIC_API_KEY OPENROUTER_API_KEY JGOOSE_SANDBOX
mkdir -p "$work/proj" "$JGOOSE_HOME"
cd "$work/proj"

out=$("$bin" -p "BASHCMD: touch inside.txt && echo made-inside" --yes 2>&1)
[ -f inside.txt ] && has "$out" "made-inside"; check $? "--yes: write inside project allowed" "$out"

out=$("$bin" -p "BASHCMD: touch '$outside'" --yes 2>&1)
[ ! -e "$outside" ] && has "$out" "[sandbox]" && has "$out" "--no-sandbox"; check $? "--yes: write outside blocked with hint" "$out"

out=$("$bin" -p "BASHCMD: curl -sS -m 5 http://127.0.0.1:$port/ && echo NET-\$((1+1))OK" --yes 2>&1)
! has "$out" "NET-2OK"; check $? "--yes: network blocked" "$out"

out=$(JGOOSE_SANDBOX=net "$bin" -p "BASHCMD: curl -s -m 5 -o /dev/null http://127.0.0.1:$port/ && echo NET-\$((1+1))OK" --yes 2>&1)
has "$out" "NET-2OK"; check $? "JGOOSE_SANDBOX=net: network allowed" "$out"

out=$("$bin" -p "BASHCMD: echo mode=\$JGOOSE_SANDBOX" --yes 2>&1)
has "$out" "mode=on"; check $? "children inherit JGOOSE_SANDBOX" "$out"

out=$("$bin" -p "BASHCMD: touch '$outside' && echo made-outside" --yes --no-sandbox 2>&1)
[ -e "$outside" ]; check $? "--no-sandbox: outside write allowed" "$out"
rm -f "$outside"

out=$(JGOOSE_SANDBOX=off "$bin" -p "BASHCMD: touch '$outside'" --yes 2>&1)
[ -e "$outside" ]; check $? "JGOOSE_SANDBOX=off disables" "$out"
rm -f "$outside"

out=$("$bin" -p "BASHCMD: touch '$outside'" --sandbox --yes 2>&1)
[ ! -e "$outside" ]; check $? "--sandbox enables" "$out"

echo "fails: $fails"
[ $fails = 0 ]
