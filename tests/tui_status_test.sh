#!/usr/bin/env bash
# End-to-end: the status line of the chat window (real ./jgoose in tmux + fake provider).
# Usage: tests/tui_status_test.sh   (JGOOSE_BIN=path tests another binary)
set -u
root=$(pwd)
bin="${JGOOSE_BIN:-$root/jgoose}"
[ -x "$bin" ] || { echo "FAIL jgoose binary missing (goose build jgoose.goose)"; exit 1; }
command -v tmux >/dev/null || { echo "ok   skip: tmux unavailable"; exit 0; }
work=$(mktemp -d)
sock="jgoose-status-$$"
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
    tmux -L "$sock" has-session -t "$1" 2>/dev/null || return 1
    for _ in $(seq $(($3 * 10))); do cap "$1" | grep -qF -- "$2" && return 0; sleep 0.1; done; return 1; }
need() { wait_for "$@" || check 1 "$1 shows '$2'" "$(cap "$1")"; }   # later checks mean nothing without it
open_win() { # session flags
    mkdir -p "$work/$1/proj"
    tmux -L "$sock" new-session -d -x 120 -y 40 -s "$1" -c "$work/$1/proj" -e JGOOSE_HOME="$work/$1/home" "$bin $2"
    wait_for "$1" "normal" 10; }
say() { tmux -L "$sock" send-keys -t "$1" -l "$2"; sleep 0.3; tmux -L "$sock" send-keys -t "$1" Enter; }
fails=0
check() { if [ "$1" = 0 ]; then echo "ok   $2"; else echo "FAIL $2"; echo "$3"; fails=$((fails+1)); fi; }
dots() { cap "$1" | grep -B1 -A1 -F 'tokens' | cut -c1-12; }

below() { awk '/╰/{s=""} {s=s $0 "\n"} END{printf "%s", s}'; }   # from the bottom edge of the input box down

status_part() {
    open_win run --yes; open_win stop --yes
    tmux -L "$sock" new-session -d -x 90 -y 18 -s small -c "$work/run/proj" -e JGOOSE_HOME="$work/small" "$bin --yes"; wait_for small normal 10
    say run 'BASHCMD: sleep 3'; say stop 'BASHCMD: sleep 30'; say small 'BASHCMD: sleep 3'
    wait_for run 'Running sleep 3' 5; check $? "names the running command" "$(cap run)"
    # several samples: two that are one spinner lap (0.52s) apart look the same
    a=$(dots run); b=$a; for _ in 1 2 3 4 5 6; do sleep 0.15; b=$(dots run); [ "$a" != "$b" ] && break; done
    sleep 1.1; s=$(cap run)
    [ -n "$a" ] && [ "$a" != "$b" ]; check $? "the loader moves while a command runs" "$a / $b"
    case "$s" in *"1s · "*|*"2s · "*) true;; *) false;; esac; check $? "the clock runs while a command runs" "$s"
    cap small | grep -F 'Running sleep 3' | grep -qF 'esc to stop'; check $? "one line in a small window" "$(cap small)"
    hex stop 1b; wait_for stop 'Stopped after' 5; check $? "says when the turn was stopped" "$(cap stop)"
    wait_for run 'Done in 3s' 8; check $? "says when the turn is done" "$(cap run)"
    a=$(cap run); sleep 1; [ "$a" = "$(cap run)" ]; check $? "nothing moves when idle" "$a"
}
# the task list: under the input box, without the finished tasks, gone when the turn is over
tasks_part() {
    open_win todo --yes; say todo 'TODOSEQ'
    need todo 'first task' 5; s=$(cap todo)
    b=$(echo "$s" | grep -n '╰' | tail -1 | cut -d: -f1); r=$(echo "$s" | grep -n 'first task' | tail -1 | cut -d: -f1); m=$(echo "$s" | grep -n 'fake-model' | tail -1 | cut -d: -f1)
    [ -n "$b" ] && [ "${r:-0}" -gt "$b" ] && [ "$r" -lt "$m" ]; check $? "tasks are listed between the input box and the bottom line" "$s"
    need todo 'Running sleep 2.1' 6; s=$(cap todo | below); ! echo "$s" | grep -q 'first task' && echo "$s" | grep -q 'second task'; check $? "a finished task leaves the list" "$(cap todo)"
    need todo 'Done in' 8; sleep 0.3; ! cap todo | below | grep -q 'task'; check $? "the list is gone when the turn is done, also with open tasks" "$(cap todo)"
    say todo 'BASHCMD: sleep 2'; need todo 'Running sleep 2' 5; s=$(cap todo); ! echo "$s" | below | grep -q 'task' && ! echo "$s" | grep -q '/2\]'; check $? "and does not come back in the next turn" "$s"
}
# a stopped turn, and a later turn that only looks at the list
later_part() {
    open_win todo2 --yes; say todo2 'TODOSEQ'; need todo2 'Running sleep 2' 6; hex todo2 1b; need todo2 'Stopped after' 5
    say todo2 'BASHCMD: sleep 2'; need todo2 'Running sleep 2' 5; s=$(cap todo2); ! echo "$s" | below | grep -q 'task' && ! echo "$s" | grep -q '/2\]'; check $? "tasks of a stopped turn do not come back in the next one" "$s"
    need todo2 'Done in' 6
    say todo2 'SEQ: [["todo",{"action":"list"}],["bash",{"command":"sleep 2.2"}]]'; need todo2 'Running sleep 2.2' 5; s=$(cap todo2); ! echo "$s" | below | grep -q 'task' && ! echo "$s" | grep -q '/2\]'; check $? "nor when the model only looks at the list" "$s"
    need todo2 'Done in' 6
    say todo2 'SEQ: [["todo",{"action":"update","id":2,"status":"in_progress"}],["bash",{"command":"sleep 2.3"}]]'; need todo2 'Running sleep 2.3' 5; s=$(cap todo2); echo "$s" | below | grep -q 'second task' && ! echo "$s" | below | grep -q 'first task'; check $? "an old task the model works on again is listed" "$s"
}
long_part() {
    # long commands
    tmux -L "$sock" new-session -d -x 80 -y 18 -s thin -c "$work/run/proj" -e JGOOSE_HOME="$work/thin" "$bin --yes"; wait_for thin normal 10
    say thin 'BASHCMD: sleep 3; echo aaaaaaaaaabbbbbbbbbbccccccccccddddddddddeeeeeeeeeeffffffffffgggggggggghhhhhhhhhhiiiiiiiiii'
    need thin 'Running sleep 3' 5; s=$(cap thin); echo "$s" | grep -F 'Running sleep 3' | grep -qF 'esc to stop'; check $? "a long command leaves room for the clock and the stop hint" "$s"
    open_win long --yes; pad=$(printf '%210s' ''); say long "SEQ: [[\"bash\",{\"command\":\":$pad; true npm test\"}],[\"bash\",{\"command\":\"sleep 2.4\"}]]"
    need long 'Running sleep 2.4' 5; cap long | grep -qF ' passed'; check $? "a test run at the end of a long command is mentioned" "$(cap long)"
}

# the parts use windows of their own, so they run side by side
parts="status tasks later long"
for p in $parts; do (trap - EXIT; fails=0; ${p}_part; exit $fails) > "$work/$p.out" 2>&1 & eval "pid_$p=$!"; done
for p in $parts; do eval "wait \$pid_$p" || fails=1; cat "$work/$p.out"; done
[ $fails = 0 ]
