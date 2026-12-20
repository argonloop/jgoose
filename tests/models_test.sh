#!/usr/bin/env bash
# End-to-end tests for the models lane (budget, router, local provider) against tests/fixtures/fake_provider.py.
set -u
root=$(pwd)
bin="$root/jgoose"
[ -x "$bin" ] || { echo "FAIL jgoose binary missing"; exit 1; }
work=$(mktemp -d)
port=$((20000 + RANDOM % 20000))
python3 "$root/tests/fixtures/fake_provider.py" "$port" "$work/requests.log" &
srv=$!
trap 'kill $srv 2>/dev/null; rm -rf "$work"' EXIT
for _ in $(seq 50); do (echo > /dev/tcp/127.0.0.1/$port) 2>/dev/null && break; sleep 0.1; done

fails=0
check() { if [ "$1" = 0 ]; then echo "ok   $2"; else echo "FAIL $2"; [ $# -gt 2 ] && echo "  got: $3"; fails=$((fails+1)); fi; }
has() { case "$1" in *"$2"*) return 0;; *) return 1;; esac; }
nreq() { if [ -f "$work/requests.log" ]; then wc -l < "$work/requests.log" | tr -d ' '; else echo 0; fi; }

export JGOOSE_HOME="$work/home" JGOOSE_PROVIDER=openai OPENAI_API_KEY=sk-test JGOOSE_BASE_URL="http://127.0.0.1:$port/v1" JGOOSE_MODEL=fake-model
unset ANTHROPIC_API_KEY OPENROUTER_API_KEY JGOOSE_BUDGET JGOOSE_ROUTER
mkdir -p "$work/proj" "$JGOOSE_HOME"
cd "$work/proj"

# budget: first request costs $0.50 (fake usage.cost), the follow-up after the tool must not be sent
rm -f "$work/requests.log"
out=$("$bin" -p "COSTLY WRITE it" --yes --budget 0.4 --json 2>"$work/err")
[ "$(nreq)" = 1 ]; check $? "--budget: no request after the cap" "$(nreq) requests"
has "$(cat "$work/err") $out" "budget reached"; check $? "--budget: clear message" "$(cat "$work/err") $out"
has "$out" '"is_error":true'; check $? "--budget: json is_error" "$out"
rm -f "$work/requests.log"
out=$(JGOOSE_BUDGET=5 "$bin" -p "COSTLY WRITE it" --yes 2>/dev/null)
[ "$(nreq)" = 2 ] && [ "$out" = "done writing" ]; check $? "JGOOSE_BUDGET under cap runs the turn" "$out"
"$bin" --budget nope -p x >/dev/null 2>&1; [ $? = 2 ]; check $? "bad --budget exits 2"

# /budget + /cost in the plain REPL
out=$(printf '/budget 1.5\nCOSTLY hi\n/cost\n/budget off\n/budget\n/quit\n' | "$bin" --plain 2>&1)
has "$out" '$1.50'; check $? "/budget sets cap" "$out"
has "$out" "1.0000 left"; check $? "/cost shows remaining budget" "$out"
has "$out" "budget: off"; check $? "/budget off" "$out"

# router: short prompt -> cheap, refactor prompt -> strong
rm -f "$work/requests.log"
out=$(JGOOSE_ROUTER=1 "$bin" -p "hi there" 2>&1)
has "$(cat "$work/requests.log")" '"model": "gpt-5.4-nano"'; check $? "router: short prompt uses cheap model"
has "$out" "router: cheap model gpt-5.4-nano"; check $? "router: announces model" "$out"
rm -f "$work/requests.log"
JGOOSE_ROUTER=1 "$bin" -p "please refactor the parser" >/dev/null 2>&1
has "$(cat "$work/requests.log")" '"model": "fake-model"'; check $? "router: refactor prompt uses strong model"
rm -f "$work/requests.log"
"$bin" -p "hi there" >/dev/null 2>&1
has "$(cat "$work/requests.log")" '"model": "fake-model"'; check $? "router off by default"
out=$(printf '/router on\n/router off\n/quit\n' | "$bin" --plain 2>&1)
has "$out" "cheap gpt-5.4-nano"; check $? "/router on shows models" "$out"
has "$out" "router: off"; check $? "/router off" "$out"

# local provider: no key, label local, cost 0, /local lists and switches
rm -f "$work/requests.log"
out=$(OPENAI_API_KEY= JGOOSE_PROVIDER=local JGOOSE_MODEL=fake-local:7b "$bin" -p "COSTLY local hi" --json 2>/dev/null)
has "$out" '"result":"pong: COSTLY local hi"'; check $? "local: answer" "$out"
has "$(cat "$work/requests.log")" '"auth": null'; check $? "local: no Authorization header"
has "$out" '"cost_usd":0'; check $? "local: cost 0" "$out"
out=$(printf '/local\n/local other:latest\n/quit\n' | OPENAI_API_KEY= JGOOSE_PROVIDER=local "$bin" --plain 2>&1)
has "$out" "fake-local:7b"; check $? "/local lists models" "$out"
has "$out" "model: local · other:latest"; check $? "/local <model> switches" "$out"
has "$(cat "$JGOOSE_HOME/config.json")" '"model":"other:latest"'; check $? "/local saves default"

echo "fails: $fails"
[ $fails = 0 ]
