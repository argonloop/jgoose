#!/usr/bin/env bash
# End-to-end CLI test: real ./jgoose binary against tests/fixtures/fake_provider.py (offline).
# Run from repo root after `goose build jgoose.goose`. Prints ok/FAIL lines, exits 1 on any failure.
set -u
root=$(pwd)
bin="$root/jgoose"
[ -x "$bin" ] || { echo "FAIL jgoose binary missing (goose build jgoose.goose)"; exit 1; }
work=$(mktemp -d)
port=$((20000 + RANDOM % 20000))
python3 "$root/tests/fixtures/fake_provider.py" "$port" "$work/requests.log" &
srv=$!
trap 'kill $srv 2>/dev/null; rm -rf "$work"' EXIT
for _ in $(seq 50); do (echo > /dev/tcp/127.0.0.1/$port) 2>/dev/null && break; sleep 0.1; done

fails=0
check() { if [ "$1" = 0 ]; then echo "ok   $2"; else echo "FAIL $2"; [ $# -gt 2 ] && echo "  got: $3"; fails=$((fails+1)); fi; }
has() { case "$1" in *"$2"*) return 0;; *) return 1;; esac; }

export JGOOSE_HOME="$work/home" JGOOSE_PROVIDER=openai OPENAI_API_KEY=sk-test JGOOSE_BASE_URL="http://127.0.0.1:$port/v1" JGOOSE_MODEL=fake-model
unset ANTHROPIC_API_KEY OPENROUTER_API_KEY
mkdir -p "$work/proj" "$JGOOSE_HOME"
cd "$work/proj"

out=$("$bin" --version); check $? "--version exits 0"
has "$out" "jgoose " ; check $? "--version prints name" "$out"
out=$("$bin" --help); has "$out" "usage: jgoose"; check $? "--help prints usage" "$out"
"$bin" --mode bogus -p x >/dev/null 2>&1; [ $? = 2 ]; check $? "bad --mode exits 2"
"$bin" --provider nope -p x >/dev/null 2>&1; [ $? = 2 ]; check $? "unknown provider exits 2"

out=$("$bin" -p "hello there" 2>/dev/null); rc=$?
check $rc "-p exits 0"
[ "$out" = "pong: hello there" ]; check $? "-p prints final answer only" "$out"
has "$(cat "$work/requests.log")" '"auth": "Bearer sk-test"'; check $? "sends bearer key"
has "$(head -1 "$work/requests.log")" '"path": "/v1/chat/completions"'; check $? "posts to base_url/chat/completions"
has "$(head -1 "$work/requests.log")" '"model": "fake-model"'; check $? "uses JGOOSE_MODEL"

out=$(echo "from stdin" | "$bin" -p - 2>/dev/null); [ "$out" = "pong: from stdin" ]; check $? "-p - reads stdin" "$out"

out=$("$bin" -p "please WRITE it" --json --yes 2>/dev/null); rc=$?
check $rc "--json tool turn exits 0"
echo "$out" | python3 -c '
import json,sys
o=json.load(sys.stdin)
assert o["result"]=="done writing", o
assert o["model"]=="fake-model", o
assert o["is_error"] is False, o
assert o["usage"]["input_tokens"]==200 and o["usage"]["output_tokens"]==14, o
assert isinstance(o["cost_usd"],(int,float)), o
assert o["session"], o
' 2>&1; check $? "--json object fields" "$out"
[ "$(cat out.txt 2>/dev/null)" = "hello from tool" ]; check $? "tool call wrote out.txt" "$(cat out.txt 2>&1)"
sid=$(echo "$out" | python3 -c 'import json,sys; print(json.load(sys.stdin)["session"])')
grep -q '"role": "tool"' "$work/requests.log"; check $? "tool result sent back to model"

out=$("$bin" --sessions 2>/dev/null); has "$out" "$sid"; check $? "--sessions lists saved session" "$out"
out=$("$bin" --resume "$sid" -p "again" 2>/dev/null); [ "$out" = "pong: again" ]; check $? "--resume continues" "$out"
last=$(tail -1 "$work/requests.log")
has "$last" "please WRITE it"; check $? "--resume sends prior history"
"$bin" --resume does-not-exist -p x >/dev/null 2>&1; [ $? != 0 ]; check $? "--resume unknown id fails"

out=$("$bin" -p "FAIL500" --json 2>/dev/null); rc=$?
[ $rc = 1 ]; check $? "provider 500 exits 1" "rc=$rc"
has "$out" '"is_error":true'; check $? "provider 500 is_error true" "$out"

out=$(JGOOSE_PROVIDER=anthropic ANTHROPIC_API_KEY=ak-test JGOOSE_BASE_URL="http://127.0.0.1:$port" "$bin" -p "WRITE via claude" --yes 2>/dev/null); rc=$?
[ $rc = 0 ] && [ "$out" = "anthropic done" ]; check $? "anthropic provider tool turn" "rc=$rc $out"
[ "$(cat a.txt 2>/dev/null)" = "anthropic tool" ]; check $? "anthropic tool_use wrote a.txt"
grep -q '"x-api-key": "ak-test"' "$work/requests.log"; check $? "anthropic sends x-api-key"
grep -q '"type": "tool_result"' "$work/requests.log"; check $? "anthropic tool_result sent back"

out=$(printf 'hi plain\n/quit\n' | "$bin" --plain 2>&1); has "$out" "pong: hi plain"; check $? "--plain REPL turn" "$out"

if command -v tmux >/dev/null; then
    s=jgoose-cli-test-$$
    tmux new-session -d -x 120 -y 40 -s "$s" -c "$work/proj" "env JGOOSE_HOME=$JGOOSE_HOME JGOOSE_PROVIDER=openai OPENAI_API_KEY=sk-test JGOOSE_BASE_URL=$JGOOSE_BASE_URL JGOOSE_MODEL=fake-model $bin"
    for _ in $(seq 100); do has "$(tmux capture-pane -p -t "$s")" "jgoose v" && break; sleep 0.1; done
    tmux send-keys -t "$s" 'hello tui' Enter
    pane=""; for _ in $(seq 50); do pane=$(tmux capture-pane -p -t "$s"); has "$pane" "pong: hello tui" && break; sleep 0.1; done
    has "$pane" "pong: hello tui"; check $? "TUI chat turn renders reply" "$pane"
    tmux send-keys -t "$s" '/quit' Enter
    for _ in $(seq 50); do tmux has-session -t "$s" 2>/dev/null || break; sleep 0.1; done
    tmux has-session -t "$s" 2>/dev/null; [ $? != 0 ]; check $? "TUI /quit exits"
    tmux kill-session -t "$s" 2>/dev/null
fi

if [ $fails = 0 ]; then echo "ALL PASS"; else echo "$fails FAILED"; exit 1; fi
