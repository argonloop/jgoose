#!/usr/bin/env bash
# End-to-end: failures must be reported as failures, and must not lose work or money. Real ./jgoose against the fake provider.
set -u
. "$(dirname "$0")/fixtures/clean_env.sh"
root=$(pwd); bin="${JGOOSE_BIN:-$root/jgoose}"
[ -x "$bin" ] || { echo "FAIL jgoose binary missing (goose build jgoose.goose)"; exit 1; }
work=$(cd "$(mktemp -d)" && pwd -P)
source "$root/tests/fixtures/start_fake_provider.sh"
trap 'cd /; stop_fake_provider; chmod -R u+w "$work" 2>/dev/null; rm -rf "$work"' EXIT
export FAKE_FILES="$work/web"; mkdir -p "$FAKE_FILES"   # served as /files/<name>: the installer for `jgoose update`
start_fake_provider "$work/requests.log" || exit 1
unset ANTHROPIC_API_KEY OPENROUTER_API_KEY JGOOSE_HOME
export HOME="$work/home" JGOOSE_PROVIDER=openai OPENAI_API_KEY=sk-test JGOOSE_BASE_URL="http://127.0.0.1:$port/v1" JGOOSE_MODEL=fake-model
mkdir -p "$HOME/.jgoose" "$work/proj"; cd "$work/proj"
fails=0
check() { if [ "$1" = 0 ]; then echo "ok   $2"; else echo "FAIL $2"; echo "  got: $3"; fails=$((fails+1)); fi; }
has() { case "$1" in *"$2"*) return 0;; *) return 1;; esac; }
field() { printf '%s\n' "$1" | grep '^{' | tail -1 | python3 "$root/tests/fixtures/json_field.py" "$2"; }

# --budget covers subagents: every COSTLY request costs $0.50
kids='{"tasks":[{"description":"a","prompt":"COSTLY a"},{"description":"b","prompt":"COSTLY b"},{"description":"c","prompt":"COSTLY c"},{"description":"d","prompt":"COSTLY d"}]}'
out=$("$bin" -p "COSTLY SEQ: [[\"subagent\",$kids]]" --yes --no-sandbox --json --budget 5 2>&1 </dev/null); rc=$?
[ $rc = 0 ] && [ "$(field "$out" cost_usd)" = 3.0 ]; check $? "the cost of subagents is part of the run's cost" "rc=$rc $out"
out=$("$bin" -p "COSTLY SEQ: [[\"subagent\",$kids]]" --yes --no-sandbox --json --budget 1.2 2>&1 </dev/null); rc=$?
[ $rc != 0 ] && has "$out" "budget reached" && [ "$(field "$out" cost_usd)" = 2.5 ]; check $? "subagents count against --budget" "rc=$rc $out"
# a child stopped by its share after one request: its real cost counts, not the smaller share
echo hi > a.txt
kid='COSTLY SEQ: [[\"read\",{\"file_path\":\"a.txt\"}]]'
two="{\"tasks\":[{\"description\":\"a\",\"prompt\":\"$kid\"},{\"description\":\"b\",\"prompt\":\"$kid\"},{\"description\":\"c\",\"prompt\":\"$kid\"},{\"description\":\"d\",\"prompt\":\"$kid\"}]}"
: > "$work/requests.log"
out=$("$bin" -p "COSTLY SEQ: [[\"subagent\",$two]]" --yes --no-sandbox --json --budget 1.2 2>&1 </dev/null)
[ "$(grep -c '"path"' "$work/requests.log")" = 5 ]; check $? "a subagent stops at its share of the budget (one request each, not two)" "$(grep -c '"path"' "$work/requests.log") requests"
[ "$(field "$out" cost_usd)" = 2.5 ]; check $? "a subagent stopped by its share is counted at what it spent" "$out"
: > "$work/requests.log"
out=$("$bin" -p "COSTLY SEQ: [[\"subagent\",$kids],[\"subagent\",$kids]]" --yes --no-sandbox --json --budget 2.6 2>&1 </dev/null)
has "$out" "no subagent was started" || [ "$(grep -c '"path"' "$work/requests.log")" -le 6 ]; check $? "no more subagents once the budget is spent" "$out"
# one at a time, the cost of the finished ones is known: the ones still waiting are not started
: > "$work/requests.log"
out=$(JGOOSE_MAX_PARALLEL=1 "$bin" -p "COSTLY SEQ: [[\"subagent\",$kids]]" --yes --no-sandbox --json --budget 1.2 2>&1 </dev/null)
[ "$(grep -c '"path"' "$work/requests.log")" = 3 ]; check $? "a waiting subagent is not started once the others spent the budget" "$(grep -c '"path"' "$work/requests.log") requests: $out"
# a try that failed mid-stream still cost something: it is counted, and nothing more is sent once the budget is spent
: > "$work/requests.log"
out=$("$bin" -p "COSTLY MIDCOST" --json --budget 0.4 2>&1 </dev/null); rc=$?
[ $rc != 0 ] && [ "$(grep -c '"path"' "$work/requests.log")" = 1 ] && has "$out" "budget reached" && [ "$(field "$out" cost_usd)" = 0.5 ]; check $? "a failed try is counted, and not repeated over budget" "rc=$rc $(grep -c '"path"' "$work/requests.log") requests: $out"

# a reply that stops mid-stream is not a reply
run() { : > "$work/requests.log"; out=$("$bin" -p "$1" --yes --no-sandbox --json 2>&1 </dev/null); rc=$?; n=$(grep -c '"path"' "$work/requests.log"); }
run "DROP:text:1 a"; [ $rc = 0 ] && [ "$(field "$out" result)" = "whole answer" ] && [ "$n" = 2 ]; check $? "a reply cut off mid-stream is asked for again" "rc=$rc n=$n $out"
run "DROP:text b"; [ $rc != 0 ] && [ "$(field "$out" is_error)" = true ] && has "$out" "before it was complete" && ! has "$(field "$out" result)" "The answer is NOT"; check $? "a reply that never completes is an error, not an answer" "rc=$rc n=$n $out"
run "DROP:tool c"; [ $rc != 0 ] && [ ! -e drop.txt ]; check $? "a tool call from an unfinished reply is not run" "rc=$rc $(ls)"
: > "$work/requests.log"; out=$("$bin" -p "DROP:text:1 d" --yes --no-sandbox --stream-json 2>/dev/null </dev/null)
has "$out" '"type":"retry"' && has "$out" '"result":"whole answer"'; check $? "--stream-json says when a cut-off reply starts again" "$out"

run "EMPTYREPLY"; [ $rc != 0 ] && [ "$(field "$out" is_error)" = true ] && has "$out" "empty reply"; check $? "an empty reply is an error in headless mode" "rc=$rc $out"

# errors that arrive inside a stream
run "MIDERR:2 a"; [ $rc = 0 ] && [ "$(field "$out" result)" = "whole answer" ] && [ "$n" = 3 ]; check $? "an overload error inside a stream is retried" "rc=$rc n=$n $out"
run "MIDBAD b"; [ $rc != 0 ] && [ "$n" = 1 ] && has "$out" "Upstream said no"; check $? "another error inside a stream is reported at once" "rc=$rc n=$n $out"
t0=$(date +%s); run "WAIT429 c"; t1=$(date +%s); [ $rc = 0 ] && [ "$n" = 2 ] && [ $((t1 - t0)) -ge 5 ] && has "$out" "Retrying in 5s"; check $? "Retry-After is waited for" "rc=$rc n=$n secs=$((t1 - t0)) $out"

# a model with an unknown context window: when the provider says the context is full, the conversation is summarized
# and the request sent again; the window can also be set, so it is summarized before that happens
run "CTXFULL:6000 BASHCMD: head -c 20000 /dev/zero | tr '\\0' x"
[ $rc = 0 ] && has "$out" "context is full" && has "$(field "$out" result)" "pong" && [ "$n" = 4 ]; check $? "a full context is compacted and the request repeated" "rc=$rc n=$n $(printf '%s' "$out" | head -c 600)"
so=$("$bin" -p "CTXFULL:6000 BASHCMD: head -c 20000 /dev/zero | tr '\\0' x" --yes --no-sandbox --stream-json 2>/dev/null </dev/null)
printf '%s\n' "$so" | grep '"type":"result"' | grep '"is_error":false' | grep -q pong && ! printf '%s\n' "$so" | grep '"type":"text"' | grep -q "short summary"; check $? "the summary of a compaction is not streamed as answer text" "$(printf '%s' "$so" | grep -v tool | head -c 600)"
# a provider's own words do not count as our budget stop: the fallback model is still tried
echo '{"fallback_model": "fb-model"}' > "$HOME/.jgoose/config.json"
run "UPBUDGET hello"; rm -f "$HOME/.jgoose/config.json"
[ $rc = 0 ] && [ "$n" = 5 ] && has "$out" "answered by fb-model"; check $? "a provider error that only mentions a budget still reaches the fallback model" "rc=$rc n=$n $out"
run "CTXFULL:10 nothing to drop here"; [ $rc != 0 ] && [ "$n" = 1 ] && has "$out" "maximum context length"; check $? "a context error that compacting cannot fix is reported once" "rc=$rc n=$n $out"
run "BASHCMD: echo hi"; ! has "$out" "% full"; check $? "no automatic compaction while the window is unknown" "$out"
echo '{"context_window": 110}' > "$HOME/.jgoose/config.json"
run "BASHCMD: echo hi"; has "$out" "context 90% full"; check $? "context_window in config.json sets the window" "$out"
rm -f "$HOME/.jgoose/config.json"
JGOOSE_CONTEXT_WINDOW=110 run "BASHCMD: echo hi"; has "$out" "context 90% full"; check $? "JGOOSE_CONTEXT_WINDOW sets the window" "$out"

# a session that cannot be saved is said so
run "hello"; [ "$(field "$out" session_saved)" = true ]; check $? "--json says the session was saved" "$out"
rm -rf "$HOME/.jgoose/sessions"; : > "$HOME/.jgoose/sessions"   # a file where the folder should be (jgoose resets folder modes at start)
run "hello"; [ "$(field "$out" session_saved)" = false ] && has "$out" "could not be saved" && [ "$(printf '%s' "$out" | grep -c 'could not be saved')" = 1 ]; check $? "a failed save is reported once, and in --json" "$out"
rm -f "$HOME/.jgoose/sessions"; mkdir -p "$HOME/.jgoose/sessions"

# one jgoose per session: a second one resuming it is refused, and does not touch the file
run "first turn"; sid=$(field "$out" session)
"$bin" -p "BASHCMD: sleep 3" --yes --no-sandbox --json --resume "$sid" >"$work/holder.out" 2>&1 </dev/null & holder=$!
sleep 1; sum0=$(cksum < "$HOME/.jgoose/sessions/$sid.json")
out=$("$bin" -p "second writer" --yes --no-sandbox --json --resume "$sid" 2>&1 </dev/null); rc=$?
[ $rc != 0 ] && has "$out" "is open in another jgoose" && [ "$sum0" = "$(cksum < "$HOME/.jgoose/sessions/$sid.json")" ]; check $? "a session open elsewhere is not resumed" "rc=$rc $out"
wait $holder
out=$("$bin" -p "after it ended" --yes --no-sandbox --json --resume "$sid" 2>&1 </dev/null); rc=$?
[ $rc = 0 ] && has "$(cat "$work/holder.out")" '"is_error":false'; check $? "and resumes again once the first one ended" "rc=$rc $out $(cat "$work/holder.out")"
head -c 12 "$HOME/.jgoose/sessions/$sid.json" | grep -q '^{"format":2,'; check $? "the session file names its format" "$(head -c 40 "$HOME/.jgoose/sessions/$sid.json")"

# every step is saved, in --plain mode too: a kill during a turn keeps the steps before it
rm -f "$HOME"/.jgoose/sessions/*
( printf 'SEQ: [["bash",{"command":"echo one"}],["bash",{"command":"sleep 37.31"}]]\n'; sleep 37.31 ) | "$bin" --plain --yes --no-sandbox >/dev/null 2>&1 &
pid=$!
for i in $(seq 50); do grep -qs 'echo one' "$HOME"/.jgoose/sessions/*.json 2>/dev/null && break; sleep 0.2; done
pkill -9 -P $pid 2>/dev/null; kill -9 $pid 2>/dev/null; pkill -9 -f "sleep 37.31" 2>/dev/null
grep -qs 'echo one' "$HOME"/.jgoose/sessions/*.json; check $? "a kill during an interactive turn keeps the steps already done" "$(ls "$HOME/.jgoose/sessions")"

# provider API keys do not reach commands the model runs, hooks or MCP servers
run 'BASHCMD: echo "key=[$OPENAI_API_KEY] home=[${HOME:+set}]"'; has "$out" "key=[] home=[set]" && ! has "$out" "sk-test"; check $? "bash commands do not get the provider API key" "$out"
: > "$work/requests.log"; out=$(JGOOSE_KEEP_KEYS=1 "$bin" -p 'BASHCMD: echo "key=[$OPENAI_API_KEY]"' --yes --no-sandbox --json 2>&1 </dev/null); has "$out" "key=[sk-test]"; check $? "JGOOSE_KEEP_KEYS=1 passes it on" "$out"
grep -q '"auth": "Bearer sk-test"' "$work/requests.log"; check $? "jgoose itself still uses the key" "$(tail -c 300 "$work/requests.log")"
printf '#!/bin/sh\ncat >/dev/null\necho "hookkey=[$OPENAI_API_KEY]" > "%s/hook.out"\n' "$work" > "$work/hook.sh"; chmod +x "$work/hook.sh"
printf '{"hooks":{"PreToolUse":[{"matcher":"bash","hooks":[{"type":"command","command":"%s/hook.sh"}]}]}}' "$work" > "$HOME/.jgoose/hooks.json"
run 'BASHCMD: true'; [ "$(cat "$work/hook.out" 2>/dev/null)" = "hookkey=[]" ]; check $? "hooks do not get the provider API key" "$(cat "$work/hook.out" 2>&1) $out"
rm -f "$HOME/.jgoose/hooks.json"
# nor checks: they run code the model wrote
seen="$work/seen"; probe="echo \"key=[\$OPENAI_API_KEY]\" >> '$seen'"
out=$("$bin" -p "hi" --yes --no-sandbox --json --until "$probe" 2>&1 </dev/null); [ "$(cat "$seen" 2>/dev/null)" = "key=[]" ]; check $? "an --until check does not get the provider API key" "$(cat "$seen" 2>&1) $out"
rm -f "$seen"; out=$(JGOOSE_KEEP_KEYS=1 "$bin" -p "hi" --yes --no-sandbox --json --until "$probe" 2>&1 </dev/null); [ "$(cat "$seen" 2>/dev/null)" = "key=[sk-test]" ]; check $? "JGOOSE_KEEP_KEYS=1 passes it on to an --until check" "$(cat "$seen" 2>&1) $out"
rm -f "$seen"; mkdir -p "$work/tasks/t1/repo"; echo "say hi" > "$work/tasks/t1/prompt.txt"; echo "$probe" > "$work/tasks/t1/check.sh"
out=$(JGOOSE_SANDBOX=off "$bin" bench run --tasks "$work/tasks" --repeat 1 --out "$work/bench.jsonl" 2>&1 </dev/null); [ "$(cat "$seen" 2>/dev/null)" = "key=[]" ]; check $? "a benchmark check does not get the provider API key" "$(cat "$seen" 2>&1) $out"
rm -f "$seen"; mkdir -p "$work/tryrepo"
out=$(cd "$work/tryrepo" && git init -q . && git -c user.name=t -c user.email=t@t commit -q --allow-empty -m x && printf '/try --check "echo key=[$OPENAI_API_KEY] >> %s" WRITE a | WRITE b\n/compare drop\n/quit\n' "$seen" | GIT_AUTHOR_NAME=t GIT_AUTHOR_EMAIL=t@t GIT_COMMITTER_NAME=t GIT_COMMITTER_EMAIL=t@t JGOOSE_SANDBOX=off "$bin" --plain --yes 2>&1)
[ "$(sort -u "$seen" 2>/dev/null)" = "key=[]" ]; check $? "a /try check does not get the provider API key" "$(cat "$seen" 2>&1) $out"
# nor can a command outside the sandbox read them from the environment jgoose itself was started with
cat > "$work/environ.sh" <<'EOF'
if [ -d /proc/self ]; then tr '\0' '\n' < "/proc/$1/environ"; else ps eww -o command= -p "$1"; fi 2>&1 | grep -c 'OPENAI_API_KEY=sk-test'
EOF
if [ -d /proc/self ]; then   # macOS hides the environment of its own programs, such as sleep
    OPENAI_API_KEY=sk-test sleep 20 & other=$!; sleep 0.3
    [ "$(sh "$work/environ.sh" $other)" = 1 ]; check $? "control: the environment of another process can be read here" "$(sh "$work/environ.sh" $other)"
    kill $other 2>/dev/null; wait $other 2>/dev/null
fi
run "BASHCMD: echo \"found=\$(sh '$work/environ.sh' \$PPID)\""; has "$out" "found=0"; check $? "a command cannot read the key from the environment of jgoose" "$out"
# nor from any other process jgoose starts, such as a shell between it and a subagent
cat > "$work/scan.sh" <<'EOF'
if [ -d /proc/self ]; then for p in /proc/[0-9]*; do tr '\0' '\n' < "$p/environ" 2>/dev/null | grep -q 'sk-[s]can' && echo "leak: $(tr '\0' ' ' < "$p/cmdline" | cut -c1-200)"; done
else ps axeww -o command= | grep 'sk-[s]can' | cut -c1-200 | sed 's/^/leak: /'; fi
echo scanned
EOF
scan() { # name: the command in $scan has written what it found to $seen
    for _ in $(seq 100); do grep -qs scanned "$seen" && break; sleep 0.1; done
    [ "$(cat "$seen" 2>/dev/null)" = scanned ]; check $? "no process holds the key while a command runs: $1" "$(cat "$seen" 2>&1) $out"; rm -f "$seen"; }
rm -f "$seen"; scan="BASHCMD: sh '$work/scan.sh' > '$seen.tmp'; mv '$seen.tmp' '$seen'"
out=$(OPENAI_API_KEY=sk-scan "$bin" -p "$scan" --yes --no-sandbox --json 2>&1 </dev/null); scan "a direct run"
out=$(OPENAI_API_KEY=sk-scan "$bin" -p "SEQ: [[\"subagent\",{\"tasks\":[{\"description\":\"a\",\"prompt\":\"$scan\"}]}]]" --yes --no-sandbox --json 2>&1 </dev/null); scan "a subagent"
: > "$work/requests.log"
out=$(OPENAI_API_KEY=sk-scan "$bin" bg -p "$scan" --yes --no-sandbox 2>&1 </dev/null); scan "a background run"
grep -q '"auth": "Bearer sk-scan"' "$work/requests.log"; check $? "the jgoose of a background run still gets the key" "$(tail -c 300 "$work/requests.log")"
printf '%s' "$scan" > "$work/tasks/t1/prompt.txt"; echo true > "$work/tasks/t1/check.sh"
out=$(OPENAI_API_KEY=sk-scan JGOOSE_SANDBOX=off "$bin" bench run --tasks "$work/tasks" --repeat 1 --out "$work/bench2.jsonl" 2>&1 </dev/null); scan "a benchmark run"
# nor do the programs of `jgoose update`: the installer it downloads, and Homebrew. Each writes the names of the keys
# it was started with, then scans the other processes.
mkdir -p "$work/inst" "$work/Cellar/jgoose/1.0/bin" "$work/stubs"; cp "$bin" "$work/inst/jgoose"; cp "$bin" "$work/Cellar/jgoose/1.0/bin/jgoose"
cat > "$FAKE_FILES/envnames.sh" <<EOF
#!/bin/sh
{ echo "keys=[\$(env | cut -d= -f1 | grep -E '^(ANTHROPIC_API_KEY|OPENAI_API_KEY|OPENROUTER_API_KEY|ANTHROPIC_AUTH_TOKEN)\$' | sort | tr '\n' ' ')]"; sh '$work/scan.sh'; } > '$seen.tmp'; mv '$seen.tmp' '$seen'
exit 7
EOF
cp "$FAKE_FILES/envnames.sh" "$work/stubs/brew"; chmod +x "$work/stubs/brew"
allkeys() { OPENAI_API_KEY=sk-scan ANTHROPIC_API_KEY=sk-scan-a OPENROUTER_API_KEY=sk-scan-r ANTHROPIC_AUTH_TOKEN=sk-scan-t "$@"; }
updated() { # name: the installer or brew has written what it saw to $seen
    [ "$(cat "$seen" 2>/dev/null)" = "$(printf 'keys=[]\nscanned')" ]; check $? "$1" "rc=$rc $(cat "$seen" 2>&1) $out"; rm -f "$seen"; }
rm -f "$seen"; out=$(JGOOSE_INSTALL_URL="http://127.0.0.1:$port/files/envnames.sh" allkeys "$work/inst/jgoose" update --yes 2>&1 </dev/null); rc=$?
updated "the installer of jgoose update does not get the provider API keys"
[ $rc = 1 ] && has "$out" "installer failed"; check $? "and its failure is still reported" "rc=$rc $out"
out=$(PATH="$work/stubs:$PATH" allkeys "$work/Cellar/jgoose/1.0/bin/jgoose" update 2>&1 </dev/null); rc=$?
updated "nor does Homebrew"
[ $rc = 7 ]; check $? "and jgoose update ends with the exit code of brew" "rc=$rc $out"
out=$(JGOOSE_KEEP_KEYS=1 JGOOSE_INSTALL_URL="http://127.0.0.1:$port/files/envnames.sh" allkeys "$work/inst/jgoose" update --yes 2>&1 </dev/null)
has "$(cat "$seen" 2>/dev/null)" "keys=[ANTHROPIC_API_KEY ANTHROPIC_AUTH_TOKEN OPENAI_API_KEY OPENROUTER_API_KEY ]"; check $? "JGOOSE_KEEP_KEYS=1 passes them on to the installer" "$(cat "$seen" 2>&1) $out"; rm -f "$seen"
# git runs the filter programs of the user's own git config (the repository's own are not run at all, see
# git_programs_test.sh): jgoose's own git commands carry no key either
( cd "$work/tryrepo" && echo a > f.txt && git add f.txt && git -c user.name=t -c user.email=t@t commit -q -m f && echo '*.txt filter=x' > .gitattributes &&
  git config --global filter.x.clean "sh -c 'echo \"key=[\$OPENAI_API_KEY]\" >> \"$seen\"; cat'" )
out=$(cd "$work/tryrepo" && "$bin" -p "BASHCMD: echo b > f.txt" --yes --no-sandbox --json --until true 2>&1 </dev/null)
[ "$(sort -u "$seen" 2>/dev/null)" = "key=[]" ]; check $? "a git filter of the user's git config does not get the provider API key" "$(cat "$seen" 2>&1) $out"; rm -f "$seen"
git config --global --unset filter.x.clean
# a command the user types is the user's own
out=$(printf '!echo "key=[$OPENAI_API_KEY]"\n/quit\n' | "$bin" --plain 2>&1); has "$out" "key=[sk-test]"; check $? "a !command the user types keeps the key" "$out"

# lines that are not JSON inside a stream do not crash jgoose or turn into text of the answer
run "BADJSON a"; { [ $rc = 0 ] && [ "$(field "$out" result)" = "whole answer" ]; } || { [ $rc = 1 ] && [ "$(field "$out" is_error)" = true ]; }; check $? "garbage lines in a stream are skipped or reported, not shown" "rc=$rc n=$n $out"

# a full disk: the write of the session fails, jgoose says so, and the copy from before is still whole
valid() { [ "$(python3 "$root/tests/fixtures/json_field.py" format < "$1")" = 2 ]; }
rm -rf "$HOME/.jgoose/sessions"
run "small start"; sid=$(field "$out" session); f="$HOME/.jgoose/sessions/$sid.json"; sum0=$(cksum < "$f")
big=$(head -c 6000 /dev/zero | tr '\0' 'x')
out=$(trap '' XFSZ; ulimit -f 2; "$bin" -p "big $big" --yes --no-sandbox --json --resume "$sid" 2>&1 </dev/null); rc=$?
[ "$(field "$out" session_saved)" = false ] && has "$out" "could not be saved"; check $? "a session that does not fit on the disk is reported as not saved" "rc=$rc $(printf '%s' "$out" | tail -c 400)"
valid "$f" && [ "$sum0" = "$(cksum < "$f")" ]; check $? "and the session from before the full disk is untouched" "$(head -c 200 "$f")"
out=$("$bin" -p "room again" --yes --no-sandbox --json --resume "$sid" 2>&1 </dev/null); rc=$?
[ $rc = 0 ] && [ "$(field "$out" session_saved)" = true ] && valid "$f"; check $? "and the session works again once there is room" "rc=$rc $out"

# a kill at any moment, also in the middle of a save, never leaves a session file that cannot be read
rm -rf "$HOME/.jgoose/sessions"; bad=0; made=0; last=
steps='["bash",{"command":"echo '"$(head -c 3000 /dev/zero | tr '\0' 'y')"'"}]'
for i in 1 2 3 4 5 6 7 8 9 10 11 12; do
    "$bin" -p "SEQ: [$steps,$steps,$steps,$steps,$steps,$steps,$steps,$steps]" --yes --no-sandbox --json --session "kill-$i" >/dev/null 2>&1 </dev/null & pid=$!
    sleep "0.$(( (i * 37) % 60 + 5 ))"; kill -9 $pid 2>/dev/null; wait $pid 2>/dev/null
    f="$HOME/.jgoose/sessions/kill-$i.json"
    if [ -e "$f" ]; then made=$((made+1)); last="kill-$i"; valid "$f" || { bad=$((bad+1)); cp "$f" "$work/bad-$i.json"; }; fi
done
[ $bad = 0 ] && [ $made -ge 3 ]; check $? "a session file is whole after a kill -9 at any moment" "bad=$bad made=$made $(ls "$work" | grep bad-)"
out=$("$bin" -p "after the kill" --yes --no-sandbox --json --resume "$last" 2>&1 </dev/null); rc=$?
[ $rc = 0 ] && [ "$(field "$out" is_error)" = false ]; check $? "a killed session is resumed, its lock does not outlive the process" "rc=$rc $(printf '%s' "$out" | tail -c 300)"

# the provider goes away: an error and a non-zero exit, not a hang and not an empty answer
stop_fake_provider; srv=
t0=$(date +%s); out=$("$bin" -p "anyone there" --yes --no-sandbox --json 2>&1 </dev/null); rc=$?; t1=$(date +%s)
[ $rc != 0 ] && [ "$(field "$out" is_error)" = true ] && [ $((t1 - t0)) -lt 60 ]; check $? "a provider that is gone is an error" "rc=$rc secs=$((t1 - t0)) $out"

[ $fails = 0 ]
