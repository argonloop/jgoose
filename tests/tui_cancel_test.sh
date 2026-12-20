#!/usr/bin/env bash
# End-to-end: what may and may not cancel a running turn in the chat window (real ./jgoose in tmux + fake provider).
# Only a real Esc or Ctrl+C cancels. Scrolling, arrows, the mouse, pasted text and tool output never do.
# Usage: tests/tui_cancel_test.sh   (JGOOSE_BIN=path tests another binary)
set -u
root=$(pwd)
bin="${JGOOSE_BIN:-$root/jgoose}"
[ -x "$bin" ] || { echo "FAIL jgoose binary missing (goose build jgoose.goose)"; exit 1; }
command -v tmux >/dev/null || { echo "ok   skip: tmux unavailable"; exit 0; }
work=$(mktemp -d)
sock="jgoose-cancel-$$"
port=$((20000 + RANDOM % 20000))
python3 "$root/tests/fixtures/fake_provider.py" "$port" "$work/requests.log" 2>/dev/null &
srv=$!
trap 'tmux -L "$sock" kill-server 2>/dev/null; kill $srv 2>/dev/null; rm -rf "$work"' EXIT
for _ in $(seq 50); do (echo > /dev/tcp/127.0.0.1/$port) 2>/dev/null && break; sleep 0.1; done
unset ANTHROPIC_API_KEY OPENROUTER_API_KEY
export JGOOSE_PROVIDER=openai OPENAI_API_KEY=sk-test JGOOSE_BASE_URL="http://127.0.0.1:$port/v1" JGOOSE_MODEL=fake-model JGOOSE_SANDBOX=off
tmux -L "$sock" -f /dev/null new-session -d -s keep "sleep 300"

cap() { tmux -L "$sock" capture-pane -p -t "$1"; }
hex() { local s=$1; shift; tmux -L "$sock" send-keys -t "$s" -H "$@"; }
wait_for() { # session text seconds
    for _ in $(seq $(($3 * 10))); do cap "$1" | grep -qF -- "$2" && return 0; sleep 0.1; done; return 1; }
open_win() { # session flags
    mkdir -p "$work/$1/proj"
    tmux -L "$sock" new-session -d -x 120 -y 40 -s "$1" -c "$work/$1/proj" -e JGOOSE_HOME="$work/$1/home" "$bin $2"
    wait_for "$1" "normal" 10; }
say() { tmux -L "$sock" send-keys -t "$1" -l "$2"; sleep 0.3; tmux -L "$sock" send-keys -t "$1" Enter; }
report() { # session rc label
    if [ "$2" = 0 ]; then echo "ok   $3"; else echo "FAIL $3"; cap "$1" | grep -v '^ *$' | tail -15 | sed 's/^/  | /'; fi; }

# Sends the given key bytes while a 2s command runs; the turn must still finish.
survives() { local s=$1 label=$2; shift 2
    open_win "$s" --yes
    say "$s" "BASHCMD: touch started; sleep 2; echo fin\$((40+2))"
    for _ in $(seq 100); do [ -e "$work/$s/proj/started" ] && break; sleep 0.1; done
    sleep 0.3; hex "$s" "$@"
    wait_for "$s" "bash said: fin42" 8; report "$s" $? "$label"; }
# Same, but the turn must stop.
cancels() { local s=$1 label=$2; shift 2
    open_win "$s" --yes
    say "$s" "BASHCMD: touch started; sleep 6; touch finished"
    for _ in $(seq 100); do [ -e "$work/$s/proj/started" ] && break; sleep 0.1; done
    sleep 0.3; hex "$s" "$@"
    wait_for "$s" "cancelled" 3 && [ ! -e "$work/$s/proj/finished" ]; report "$s" $? "$label"; }

marker_case() {
    open_win mark --yes
    say mark "BASHCMD: echo '[cancelled by user]'"
    wait_for mark "bash said:" 6; report mark $? "tool output that mentions the cancel marker does not stop the turn"; }
tty_case() {
    open_win tty --yes
    say tty "BASHCMD: (exec 3</dev/tty) 2>/dev/null && echo has\$((1+1))tty || echo no\$((1+1))tty"
    wait_for tty "bash said: no2tty" 6; report tty $? "a command cannot open the user's terminal"; }
typeahead_case() {
    open_win ahead --yes
    say ahead "BASHCMD: touch started; sleep 2; echo fin\$((40+2))"
    for _ in $(seq 100); do [ -e "$work/ahead/proj/started" ] && break; sleep 0.1; done
    sleep 0.3; tmux -L "$sock" send-keys -t ahead -l "next question"
    wait_for ahead "bash said: fin42" 8 && cap ahead | grep -qF "next question"; report ahead $? "text typed while a command runs stays in the composer"; }
# Esc while a long session is being summarized stops the turn as well.
compact_case() {
    mkdir -p "$work/comp/home"; echo "{\"fetched_at\":$(date +%s),\"models\":[[\"openai/fake-model\",100,0,0]]}" > "$work/comp/home/models_cache.json"
    open_win comp --yes
    say comp "hello DELAY1"; wait_for comp "pong: hello" 6; sleep 0.5
    say comp "second question"; wait_for comp "compacting" 4; sleep 0.3; hex comp 1b; sleep 2
    cap comp | grep -q "compacting" && cap comp | grep -q "cancelled" && ! cap comp | grep -q "pong: second"; report comp $? "Esc while summarizing stops the turn"; }
# What a stopped reply already cost still counts, for /cost and --budget.
paid_case() {
    open_win paid --yes
    say paid "PAIDSLOW"; sleep 1.5; hex paid 1b; wait_for paid "cancelled" 2 && sleep 0.5 && cap paid | grep -qF '$0.5'; report paid $? "the cost of a reply stopped with Esc is counted"; }
# Esc during a /try check stops all checks and does not commit what it left behind.
trycheck_case() { local p="$work/tryc/proj"
    mkdir -p "$p"; (cd "$p" && git init -q -b main . && echo base > README && git add README && git -c user.name=t -c user.email=t@t commit -q -m base)
    open_win tryc ""
    say tryc "/try --check \"echo part >> README; echo x >> $work/tryc/started; sleep 5\" plain a | plain b"
    for _ in $(seq 120); do [ -e "$work/tryc/started" ] && break; sleep 0.1; done
    sleep 0.3; hex tryc 1b; wait_for tryc "cancelled" 3 && sleep 0.5 \
        && [ "$(grep -c x "$work/tryc/started")" = 1 ] && ! git -C "$p" log --format=%s jgoose-try/1 | grep -q "changes made by the check"; report tryc $? "Esc during a /try check stops the checks and commits nothing"; }
# Keys typed just before the permission box opens must not answer it.
prompt_case() { local s=$1 keys=$2 label=$3
    open_win "$s" ""
    say "$s" "DELAY1 BASHCMD: touch ran"
    for _ in $(seq 14); do tmux -L "$sock" send-keys -t "$s" -l "$keys"; sleep 0.1; done
    wait_for "$s" "Allow bash" 5; sleep 1
    [ ! -e "$work/$s/proj/ran" ] && cap "$s" | grep -q "Enter confirm" \
        && tmux -L "$sock" send-keys -t "$s" 1 && wait_for "$s" "bash said:" 6 && [ -e "$work/$s/proj/ran" ]
    report "$s" $? "$label"; }

{
    survives wheel  "mouse wheel does not cancel"        1b 5b 3c 36 34 3b 31 30 3b 31 30 4d &
    survives arrow  "arrow key does not cancel"          1b 5b 41 &
    survives stab   "Shift+Tab does not cancel"          1b 5b 5a &
    survives altk   "Alt+key does not cancel"            1b 62 &
    survives paste  "pasted control bytes do not cancel" 1b 5b 32 30 30 7e 61 03 62 1b 5b 32 30 31 7e &
    cancels  esc    "Esc cancels"                        1b &
    cancels  ctrlc  "Ctrl+C cancels"                     03 &
    cancels  mixed  "Esc after a wheel event cancels"    1b 5b 3c 36 34 3b 31 30 3b 31 30 4d 1b &
    marker_case &
    compact_case &
    paid_case &
    trycheck_case &
    typeahead_case &
    tty_case &
    prompt_case yes1 "1" "typed '1' does not approve a command before the box is shown" &
    prompt_case no3  "3" "typed '3' does not deny a command before the box is shown" &
    while [ "$(jobs -rp | wc -l)" -gt 1 ]; do sleep 0.2; done   # the provider job keeps running
} > "$work/report" 2>&1
sort "$work/report" | grep -E '^(ok|FAIL)'
grep -E '^  \|' "$work/report"
! grep -q '^FAIL' "$work/report"
