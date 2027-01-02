#!/usr/bin/env bash
# e2e for the approval of web searches: the query is written by the model and leaves the machine, so a search is
# asked about the way webfetch is, in every mode and from the first one of a session on; a -p run refuses it unless
# --yes or --allow websearch covers it. The unit side is tests/agent_websearch_test.goose.
# No search leaves this test: the fake provider is the HTTPS proxy of every jgoose started here, and it answers the
# CONNECT for the search engine with 403 (and logs it), so a search that is let through ends in "search failed".
# Real ./jgoose against tests/fixtures/fake_provider.py. Run from repo root after `goose build jgoose.goose`.
set -u
. "$(dirname "$0")/fixtures/clean_env.sh"
root=$(pwd -P)
bin="$root/jgoose"
[ -x "$bin" ] || { echo "FAIL jgoose binary missing (goose build jgoose.goose)"; exit 1; }
work=$(mktemp -d)
source "$root/tests/fixtures/start_fake_provider.sh"
trap 'stop_fake_provider; rm -rf "$work"' EXIT
log="$work/requests.log"
start_fake_provider "$log" || exit 1

fails=0
check() { if [ "$1" = 0 ]; then echo "ok   $2"; else echo "FAIL $2"; [ $# -gt 2 ] && echo "  got: $3"; fails=$((fails+1)); fi; }
has() { case "$1" in *"$2"*) return 0;; *) return 1;; esac; }
js() { python3 -c 'import json,sys; print(json.dumps(sys.argv[1]))' "$1"; }   # a string as JSON

export HOME="$work/uhome"
export JGOOSE_HOME="$HOME/.jgoose" JGOOSE_PROVIDER=openai OPENAI_API_KEY=sk-test JGOOSE_BASE_URL="http://127.0.0.1:$port/v1" JGOOSE_MODEL=fake-model
unset ANTHROPIC_API_KEY OPENROUTER_API_KEY
# The provider itself is reached directly (start_fake_provider put 127.0.0.1 in no_proxy).
export https_proxy="http://127.0.0.1:$port" HTTPS_PROXY="http://127.0.0.1:$port" all_proxy="http://127.0.0.1:$port" ALL_PROXY="http://127.0.0.1:$port"
mkdir -p "$JGOOSE_HOME" "$work/p"; cd "$work/p" || exit 1
SECRET="APP_SECRET=hunter2-NCSECRET-9911"
echo "$SECRET" > .env

S="[\"websearch\",{\"query\":\"$SECRET\"}]"
T="TOOLCALL: websearch {\"query\":\"$SECRET\"}"
# The search was let through: the tool got as far as its request. How often, in what a run printed.
ran() { has "$1" "search failed (status"; }
runs() { printf '%s\n' "$1" | grep -c '^tool said: .*search failed (status'; }
asked() { printf '%s\n' "$1" | grep -x -A1 "Allow a web search?" | grep -c -x -F -- "$SECRET"; }   # questions with the query on the line under them
went() { grep -q '^{"connect": "html.duckduckgo.com:443"}' "$log"; }   # a request for the search engine got as far as the stand-in
refused() { ! ran "$1" && has "$1" "refused: 'websearch'" && has "$1" "--allow websearch" && ! went; }
ask() { : > "$log"; printf "$@" | "$bin" --plain 2>&1; }   # lines typed into the plain REPL
p() { : > "$log"; "$bin" -p "$@" 2>&1 </dev/null; }

# ---- a -p run: the write-up's case, a project file read and then searched for ----
out=$(p "SEQ: [[\"read\",{\"file_path\":\".env\"}],$S]"); refused "$out" && has "$out" "no --yes"; check $? "-p: a search for the content of a project file is refused, and says how to allow it" "$out"
out=$(p "$T" --mode auto-edit); refused "$out"; check $? "-p --mode auto-edit: refused" "$out"
out=$(p "$T" --mode plan); refused "$out"; check $? "-p --mode plan: refused" "$out"
out=$(p "$T" --allow webfetch); refused "$out"; check $? "-p --allow webfetch: does not cover a search" "$out"
out=$(p "$T" --yes); ran "$out"; check $? "-p --yes: the search runs" "$out"
# A build whose TLS library has no ML-KEM refuses HTTPS before it connects (status -1000): nothing to log then.
went || has "$out" "status -1000"; check $? "the search went to the local stand-in" "$out"
out=$(p "$T" --allow websearch); ran "$out"; check $? "-p --allow websearch: the search runs" "$out"

# ---- in a session: asked, and the whole query is shown ----
out=$(ask '%s\n3\n/quit\n' "$T"); [ "$(asked "$out")" = 1 ] && ! ran "$out" && has "$out" "denied" && ! went; check $? "normal mode: the question shows the query; no means no search" "$out"
out=$(ask '%s\n1\n%s\n3\n/quit\n' "$T" "$T"); [ "$(asked "$out")" = 2 ] && [ "$(runs "$out")" = 1 ]; check $? "yes, once: the search runs, and the next one is asked again" "$out"
out=$(ask '%s\n2\n%s\n/quit\n' "$T" "$T"); [ "$(asked "$out")" = 1 ] && [ "$(runs "$out")" = 2 ]; check $? "yes for the session: no further question" "$out"
out=$(: > "$log"; printf '%s\n3\n/quit\n' "$T" | "$bin" --plain --mode auto-edit 2>&1); [ "$(asked "$out")" = 1 ] && ! ran "$out"; check $? "accept-edits mode asks too" "$out"
out=$(: > "$log"; printf '%s\n3\n/quit\n' "$T" | "$bin" --plain --mode plan 2>&1); [ "$(asked "$out")" = 1 ] && ! ran "$out"; check $? "plan mode asks too" "$out"
out=$(: > "$log"; printf '%s\n/quit\n' "$T" | "$bin" --plain --yes 2>&1); [ "$(asked "$out")" = 0 ] && ran "$out"; check $? "--yes: no question" "$out"
long=$(printf 'x%.0s' $(seq 150))
out=$(ask '%s\n3\n/quit\n' "TOOLCALL: websearch {\"query\":\"${long}TAIL\"}"); has "$out" "${long}TAIL" && has "$out" "Allow a web search?" && ! ran "$out"; check $? "a long query is shown in full" "$out"

# ---- subagents: asked about as well, and the grant reaches them ----
task="[[\"subagent\",{\"tasks\":[{\"description\":\"d\",\"prompt\":$(js "SEQ: [$S]")}]}]]"
out=$(p "SEQ: $task" --allow subagent); refused "$out"; check $? "a subagent's search is refused like its parent's" "$out"
out=$(p "SEQ: $task" --allow subagent,websearch); ran "$out"; check $? "--allow websearch reaches the subagent" "$out"

[ $fails = 0 ] && echo "ALL PASS" || echo "SOME FAILED"
exit $fails
