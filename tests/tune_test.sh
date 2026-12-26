#!/usr/bin/env bash
# e2e for `jgoose tune`: tasks from past sessions, wordings kept only when better and no worse on held-back tasks (offline).
# The fake provider echoes the request, and --goal ends it, so a ```json block in --goal is the wording it "proposes".
# The agent runs are a stand-in whose result depends on the wording it is given.
set -u
. "$(dirname "$0")/fixtures/clean_env.sh"
root=$(pwd)
bin="$root/jgoose"
[ -x "$bin" ] || { echo "FAIL jgoose binary missing (goose build jgoose.goose)"; exit 1; }
work=$(mktemp -d)
source "$root/tests/fixtures/start_fake_provider.sh"
trap 'stop_fake_provider; rm -rf "$work"' EXIT
log="$work/requests.log"
start_fake_provider "$log" || exit 1

fails=0
check() { if [ "$1" = 0 ]; then echo "ok   $2"; else echo "FAIL $2"; [ $# -gt 2 ] && echo "  got: ${3:0:900}"; fails=$((fails+1)); fi; }
has() { case "$1" in *"$2"*) return 0;; *) return 1;; esac; }
hasnt() { ! has "$1" "$2"; }

export JGOOSE_HOME="$work/home" JGOOSE_PROVIDER=openai OPENAI_API_KEY=sk-test JGOOSE_BASE_URL="http://127.0.0.1:$port/v1" JGOOSE_MODEL=fake-model
unset ANTHROPIC_API_KEY OPENROUTER_API_KEY JGOOSE_TUNED JGOOSE_SANDBOX JGOOSE_UNTRUSTED JGOOSE_BUDGET
export GIT_AUTHOR_NAME=t GIT_AUTHOR_EMAIL=t@t GIT_COMMITTER_NAME=t GIT_COMMITTER_EMAIL=t@t
mkdir -p "$JGOOSE_HOME" "$work/proj" "$work/other"
cd "$work/proj" && git init -q && echo a > a.txt && git add -A && git commit -qm start

# ---- tasks from past sessions ----
out=$("$bin" tune 2>&1); rc=$?
[ "$rc" = 1 ] && has "$out" "needs at least 4 tasks and found 0"; check $? "without sessions it says what is needed" "$out"
past() { "$bin" --yes -p "$1" --until "$2" >/dev/null 2>&1 </dev/null; git checkout -q . ; git clean -fdq; }
past 'WRITE number one' 'grep -q hello out.txt'
past 'WRITE number two' 'grep -q hello out.txt'
past 'WRITE number two' 'grep -q hello out.txt'            # the same task again
past 'WRITE with an easy check' 'test -f a.txt'            # passes before any work
"$bin" --yes -p 'WRITE without a check' >/dev/null 2>&1 </dev/null; git clean -fdq
: > "$log"
out=$("$bin" tune --list 2>/dev/null)
has "$out" "2 tasks" && has "$out" "WRITE number one" && has "$out" "WRITE number two" && hasnt "$out" "- WRITE with"; check $? "sessions with a check become tasks, once each" "$out"
has "$out" "1 not used: the check already passes"; check $? "a check that passes before any work is left out" "$out"
has "$out" "1 not used: no --until check"; check $? "a session without a check is left out" "$out"
[ ! -s "$log" ]; check $? "--list asks no model"
[ ! -e "$JGOOSE_HOME/bench/tune" ]; check $? "nothing is left behind"

# ---- measuring ----
# a and c are tuned for, b and d are held back (every second name)
for t in a b c d; do mkdir -p "$work/tasks/t-$t/repo"; echo "do task $t" > "$work/tasks/t-$t/prompt.txt"; echo 'test -f solved' > "$work/tasks/t-$t/check.sh"; done
cat > "$work/agent.sh" <<'EOF'
#!/bin/sh
p=$(cat)
w=none; [ -f "${JGOOSE_TUNED:-}" ] && w=$(cat "$JGOOSE_TUNED")
echo "$JGOOSE_TUNED ${JGOOSE_SANDBOX:-unset} $*" >> "$AGENT_LOG"
case "$w" in
    *HELPSALL*) touch solved ;;
    *ONLYFIT*) case "$p" in *" a"|*" c") touch solved ;; esac ;;
    *) case "$p" in *" b"|*" d") touch solved ;; esac ;;
esac
echo '{"result":"x","is_error":false,"cost_usd":0.01,"untrusted":false}'
EOF
chmod +x "$work/agent.sh"; export AGENT_LOG="$work/agent.log"
tune() { "$bin" tune --tasks "$work/tasks" --build "$work/agent.sh" --variants 1 --repeat 1 --budget 5 --goal "$1" 2>/dev/null; }
wording() { printf 'Try this\n```json\n%s\n```' "$1"; }

: > "$log"
out=$(tune "$(wording '{"system":"ONLYFIT"}')"); rc=$?
[ "$rc" = 1 ] && has "$out" "wording 1: better" && has "$out" "held-back tasks alone: worse" && has "$out" "not kept"; check $? "a wording that only helps the tasks it was made for is not kept" "$out"
r=$(cat "$log"); has "$r" "do task a" && has "$r" "do task c" && hasnt "$r" "do task b" && hasnt "$r" "do task d"; check $? "the proposing model never sees the held-back tasks"
has "$r" '\"name\":\"bash\"'; check $? "it sees the standard tool descriptions"
grep -q '^off ' "$AGENT_LOG"; check $? "the runs before use the standard wording" "$(cat "$AGENT_LOG")"
! grep -v -- '--sandbox' "$AGENT_LOG" | grep -q .; check $? "every run is sandboxed" "$(cat "$AGENT_LOG")"
[ "$("$bin" tune show)" = "this project uses the standard wording" ]; check $? "nothing changed"

out=$(tune "$(wording '{"system":"NOHELP"}')"); rc=$?
[ "$rc" = 1 ] && has "$out" "wording 1: same" && has "$out" "no wording was better; nothing changed"; check $? "a wording that changes nothing is not kept" "$out"
out=$(tune "$(wording '{"tools":{"rocket":"x"}}')")
has "$out" "not usable, unknown tool: rocket"; check $? "a wording for an unknown tool is refused before it is measured" "$out"

out=$(tune "$(wording '{"system":"HELPSALL always","tools":{"bash":"BASHWORDS run it"}}')"); rc=$?
[ "$rc" = 0 ] && has "$out" "verdict: better" && has "$out" "kept for this project"; check $? "a wording that is better everywhere is kept" "$out"

: > "$log"; "$bin" tune --tasks "$work/tasks" --build "$work/agent.sh" --variants 3 --repeat 1 --budget 4 --goal 'COSTLY {}' >/dev/null 2>&1
[ "$(grep -c '"path"' "$log")" = 1 ]; check $? "--budget stops further proposals" "$(grep -c '"path"' "$log")"

# ---- using it ----
: > "$log"; "$bin" -p hi >/dev/null 2>&1 </dev/null
r=$(cat "$log"); has "$r" "# For this project\\nHELPSALL always" && has "$r" '"description": "BASHWORDS run it"'; check $? "sessions in the project use it" "$r"
: > "$log"; (cd "$work/other" && "$bin" -p hi >/dev/null 2>&1 </dev/null)
r=$(cat "$log"); hasnt "$r" HELPSALL && hasnt "$r" BASHWORDS; check $? "other projects do not"
: > "$log"; JGOOSE_TUNED=off "$bin" -p hi >/dev/null 2>&1 </dev/null
hasnt "$(cat "$log")" HELPSALL; check $? "JGOOSE_TUNED=off ignores it"
: > "$AGENT_LOG"; tune "$(wording '{"system":"NOHELP"}')" >/dev/null
grep -q 'now.json' "$AGENT_LOG" && has "$("$bin" tune show)" HELPSALL; check $? "the next tune starts from the wording in use" "$(cat "$AGENT_LOG")"
"$bin" tune off >/dev/null; : > "$log"; "$bin" -p hi >/dev/null 2>&1 </dev/null
hasnt "$(cat "$log")" HELPSALL; check $? "tune off goes back"
[ ! -e "$JGOOSE_HOME/bench/tune" ]; check $? "no copies of the tasks are left behind"

[ "$fails" = 0 ]
