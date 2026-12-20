#!/usr/bin/env bash
# End-to-end: replies cut off at the output token limit. Real ./jgoose against the fake provider.
set -u
root=$(pwd); bin="${JGOOSE_BIN:-$root/jgoose}"
[ -x "$bin" ] || { echo "FAIL jgoose binary missing (goose build jgoose.goose)"; exit 1; }
work=$(cd "$(mktemp -d)" && pwd -P); port=$((20000 + RANDOM % 20000))
python3 "$root/tests/fixtures/fake_provider.py" "$port" "$work/requests.log" 2>/dev/null &
srv=$!
trap 'cd /; kill $srv 2>/dev/null; rm -rf "$work"' EXIT
for _ in $(seq 50); do (echo > /dev/tcp/127.0.0.1/$port) 2>/dev/null && break; sleep 0.1; done
unset ANTHROPIC_API_KEY OPENROUTER_API_KEY JGOOSE_HOME
export HOME="$work/home" JGOOSE_PROVIDER=openai OPENAI_API_KEY=sk-test JGOOSE_BASE_URL="http://127.0.0.1:$port/v1" JGOOSE_MODEL=fake-model
mkdir -p "$HOME/.jgoose" "$work/proj"; cd "$work/proj"
fails=0
check() { if [ "$1" = 0 ]; then echo "ok   $2"; else echo "FAIL $2"; echo "  got: $3"; fails=$((fails+1)); fi; }
has() { case "$1" in *"$2"*) return 0;; *) return 1;; esac; }
run() { : > "$work/requests.log"; out=$("$bin" -p "$1" --yes --json 2>&1 </dev/null); rc=$?; n=$(grep -c '"path"' "$work/requests.log"); }

run "CUTOFF:think:20000"; [ $rc = 0 ] && has "$out" "complete answer" && [ "$n" = 2 ]; check $? "thinking used the whole limit: retried with a higher one" "$out"
run "CUTOFF:think:50000"; [ $rc = 0 ] && has "$out" "complete answer" && [ "$n" = 3 ]; check $? "raised a second time when needed" "$out"
run "CUTOFF:think:999999"; [ $rc != 0 ] && has "$out" "output token limit" && [ "$n" -le 4 ]; check $? "gives up after a few tries, as an error" "rc=$rc n=$n $out"
run "CUTOFF:tool:20000"; [ $rc = 0 ] && [ "$(cat cut.txt 2>/dev/null)" = whole ] && ! has "$out" "invalid"; check $? "a half tool call is not run, the whole one is" "$out"
run "CUTOFF:text:999999"; has "$out" "second half" && grep -q 'first half' "$work/requests.log"; check $? "a half answer is continued" "$out"
run "CUTOFF:text:999999"; has "$out" "first half, second half"; check $? "the result has both halves" "$out"
run "CUTOFF:think:20000:9000"; [ $rc != 0 ] && has "$out" "output token limit" && [ "$n" -le 5 ]; check $? "a limit the API refuses does not loop, and the message names the cause" "rc=$rc n=$n $out"
out=$(printf 'CUTOFF:think:20000\nCUTOFF:think:20000\n/quit\n' | "$bin" --plain --yes 2>&1); [ "$(echo "$out" | grep -c 'complete answer')" = 2 ] && [ "$(echo "$out" | grep -c 'retrying')" = 1 ]; check $? "the higher limit is kept for the session" "$out"
out=$(printf 'CUTOFF:think:20000\n/clear\nCUTOFF:think:20000\n/quit\n' | "$bin" --plain --yes 2>&1); [ "$(echo "$out" | grep -c 'retrying')" = 2 ]; check $? "a new session starts at the configured limit again" "$out"
JGOOSE_ROUTER=1 run "debug CUTOFF:text:999999"; has "$out" "second half" && ! grep -q 'gpt-5.4-nano' "$work/requests.log"; check $? "the router keeps the model of the task while continuing" "$(grep -o '"model": "[^"]*"' "$work/requests.log")"
run "CUTOFF:think:20000:9000:bad"; [ $rc != 0 ] && [ "$n" = 2 ] && has "$out" "unsupported message content" && ! has "$out" "refused a higher one"; check $? "an unrelated API error is reported at once, not as a refused limit" "rc=$rc n=$n $out"
id=$("$bin" -p hello --yes --json 2>/dev/null </dev/null | sed 's/.*"session":"\([^"]*\)".*/\1/')
out=$(printf 'CUTOFF:think:20000\n/clear\nCUTOFF:think:20000\n/resume %s\nCUTOFF:think:20000\n/quit\n' "$id" | "$bin" --plain --yes --resume "$id" 2>&1); [ "$(echo "$out" | grep -c 'complete answer')" -ge 3 ] && [ "$(echo "$out" | grep -c 'retrying')" = 2 ]; check $? "a session keeps its raised limit when you come back to it" "$out"
: > "$work/requests.log"
out=$(printf 'CUTOFF:think:20000\n/clear\nhello\n/resume %s\nCUTOFF:think:5000:9000\n/clear\nhello\n/resume %s\nCUTOFF:think:5000:9000\n/quit\n' "$id" "$id" | "$bin" --plain --yes --resume "$id" 2>&1); n=$(grep -c '"path"' "$work/requests.log"); [ "$n" = 8 ]; check $? "a limit that was lowered again is not brought back by /resume" "requests=$n $out"
# a long session is summarized first; the answer that follows must still reach the caller
for i in 1 2 3 4; do "$bin" -p "hello number $i, some more words to fill the window" --yes --resume "$id" >/dev/null 2>&1 </dev/null; done
echo "{\"fetched_at\":$(date +%s),\"models\":[[\"openai/fake-model\",100,0,0]]}" > "$HOME/.jgoose/models_cache.json"
out=$("$bin" -p "last question" --yes --json --resume "$id" 2>&1 </dev/null); has "$out" "compacting" && has "$out" '"result":"pong: last question' ; check $? "-p prints the answer after the session was summarized" "$out"
id=$("$bin" -p "$(printf 'SUMFAIL words to fill the window %.0s' $(seq 30))" --yes --json 2>/dev/null </dev/null | sed 's/.*"session":"\([^"]*\)".*/\1/')
out=$("$bin" -p "last question" --yes --json --resume "$id" 2>&1 </dev/null); has "$out" "auto-compact failed" && has "$out" '"result":"pong: last question'; check $? "a provider error that ends in 'cancelled' is not taken for Esc" "$out"
[ $fails = 0 ]
