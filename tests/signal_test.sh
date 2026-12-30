#!/usr/bin/env bash
# End-to-end: prompts from the phone in the chat window (real ./jgoose in tmux + fake signal-cli + fake provider).
# No real Signal account is used: the test stops if the fake is not the signal-cli that would run.
# Usage: tests/signal_test.sh   (JGOOSE_BIN=path tests another binary)
set -u
. "$(dirname "$0")/fixtures/clean_env.sh"
root=$(pwd)
bin="${JGOOSE_BIN:-$root/jgoose}"
[ -x "$bin" ] || { echo "FAIL jgoose binary missing (goose build jgoose.goose)"; exit 1; }
command -v tmux >/dev/null || { echo "ok   skip: tmux unavailable"; exit 0; }
work=$(mktemp -d)
sock="jgoose-signal-$$"
fails=0
source "$root/tests/fixtures/start_fake_provider.sh"
trap 'tmux -L "$sock" kill-server 2>/dev/null; stop_fake_provider; rm -rf "$work"' EXIT
start_fake_provider "$work/requests.log" || exit 1
unset ANTHROPIC_API_KEY OPENROUTER_API_KEY TMUX
export JGOOSE_PROVIDER=openai OPENAI_API_KEY=sk-test JGOOSE_BASE_URL="http://127.0.0.1:$port/v1" JGOOSE_MODEL=fake-model JGOOSE_SANDBOX=off

# The fake answers the handshake, logs every request and prints the lines appended to $FAKE_DIR/events.
# It names new groups G1=, G2=, ... when $FAKE_DIR/groups exists. Without that file jgoose falls back to Note to Self.
mkdir "$work/bin"
cat > "$work/bin/signal-cli" <<'EOF'
#!/usr/bin/env python3
import json, os, sys, threading, time
d = os.environ['FAKE_DIR']
lock = threading.Lock()
with open(d + '/pid', 'w') as f:
    f.write(str(os.getpid()))

def out(line):
    with lock:
        sys.stdout.write(line + '\n')
        sys.stdout.flush()

def events():
    with open(d + '/events', encoding='utf-8') as f:
        part = ''
        while True:
            part += f.readline()
            if part.endswith('\n'):
                out(part.strip())
                part = ''
            else:
                time.sleep(0.05)

for line in sys.stdin:
    with open(d + '/requests', 'a', encoding='utf-8') as f:
        f.write(line)
    r = json.loads(line)
    res = {'timestamp': 1}
    if r['method'] == 'listAccounts':
        res = [{'number': '+15550100123', 'aci': 'A1'}]
    elif r['method'] == 'subscribeReceive':
        res = 0
    elif r['method'] == 'updateGroup' and os.path.exists(d + '/groups'):
        with open(d + '/requests', encoding='utf-8') as f:
            n = sum(json.loads(x)['method'] == 'updateGroup' for x in f)
        res = {'groupId': 'G%d=' % n, 'timestamp': 1}
    out(json.dumps({'jsonrpc': '2.0', 'result': res, 'id': r['id']}))
    if r['method'] == 'subscribeReceive':
        threading.Thread(target=events, daemon=True).start()
EOF
# phone.py FILE TEXT [GROUP]: appends a message to Note to Self or to a group, as a linked device receives it.
cat > "$work/phone.py" <<'EOF'
import json, sys, time
me, now = '+15550100123', int(time.time() * 1000)
sent = {'destination': me, 'destinationNumber': me, 'timestamp': now, 'message': sys.argv[2]}
if len(sys.argv) > 3 and sys.argv[3]:
    sent.update(destination=None, destinationNumber=None, groupInfo={'groupId': sys.argv[3], 'type': 'DELIVER'})
env = {'source': me, 'sourceNumber': me, 'timestamp': now, 'syncMessage': {'sentMessage': sent}}
with open(sys.argv[1], 'a', encoding='utf-8') as f:
    f.write(json.dumps({'jsonrpc': '2.0', 'method': 'receive', 'params': {'subscription': 0, 'result': {'envelope': env, 'account': me}}}) + '\n')
EOF
chmod +x "$work/bin/signal-cli"

tmux -L "$sock" -f /dev/null new-session -d -s keep "sleep 300"
# Several arguments: tmux runs them directly. Through the login shell, the real signal-cli could come first in PATH.
tmux -L "$sock" new-session -d -s which /usr/bin/env PATH="$work/bin:$PATH" /bin/sh -c "command -v signal-cli > '$work/which'"
for _ in $(seq 50); do [ -s "$work/which" ] && break; sleep 0.1; done
[ "$(cat "$work/which" 2>/dev/null)" = "$work/bin/signal-cli" ] || { echo "FAIL the fake signal-cli would not run; stopped"; exit 1; }

cap() { tmux -L "$sock" capture-pane -p -t "$1" | tee -a "$work/screens"; }
wait_for() { # session text seconds
    for _ in $(seq $(($3 * 10))); do cap "$1" | grep -qF -- "$2" && return 0; sleep 0.1; done; return 1; }
say() { tmux -L "$sock" send-keys -t "$1" -l "$2"; sleep 0.3; tmux -L "$sock" send-keys -t "$1" Enter; }
phone() { python3 "$work/phone.py" "$work/$1/events" "$2" "${3:-}"; }   # session text [group]
in_group() { # session group text count: was this text sent to the group that many times, within 10 seconds?
    for _ in $(seq 100); do
        [ "$(grep -F -- "\"groupId\":\"$2\"" "$work/$1/requests" | grep -cF -- "$3")" = "$4" ] && return 0; sleep 0.1
    done; return 1; }
got() { grep -qF -- "$2" "$work/$1/requests"; }   # was this text sent to the phone?
replied() { # session text seconds
    for _ in $(seq $(($3 * 10))); do got "$1" "$2" && return 0; sleep 0.1; done; return 1; }
file_there() { for _ in $(seq 100); do [ -e "$1" ] && return 0; sleep 0.1; done; return 1; }
gone() { for _ in $(seq 50); do kill -0 "$1" 2>/dev/null || return 0; sleep 0.1; done; return 1; }
report() { # session rc label
    if [ "$2" = 0 ]; then echo "ok   $3"; return; fi
    fails=$((fails + 1)); echo "FAIL $3"
    cap "$1" 2>/dev/null | grep -v '^ *$' | tail -15 | sed 's/^/  | /'
    grep '"send"' "$work/$1/requests" 2>/dev/null | tail -5 | cut -c1-300 | sed 's/^/  > /'; }
# Opens a chat window and connects it.
open_win() { # session flags...
    local s=$1; shift
    mkdir -p "$work/$s/proj" "$work/$s/home/signal"; : > "$work/$s/events"; : > "$work/$s/requests"
    tmux -L "$sock" new-session -d -x 120 -y 40 -s "$s" -c "$work/$s/proj" /usr/bin/env PATH="$work/bin:$PATH" \
        FAKE_DIR="$work/$s" JGOOSE_HOME="$work/$s/home" "$bin" "$@"
    wait_for "$s" "normal" 10 && say "$s" "/signal on" && wait_for "$s" "Signal: connected" 10; }

prompt_case() {
    open_win ask; report ask $? "/signal on connects"
    cap ask | grep -qE 'normal +signal '; report ask $? "the status line shows the link"
    phone ask "g hello"
    replied ask "🪿 pong: hello" 10 && wait_for ask "[Signal] hello" 2; report ask $? "a phone prompt runs and its answer goes back"
    say ask "laptop only"
    wait_for ask "pong: laptop only" 10 && sleep 0.5 && ! got ask "laptop only"; report ask $? "a laptop turn is not sent to the phone"
    phone ask "for the other agent"; phone ask "🤖 other reply"; phone ask "g ping"
    replied ask "🪿 pong: ping" 10 && ! grep -qE 'for the other agent|other reply' "$work/requests.log"
    report ask $? "messages without g and agent replies are ignored"; }
queue_case() {
    open_win queue; phone queue "g DELAY4"
    wait_for queue "[Signal] DELAY4" 5; sleep 0.5; phone queue "g second"
    replied queue "🪿 Queued." 3 && replied queue "🪿 pong: second" 15; report queue $? "a prompt sent during a turn is queued, then runs"; }
stop_case() {
    open_win stop --allow bash; phone stop "g BASHCMD: touch started; sleep 5; touch finished"
    file_there "$work/stop/proj/started"; phone stop "g stop"
    replied stop "🪿 Stopping." 3 && replied stop "🪿 Stopped." 4 && sleep 5 && [ ! -e "$work/stop/proj/finished" ]
    report stop $? "stop cancels a running command"
    phone stop "g again"; replied stop "🪿 pong: again" 10; report stop $? "the next prompt runs after a stop"; }
approval_case() {
    open_win deny; phone deny "g BASHCMD: touch ran"
    wait_for deny "Run this command in" 10 && sleep 1 && phone deny "g stop" && replied deny "🪿 Stopped" 5 \
        && phone deny "g after" && replied deny "🪿 pong: after" 10 && [ ! -e "$work/deny/proj/ran" ]   # an open question would hold up the next prompt
    report deny $? "stop closes an approval question without running the command"; }
# Waits for an approval question on the phone and prints its code. With a second argument: a code other than that one.
question() { # session [old code]
    local c
    for _ in $(seq 100); do
        c=$(grep -oE 'yes [0-9]{4}' "$work/$1/requests" | tail -1 | cut -d' ' -f2)
        [ -n "$c" ] && [ "$c" != "${2:-}" ] && { echo "$c"; return 0; }
        sleep 0.1
    done; return 1; }
yes_case() {
    local c c2 wrong
    open_win yes; phone yes "g BASHCMD: touch ran"
    c=$(question yes) && got yes "yes/proj?" && got yes "touch ran"; report yes $? "the phone gets the folder, the command and a code"
    wrong=$(printf '%04d' $(((10#${c:-0} + 1) % 10000))); phone yes "g yes $wrong"
    replied yes "🪿 That code does not fit" 5 && sleep 1 && [ ! -e "$work/yes/proj/ran" ]; report yes $? "a wrong code runs nothing"
    phone yes "g yes $c"
    replied yes "🪿 Approved." 5 && replied yes "🪿 bash said:" 10 && [ -e "$work/yes/proj/ran" ]; report yes $? "the right code runs the command"
    phone yes "g BASHCMD: touch again"
    c2=$(question yes "$c"); report yes $? "a yes counts once: the next command asks again"
    phone yes "g yes $c"; sleep 1.5
    [ "$(grep -cF '🪿 That code does not fit' "$work/yes/requests")" = 2 ] && [ ! -e "$work/yes/proj/again" ]; report yes $? "the code of the earlier question does not work"
    phone yes "g no $c2"
    replied yes "🪿 Denied." 5 && replied yes "🪿 Stopped: a tool call was denied." 5 && [ ! -e "$work/yes/proj/again" ]; report yes $? "no denies the command"; }
laptop_case() {
    local c
    open_win lap; say lap "BASHCMD: touch one"
    wait_for lap "Run this command in" 10 && sleep 1 && ! got lap "Run this command" && tmux -L "$sock" send-keys -t lap -l 1 && file_there "$work/lap/proj/one"
    report lap $? "a laptop turn asks only on the laptop"
    wait_for lap "bash said:" 10; phone lap "g BASHCMD: touch two"
    c=$(question lap) && sleep 1.5 && tmux -L "$sock" send-keys -t lap -l 1 && replied lap "🪿 Approved on the laptop." 5 && file_there "$work/lap/proj/two"
    report lap $? "the laptop can answer first and the phone is told"
    phone lap "g yes $c"; replied lap "🪿 No question is open" 5; report lap $? "a code that comes too late does nothing"; }
long_case() {
    open_win long; phone long "g BASHCMD: touch ran # $(printf '%06000d' 0)"
    replied long "🪿 Approval needed on the laptop." 10 && ! grep -qE 'yes [0-9]{4}' "$work/long/requests" && [ ! -e "$work/long/proj/ran" ]
    report long $? "a command too long to send gets no code"
    sleep 1.5; tmux -L "$sock" send-keys -t long -l 1; file_there "$work/long/proj/ran"; report long $? "the laptop can still approve it"; }
refused_case() {
    open_win refuse; phone refuse "g !touch shell"; replied refuse "🪿 Not run:" 5
    local rc=$?; phone refuse "g #remember this"; phone refuse "g /clear"; phone refuse "g status"
    replied refuse "🪿 Ready." 5 && [ $rc = 0 ] && [ "$(grep -cF '🪿 Not run:' "$work/refuse/requests")" = 3 ] \
        && [ ! -e "$work/refuse/proj/shell" ] && [ ! -e "$work/refuse/proj/JGOOSE.md" ]
    report refuse $? "shell, memory and slash lines are refused"
    echo TOPSECRET > "$work/refuse/proj/secret.txt"; phone refuse "g read @secret.txt"
    replied refuse "🪿 pong: read @secret.txt" 10 && ! grep -q TOPSECRET "$work/requests.log"
    report refuse $? "@file from the phone stays plain text"
    phone refuse "g MIDBAD"; replied refuse "🪿 Failed" 20; report refuse $? "a failed turn is reported to the phone"; }
end_case() {
    open_win crash; kill "$(cat "$work/crash/pid")"
    wait_for crash "Signal: signal-cli exited" 5 && ! cap crash | grep -qE 'normal +signal '; report crash $? "a signal-cli crash is shown and the marker goes"
    open_win quit; local p; p=$(cat "$work/quit/pid"); say quit "/quit"
    gone "$p"; report quit $? "quitting ends signal-cli"; }

group_case() {
    mkdir -p "$work/grp"; : > "$work/grp/groups"
    open_win grp && wait_for grp 'write in the group "jgoose: grp/proj"' 5 && in_group grp G1= "🪿 Connected to grp/proj" 1
    report grp $? "/signal on creates a group and sends a first message there"
    phone grp "hello group" G1=
    in_group grp G1= "🪿 pong: hello group" 1; report grp $? "a prompt in the group needs no prefix and is answered there"
    phone grp "g wrong place"; phone grp "foreign group" G9=; phone grp "ping group" G1=
    in_group grp G1= "🪿 pong: ping group" 1 && ! grep -qE 'wrong place|foreign group' "$work/requests.log"
    report grp $? "Note to Self and other groups are ignored"
    say grp "/clear"
    in_group grp G1= "switched to another session" 1 && in_group grp G2= "🪿 Connected" 1; report grp $? "/clear moves the link to a new group"
    phone grp "old chat" G1=; phone grp "new chat" G2=
    in_group grp G2= "🪿 pong: new chat" 1 && ! grep -qF "old chat" "$work/requests.log"; report grp $? "after /clear only the new group counts"
    say grp "/signal off"; wait_for grp "Signal: off" 10; say grp "/signal on"
    in_group grp G2= "🪿 Connected" 2 && [ "$(grep -cF '"updateGroup"' "$work/grp/requests")" = 2 ]
    report grp $? "/signal off and on uses the same group again"; }

empty_case() {
    open_win empty; phone empty "g EMPTYREPLY"
    replied empty "🪿 Failed: the model ended its turn with an empty reply" 20 && ! got empty "Done, without a text answer"
    report empty $? "an empty reply is reported to the phone as an error"; }
# Somebody types on the laptop without a pause, from before the question opens until after the phone has answered it.
typing_case() {
    local c t
    open_win typing
    ( for _ in $(seq 300); do tmux -L "$sock" send-keys -t typing -l x; sleep 0.1; done ) 2>/dev/null &
    t=$!
    phone typing "g BASHCMD: touch ran"
    c=$(question typing) && sleep 1 && phone typing "g yes $c" && replied typing "🪿 Approved." 5 \
        && kill -0 "$t" 2>/dev/null && file_there "$work/typing/proj/ran"
    report typing $? "the phone can answer while somebody types on the laptop"
    kill "$t" 2>/dev/null; wait "$t" 2>/dev/null; }

prompt_case; queue_case; stop_case; approval_case; yes_case; laptop_case; long_case; refused_case; end_case; group_case
empty_case; typing_case
! grep -q 5550100123 "$work/screens"; report ask $? "the phone number is never on screen"
[ $fails = 0 ] && echo "ALL PASS" || { echo "$fails FAILED"; exit 1; }
