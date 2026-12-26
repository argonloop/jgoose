#!/usr/bin/env bash
# End-to-end: what may and may not cancel a running turn in the chat window (real ./jgoose in tmux + fake provider).
# Only a real Esc or Ctrl+C cancels. Scrolling, arrows, the mouse, pasted text and tool output never do.
# Usage: tests/tui_cancel_test.sh   (JGOOSE_BIN=path tests another binary)
set -u
. "$(dirname "$0")/fixtures/clean_env.sh"
root=$(pwd)
bin="${JGOOSE_BIN:-$root/jgoose}"
[ -x "$bin" ] || { echo "FAIL jgoose binary missing (goose build jgoose.goose)"; exit 1; }
command -v tmux >/dev/null || { echo "ok   skip: tmux unavailable"; exit 0; }
work=$(mktemp -d)
sock="jgoose-cancel-$$"
source "$root/tests/fixtures/start_fake_provider.sh"
trap 'tmux -L "$sock" kill-server 2>/dev/null; stop_fake_provider; rm -rf "$work"' EXIT
start_fake_provider "$work/requests.log" || exit 1
unset ANTHROPIC_API_KEY OPENROUTER_API_KEY
export JGOOSE_PROVIDER=openai OPENAI_API_KEY=sk-test JGOOSE_BASE_URL="http://127.0.0.1:$port/v1" JGOOSE_MODEL=fake-model JGOOSE_SANDBOX=off JGOOSE_MAX_PARALLEL=1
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
    open_win "$s" "--allow bash"
    say "$s" "BASHCMD: touch started; sleep 2; echo fin\$((40+2))"
    for _ in $(seq 100); do [ -e "$work/$s/proj/started" ] && break; sleep 0.1; done
    sleep 0.3; hex "$s" "$@"
    wait_for "$s" "bash said: fin42" 8; report "$s" $? "$label"; }
# Same, but the turn must stop, and the header must not call it failed.
cancels() { local s=$1 label=$2; shift 2
    open_win "$s" "--allow bash"
    say "$s" "BASHCMD: touch started; sleep 6; touch finished"
    for _ in $(seq 100); do [ -e "$work/$s/proj/started" ] && break; sleep 0.1; done
    sleep 0.3; hex "$s" "$@"
    wait_for "$s" "cancelled" 3 && [ ! -e "$work/$s/proj/finished" ] && wait_for "$s" "Stopped after" 3 \
        && ! cap "$s" | grep -qF "● failed"; report "$s" $? "$label"; }

marker_case() {
    open_win mark "--allow bash"
    say mark "BASHCMD: echo '[cancelled by user]'"
    wait_for mark "bash said:" 6; report mark $? "tool output that mentions the cancel marker does not stop the turn"; }
tty_case() {
    open_win tty "--allow bash"
    say tty "BASHCMD: (exec 3</dev/tty) 2>/dev/null && echo has\$((1+1))tty || echo no\$((1+1))tty"
    wait_for tty "bash said: no2tty" 6; report tty $? "a command cannot open the user's terminal"; }
typeahead_case() {
    open_win ahead "--allow bash"
    say ahead "BASHCMD: touch started; sleep 2; echo fin\$((40+2))"
    for _ in $(seq 100); do [ -e "$work/ahead/proj/started" ] && break; sleep 0.1; done
    sleep 0.3; tmux -L "$sock" send-keys -t ahead -l "next question"
    wait_for ahead "bash said: fin42" 8 && cap ahead | grep -qF "next question"; report ahead $? "text typed while a command runs stays in the composer"; }
# Typed text shows while the command still runs, not when it ends, and Enter queues it.
echo_case() {
    open_win echo "--allow bash"
    say echo "BASHCMD: touch started; sleep 5; touch finished"
    for _ in $(seq 100); do [ -e "$work/echo/proj/started" ] && break; sleep 0.1; done
    sleep 0.3; tmux -L "$sock" send-keys -t echo -l "typed now"
    wait_for echo "typed now" 1 && tmux -L "$sock" send-keys -t echo Enter && wait_for echo "queued: typed now" 1 \
        && [ ! -e "$work/echo/proj/finished" ]; report echo $? "text typed while a command runs shows at once and can be queued"; }
# A paste that arrives in pieces: control bytes in a later piece are still pasted text, and the text reaches the composer.
split_paste_case() {
    open_win split "--allow bash"
    say split "BASHCMD: touch started; sleep 3; echo fin\$((40+2))"
    for _ in $(seq 100); do [ -e "$work/split/proj/started" ] && break; sleep 0.1; done
    sleep 0.3; hex split 1b 5b 32 30 30 7e 70 61 73; sleep 0.4; hex split 03 74 65; sleep 0.4; hex split 64 1b 5b 32 30 31 7e
    wait_for split "bash said: fin42" 8 && cap split | grep -qE '❯ pas.?ted'; report split $? "a paste that arrives in pieces does not cancel and stays in the composer"; }
# A paste that never ends must not hold up the command's own timeout.
stalled_paste_case() { local i
    open_win stall "--allow bash"
    say stall 'SEQ: [["bash",{"command":"touch started; sleep 7; touch finished","timeout_ms":2000}]]'
    for _ in $(seq 100); do [ -e "$work/stall/proj/started" ] && break; sleep 0.1; done
    hex stall 1b 5b 32 30 30 7e 61
    for i in $(seq 9); do sleep 0.9; hex stall 61; done &
    wait_for stall "timed out after 2000" 5 && [ ! -e "$work/stall/proj/finished" ]; report stall $? "an unfinished paste does not delay the command timeout"
    wait; }
# Enter during a turn queues the message. It is sent when the turn completes, and a draft typed after it stays.
queue_case() {
    open_win queue ""
    say queue "DELAY4"; sleep 0.5; say queue "next question"
    wait_for queue "queued: next question" 2 && tmux -L "$sock" send-keys -t queue -l "my draft" \
        && wait_for queue "pong: next question" 12 && sleep 0.5 \
        && ! cap queue | grep -qF "queued:" && cap queue | grep -qF "❯ my draft"; report queue $? "a message queued during a turn is sent after it, the draft stays"; }
# After a stopped or denied turn the queued text is back in the composer and was not sent.
unsent() { wait_for "$1" "Queued text not sent" 4 && sleep 1.5 && cap "$1" | grep -qF "❯ next question" \
    && ! cap "$1" | grep -qF "queued:" && ! cap "$1" | grep -qF "pong: next question"; }
queue_esc_case() {
    open_win qesc ""
    say qesc "PAIDSLOW"; sleep 0.5; say qesc "next question"
    wait_for qesc "queued: next question" 2 && hex qesc 1b && unsent qesc; report qesc $? "Esc puts a queued message back into the composer"; }
queue_empty_case() {
    open_win qempty ""
    say qempty "PAIDSLOW"; sleep 0.5; say qempty "next question"
    wait_for qempty "queued: next question" 2 && tmux -L "$sock" send-keys -t qempty -l "my t" && tmux -L "$sock" send-keys -t qempty Left && wait_for qempty "empty reply" 6 && unsent qempty \
        && tmux -L "$sock" send-keys -t qempty -l "draf" && wait_for qempty "my draft" 2; report qempty $? "an empty reply puts a queued message back into the composer"; }
queue_deny_case() {
    open_win qdeny ""
    say qdeny "DELAY1 BASHCMD: touch ran"; say qdeny "next question"
    wait_for qdeny "Run this command in" 5 && sleep 1 && hex qdeny 1b && unsent qdeny && [ ! -e "$work/qdeny/proj/ran" ]
    report qdeny $? "denying a tool call puts a queued message back into the composer"; }
queue_slash_case() {
    open_win qslash ""
    say qslash "PAIDSLOW"; sleep 0.5; say qslash "/cost"
    wait_for qslash "Commands can't be queued" 2 && cap qslash | grep -qF "❯ /cost" && ! cap qslash | grep -qF "queued: /cost"
    report qslash $? "a slash command is not queued during a turn"; }
# Shift+Tab during a turn counts from the next tool call on: after leaving accept-edits, a write asks first.
mode_case() {
    open_win mode ""
    hex mode 1b 5b 5a; wait_for mode "accept edits" 3
    say mode 'DELAY1 SEQ: [["write",{"file_path":"m.txt","content":"x"}]]'; sleep 0.3
    hex mode 1b 5b 5a; sleep 0.1; hex mode 1b 5b 5a   # accept edits -> plan -> normal
    wait_for mode "Allow write" 5 && [ ! -e "$work/mode/proj/m.txt" ]; report mode $? "leaving accept-edits during a turn makes the next write ask"; }
paste() { # session text: for long messages, typing them can outlast the waits
    printf '%s' "$2" > "$work/$1.msg"
    tmux -L "$sock" load-buffer -b "$1" "$work/$1.msg"; tmux -L "$sock" paste-buffer -p -b "$1" -t "$1"; sleep 0.5; tmux -L "$sock" send-keys -t "$1" Enter; }
started() { for _ in $(seq 100); do [ -e "$work/$1/proj/started" ] && return 0; sleep 0.1; done; return 1; }
# Plan mode switched on while a subagent waits for a free slot: it never starts.
pending_case() { local one two
    one='SEQ: [[\"bash\",{\"command\":\"touch started; sleep 4\"}]]'; two='SEQ: [[\"bash\",{\"command\":\"touch second\"}]]'
    open_win pend "--allow bash,subagent"
    paste pend 'SEQ: [["subagent",{"tasks":[{"description":"a","prompt":"'"$one"'"},{"description":"b","prompt":"'"$two"'"}]}]]'
    started pend && hex pend 1b 5b 5a && sleep 0.1 && hex pend 1b 5b 5a   # normal -> accept edits -> plan
    wait_for pend "not started: plan mode" 12 && [ ! -e "$work/pend/proj/second" ]; report pend $? "plan mode keeps waiting subagents from starting"; }
# /until: the check runs after plan mode was left during the turn, and is reported as not run after it was switched on.
until_case() {
    open_win unt "--allow bash,write"
    say unt "/until touch checked"; sleep 0.5
    hex unt 1b 5b 5a; sleep 0.1; hex unt 1b 5b 5a; wait_for unt "plan mode on" 3
    say unt 'DELAY1 SEQ: [["write",{"file_path":"m.txt","content":"x"}]]'; sleep 0.3; hex unt 1b 5b 5a
    wait_for unt "check passed" 8 && [ -e "$work/unt/proj/checked" ]; report unt $? "/until runs its check after plan mode was left during the turn"
    rm -f "$work/unt/proj/checked"; sleep 0.5
    say unt 'SEQ: [["bash",{"command":"touch started; sleep 2"}]]'; started unt; hex unt 1b 5b 5a; sleep 0.1; hex unt 1b 5b 5a
    wait_for unt "the check was not run" 8 && [ ! -e "$work/unt/proj/checked" ]; report unt $? "/until does not run its check in plan mode and says so"
    sleep 0.5; hex unt 1b 5b 5a; sleep 0.3; say unt "hello"
    for _ in $(seq 80); do [ -e "$work/unt/proj/checked" ] && break; sleep 0.1; done; sleep 0.5
    grep -l '"task": *"SEQ: .*touch started' "$work"/unt/home/receipts/*.json >/dev/null 2>&1; report unt $? "the check that plan mode held back runs in the next turn, for the original task"; }
# A command that fails after plan mode was switched back on still owes the check.
until_late_case() {
    open_win late "--allow bash"
    say late "/until touch checked"; sleep 0.5
    hex late 1b 5b 5a; sleep 0.1; hex late 1b 5b 5a; wait_for late "plan mode on" 3
    say late 'DELAY1 SEQ: [["bash",{"command":"touch started; sleep 6","timeout_ms":2000}]]'; sleep 0.3; hex late 1b 5b 5a
    started late; hex late 1b 5b 5a; sleep 0.1; hex late 1b 5b 5a
    wait_for late "the check was not run" 8 && [ ! -e "$work/late/proj/checked" ]; report late $? "/until reports the check as not run after a command timed out in plan mode"; }
# An edit too long for the approval box is printed in full above it, and replace_all is named in the box.
long_edit_case() { local rows='' i
    for i in $(seq 60); do rows="${rows}row$i\\n"; done
    open_win longed ""
    # pasted, not typed: the window redraws on every key, so typing this much can outlast the wait below
    printf '%s' 'SEQ: [["write",{"file_path":"long.txt","content":"'"$rows"'"}]]' > "$work/longed.msg"
    tmux -L "$sock" load-buffer -b longed "$work/longed.msg"; tmux -L "$sock" paste-buffer -p -b longed -t longed; sleep 0.5
    tmux -L "$sock" send-keys -t longed Enter
    wait_for longed "Allow write" 5 && sleep 1 && cap longed | grep -qF "… rows 1-" && cap longed | grep -qF "+ row60" \
        && hex longed 1b 5b 36 7e && wait_for longed "… rows 2" 2 && hex longed 1b 5b 36 7e && hex longed 1b 5b 36 7e && wait_for longed "62 of 62" 2 \
        && hex longed 1b 5b 35 7e && hex longed 1b 5b 35 7e && hex longed 1b 5b 35 7e && wait_for longed "… rows 1-" 2 \
        && hex longed 1b && wait_for longed "denied" 3 && [ ! -e "$work/longed/proj/long.txt" ]
    report longed $? "a long edit is shown in full and can be scrolled in the approval box"
    sleep 0.5   # the denied turn has to end first
    say longed 'SEQ: [["edit",{"file_path":"a.txt","old_string":"x","new_string":"y","replace_all":true}]]'
    wait_for longed "Allow edit" 5 && cap longed | grep -qF "(replaces every occurrence)"; report longed $? "the approval says when an edit replaces every occurrence"; }
# Enter on a partial name only completes a command that changes the conversation. The second Enter runs it.
clear_case() {
    open_win clear ""
    say clear "hello"; wait_for clear "pong: hello" 6; sleep 0.5
    say clear "/c"
    wait_for clear "Enter again to run /clear" 3 && cap clear | grep -qF "pong: hello" \
        && tmux -L "$sock" send-keys -t clear Enter && wait_for clear "Return to the previous one with /resume" 3 \
        && ! cap clear | grep -qF "pong: hello"; report clear $? "/c + Enter completes /clear, a second Enter runs it and says how to return"; }
# Esc while a long session is being summarized stops the turn as well.
compact_case() {
    mkdir -p "$work/comp/home"; echo "{\"fetched_at\":$(date +%s),\"models\":[[\"openai/fake-model\",100,0,0]]}" > "$work/comp/home/models_cache.json"
    open_win comp ""
    say comp "hello DELAY1"; wait_for comp "pong: hello" 6; sleep 0.5
    say comp "second question"; wait_for comp "compacting" 4; sleep 0.3; hex comp 1b; sleep 2
    cap comp | grep -q "compacting" && cap comp | grep -q "cancelled" && ! cap comp | grep -q "pong: second"; report comp $? "Esc while summarizing stops the turn"; }
# What a stopped reply already cost still counts, for /cost and --budget.
paid_case() {
    open_win paid ""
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
    wait_for "$s" "Run this command in" 5; sleep 1
    [ ! -e "$work/$s/proj/ran" ] && cap "$s" | grep -q "Enter confirm" \
        && tmux -L "$sock" send-keys -t "$s" 1 && wait_for "$s" "bash said:" 6 && [ -e "$work/$s/proj/ran" ]
    report "$s" $? "$label"; }
# The box opens in the middle of a paste: the rest of the paste and the Enter typed after it must not answer it.
prompt_paste_case() {
    open_win ppaste ""
    say ppaste "DELAY1 BASHCMD: touch ran"; sleep 0.4; hex ppaste 1b 5b 32 30 30 7e 70 61 73
    wait_for ppaste "Run this command in" 5; sleep 0.8; hex ppaste 74 65 64 1b 5b 32 30 31 7e 0d; sleep 1
    [ ! -e "$work/ppaste/proj/ran" ] && cap ppaste | grep -q "Enter confirm" \
        && tmux -L "$sock" send-keys -t ppaste 1 && wait_for ppaste "bash said:" 6 && [ -e "$work/ppaste/proj/ran" ]
    report ppaste $? "Enter after a paste that was still arriving does not approve a command"; }
# Ctrl+C right after the last piece of a paste, while a check runs that does not read the keyboard: both count.
paste_cancel_case() {
    open_win pcancel "--allow write"
    say pcancel "/until touch checking; sleep 5; touch checked"; sleep 0.5
    say pcancel 'DELAY1 SEQ: [["write",{"file_path":"m.txt","content":"x"}]]'
    sleep 0.4; hex pcancel 1b 5b 32 30 30 7e 70 61 73
    for _ in $(seq 100); do [ -e "$work/pcancel/proj/checking" ] && break; sleep 0.1; done
    sleep 0.3; hex pcancel 74 65 64 1b 5b 32 30 31 7e 03
    wait_for pcancel "❯ pasted" 4 && [ ! -e "$work/pcancel/proj/checked" ]; report pcancel $? "Ctrl+C right after a paste cancels and keeps the whole paste"; }

room() { while [ "$(jobs -rp | wc -l)" -gt 5 ]; do sleep 0.2; done; }   # too many windows at once make the waits run out on a small machine

{
    survives wheel  "mouse wheel does not cancel"        1b 5b 3c 36 34 3b 31 30 3b 31 30 4d &
    survives arrow  "arrow key does not cancel"          1b 5b 41 &
    survives stab   "Shift+Tab does not cancel"          1b 5b 5a &
    survives altk   "Alt+key does not cancel"            1b 62 &
    survives paste  "pasted control bytes do not cancel" 1b 5b 32 30 30 7e 61 03 62 1b 5b 32 30 31 7e &
    cancels  esc    "Esc cancels"                        1b &
    cancels  ctrlc  "Ctrl+C cancels"                     03 &
    cancels  mixed  "Esc after a wheel event cancels"    1b 5b 3c 36 34 3b 31 30 3b 31 30 4d 1b &
    room
    marker_case &
    compact_case &
    paid_case &
    trycheck_case &
    echo_case &
    split_paste_case &
    stalled_paste_case &
    prompt_paste_case &
    paste_cancel_case &
    typeahead_case &
    queue_case &
    queue_esc_case &
    room
    queue_deny_case &
    queue_empty_case &
    pending_case &
    until_case &
    until_late_case &
    queue_slash_case &
    room
    mode_case &
    long_edit_case &
    clear_case &
    tty_case &
    prompt_case yes1 "1" "typed '1' does not approve a command before the box is shown" &
    prompt_case no3  "3" "typed '3' does not deny a command before the box is shown" &
    while [ "$(jobs -rp | wc -l)" -gt 1 ]; do sleep 0.2; done   # the provider job keeps running
} > "$work/report" 2>&1
sort "$work/report" | grep -E '^(ok|FAIL)'
grep -E '^  \|' "$work/report"
! grep -q '^FAIL' "$work/report"
