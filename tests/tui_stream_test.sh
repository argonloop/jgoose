#!/usr/bin/env bash
# End-to-end: streamed text flows into the chat window (real ./jgoose in tmux + fake provider).
# The provider sends 300 numbered words in one piece (BIGCHUNK) and ends the reply 2s later.
# Usage: tests/tui_stream_test.sh   (JGOOSE_BIN=path tests another binary)
set -u
. "$(dirname "$0")/fixtures/clean_env.sh"
root=$(pwd)
bin="${JGOOSE_BIN:-$root/jgoose}"
[ -x "$bin" ] || { echo "FAIL jgoose binary missing (goose build jgoose.goose)"; exit 1; }
command -v tmux >/dev/null || { echo "ok   skip: tmux unavailable"; exit 0; }
work=$(mktemp -d)
sock="jgoose-stream-$$"
fails=0
source "$root/tests/fixtures/start_fake_provider.sh"
trap 'tmux -L "$sock" kill-server 2>/dev/null; stop_fake_provider; rm -rf "$work"' EXIT
start_fake_provider "$work/requests.log" || exit 1
unset ANTHROPIC_API_KEY OPENROUTER_API_KEY TMUX
export JGOOSE_PROVIDER=openai OPENAI_API_KEY=sk-test JGOOSE_BASE_URL="http://127.0.0.1:$port/v1" JGOOSE_MODEL=fake-model JGOOSE_SANDBOX=off
tmux -L "$sock" -f /dev/null new-session -d -s keep "sleep 300"

cap() { tmux -L "$sock" capture-pane -p -t "$1"; }
wait_for() { # session text seconds
    for _ in $(seq $(($3 * 10))); do cap "$1" | grep -qF -- "$2" && return 0; sleep 0.1; done; return 1; }
open_win() { # session
    mkdir -p "$work/$1/proj"
    tmux -L "$sock" new-session -d -x 120 -y 40 -s "$1" -c "$work/$1/proj" -e JGOOSE_HOME="$work/$1/home" "$bin"
    wait_for "$1" "normal" 10; }
say() { tmux -L "$sock" send-keys -t "$1" -l "$2"; sleep 0.3; tmux -L "$sock" send-keys -t "$1" Enter; }
# Number of the last whole word on screen, 0 when there is none.
last_word() { local n; n=$(cap "$1" | grep -oE 'w[0-9]{3}' | tail -1); n=${n#w}; echo $((10#${n:-0})); }
report() { # session rc label
    if [ "$2" = 0 ]; then echo "ok   $3"; return; fi
    fails=$((fails + 1)); echo "FAIL $3"; cap "$1" | grep -v '^ *$' | tail -15 | sed 's/^/  | /'; }

flow_case() {
    local n prev=0 steps=0 back=0 early=1 seen=""
    open_win flow; say flow "BIGCHUNK"
    for _ in $(seq 400); do
        n=$(last_word flow)
        [ "$n" -lt "$prev" ] && back=1
        if [ "$n" -gt "$prev" ]; then
            seen="$seen $n"; [ "$n" -lt 300 ] && steps=$((steps + 1))
            prev=$n
        fi
        if [ "$n" = 300 ]; then cap flow | grep -qF "esc interrupt" && early=0; break; fi
        sleep 0.02
    done
    [ "$steps" -ge 5 ]; report flow $? "one large piece of text appears in several steps (words seen:$seen)"
    [ "$back" = 0 ] && [ "$prev" = 300 ]; report flow $? "the text only grows and is shown to its end"
    [ "$early" = 0 ]; report flow $? "the text is complete on screen before the reply ends"; }
esc_case() {
    local n=0
    open_win esc; say esc "BIGCHUNK"
    for _ in $(seq 400); do n=$(last_word esc); [ "$n" -gt 0 ] && break; sleep 0.02; done
    tmux -L "$sock" send-keys -t esc -H 1b
    [ "$n" -gt 0 ] && wait_for esc "cancelled" 2 && [ "$(last_word esc)" = 300 ]
    report esc $? "Esc while text flows in stops the turn and shows all text received so far"; }

flow_case; esc_case
[ $fails = 0 ] && echo "ALL PASS" || { echo "$fails FAILED"; exit 1; }
