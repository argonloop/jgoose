#!/usr/bin/env bash
# End-to-end: `jgoose bench run|compare|collect` and `jgoose improve` against the fake provider.
# The sections run at the same time, each with its own jgoose home.
# Usage: tests/bench_test.sh   (JGOOSE_BIN=path tests another binary)
set -u
root=$(pwd)
bin="${JGOOSE_BIN:-$root/jgoose}"
case "$bin" in /*) ;; *) bin="$root/$bin" ;; esac
[ -x "$bin" ] || { echo "FAIL jgoose binary missing (goose build jgoose.goose)"; exit 1; }
work=$(mktemp -d)
port=$((20000 + RANDOM % 20000))
python3 "$root/tests/fixtures/fake_provider.py" "$port" "$work/requests.log" 2>/dev/null &
srv=$!
trap 'kill $srv 2>/dev/null; rm -rf "$work"' EXIT
for _ in $(seq 50); do (echo > /dev/tcp/127.0.0.1/$port) 2>/dev/null && break; sleep 0.1; done
unset ANTHROPIC_API_KEY OPENROUTER_API_KEY
export JGOOSE_PROVIDER=openai OPENAI_API_KEY=sk-test JGOOSE_BASE_URL="http://127.0.0.1:$port/v1" JGOOSE_MODEL=fake-model JGOOSE_SANDBOX=off
export GIT_AUTHOR_NAME=t GIT_AUTHOR_EMAIL=t@t GIT_COMMITTER_NAME=t GIT_COMMITTER_EMAIL=t@t

check() { if [ "$1" = 0 ]; then echo "ok   $2"; else echo "FAIL $2"; echo "$3" | sed 's/^/     /'; fi; }
task() { # dir id prompt check [file content]
    mkdir -p "$1/$2/repo"; printf '%s' "$3" > "$1/$2/prompt.txt"; printf '%s\n' "$4" > "$1/$2/check.sh"
    [ $# -ge 6 ] && printf '%s' "$6" > "$1/$2/repo/$5"; return 0; }
field() { grep -c "\"task\":\"$2\".*\"passed\":$3" "$1"; }

run_section() {
    local T="$work/tasks" H="$work/h-run"
    task "$T" t-pass 'WRITE a file' 'grep -q "hello from tool" out.txt' seed.txt seed
    task "$T" t-fail 'say hi' 'test -f never.txt'
    # the agent rewrites check.sh in its working copy: the check that runs is the task's own, not the copy
    task "$T" t-tamper 'BASHCMD: printf "exit 0" > check.sh; touch prompt.txt' 'test -f never.txt'
    out=$(JGOOSE_HOME="$H" "$bin" bench run --tasks "$T" --repeat 2 --out "$work/a.jsonl" 2>&1); rc=$?
    [ "$rc" = 0 ] && [ "$(grep -c . "$work/a.jsonl")" = 6 ]; check $? "bench run writes one line per run" "$out"
    [ "$(field "$work/a.jsonl" t-pass true)" = 2 ] && [ "$(field "$work/a.jsonl" t-fail false)" = 2 ]
    check $? "a check that passes counts, one that fails does not" "$(cat "$work/a.jsonl")"
    [ "$(field "$work/a.jsonl" t-tamper false)" = 2 ]; check $? "the agent cannot change the check" "$(cat "$work/a.jsonl")"
    [ ! -e "$T/t-pass/repo/out.txt" ] && [ "$(cat "$T/t-pass/repo/seed.txt")" = seed ]; check $? "the task's own files are not touched" "$(ls "$T/t-pass/repo")"
    echo "$out" | grep -qE 't-pass +2/2' && echo "$out" | grep -qE 't-fail +0/2' && echo "$out" | grep -qF 'tasks passed: 1 of 3'
    check $? "bench run prints a table" "$out"
    ! ls "$H/sessions" 2>/dev/null | grep -qv '^bench-'; check $? "bench sessions are named bench-" "$(ls "$H/sessions")"
    out=$(JGOOSE_HOME="$H" "$bin" bench run --tasks "$T" --only t-pass --repeat 1 --out "$work/b.jsonl" 2>&1)
    [ "$(grep -c . "$work/b.jsonl")" = 1 ]; check $? "--only runs one task" "$out"
    out=$(JGOOSE_HOME="$H" "$bin" bench run --tasks "$work/none" 2>&1); [ $? != 0 ] && echo "$out" | grep -qF 'no tasks'
    check $? "an empty task folder is an error" "$out"
}

line() { printf '{"task":"%s","rep":1,"build":"b","model":"m","passed":%s,"finished":true,"cost_usd":%s,"seconds":1.0}\n' "$1" "$2" "$3"; }
compare_section() {
    local C="$work/cmp" H="$work/h-cmp"; mkdir -p "$C"
    { line t1 true 0.10; line t2 true 0.10; } > "$C/a"
    { line t1 true 0.10; line t2 false 0.10; } > "$C/worse"
    { line t1 true 0.10; line t2 true 0.10; line t3 true 0.1; } > "$C/a3"
    { line t1 true 0.10; line t2 true 0.10; line t3 false 0.1; } > "$C/a3x"
    { line t1 true 0.20; line t2 true 0.20; } > "$C/costly"
    { line t1 true 0.05; line t2 true 0.05; } > "$C/cheaper"
    out=$(JGOOSE_HOME="$H" "$bin" bench compare "$C/a" "$C/worse" 2>&1); rc=$?
    [ "$rc" = 1 ] && echo "$out" | grep -qF 'verdict: worse' && echo "$out" | grep -qF 'newly failing: t2'; check $? "a newly failing task is worse" "$out"
    out=$(JGOOSE_HOME="$H" "$bin" bench compare "$C/a3x" "$C/a3" 2>&1)
    echo "$out" | grep -qF 'verdict: better'; check $? "more tasks passed and none lost is better" "$out"
    out=$(JGOOSE_HOME="$H" "$bin" bench compare "$C/a" "$C/costly" 2>&1); rc=$?
    [ "$rc" = 2 ] && echo "$out" | grep -qF 'verdict: unclear'; check $? "same results at a higher cost is unclear" "$out"
    out=$(JGOOSE_HOME="$H" "$bin" bench compare "$C/a" "$C/cheaper" 2>&1)
    echo "$out" | grep -qF 'verdict: better'; check $? "same results, 5% cheaper or more, is better" "$out"
    out=$(JGOOSE_HOME="$H" "$bin" bench compare "$C/a" "$C/a" 2>&1); rc=$?
    [ "$rc" = 0 ] && echo "$out" | grep -qF 'verdict: same'; check $? "identical results are the same" "$out"
}

collect_section() {
    local H="$work/h-col" P="$work/proj"
    mkdir -p "$P" && git -C "$P" init -q && echo base > "$P/a.txt" && git -C "$P" add -A && git -C "$P" commit -qm base
    (cd "$P" && JGOOSE_HOME="$H" "$bin" -p 'BASHCMD: echo [cancelled by user]' --yes > /dev/null 2>&1)
    (cd "$P" && JGOOSE_HOME="$H" "$bin" -p 'say hi' --yes > /dev/null 2>&1)
    out=$(JGOOSE_HOME="$H" "$bin" bench collect 2>&1)
    [ "$(echo "$out" | grep -c 'stopped')" = 1 ] && ! echo "$out" | grep -qF 'say hi'; check $? "collect lists failed runs only" "$out"
    id=$(echo "$out" | grep 'stopped' | awk '{print $1}')
    out=$(JGOOSE_HOME="$H" "$bin" bench collect --make "$id" my-task 2>&1)
    d="$H/bench/tasks/my-task"
    grep -qF 'BASHCMD: echo' "$d/prompt.txt" && [ "$(cat "$d/repo/a.txt")" = base ] && ! sh "$d/check.sh" 2>/dev/null
    check $? "--make writes the prompt, the starting files and a check that fails until written" "$out $(ls -R "$d")"
    out=$(JGOOSE_HOME="$H" "$bin" bench collect --make "$id" my-task 2>&1); [ $? != 0 ]; check $? "--make never overwrites a task" "$out"
    out=$(JGOOSE_HOME="$H" "$bin" bench collect --make "$id" '../evil' 2>&1); [ $? != 0 ] && [ ! -e "$H/bench/evil" ]
    check $? "--make refuses a name with a path in it" "$out"
}

improve_section() {
    local R="$work/repo" H="$work/h-imp" T="$work/itasks"
    mkdir -p "$R/bench" && git -C "$R" init -q
    # the "build" wraps the real jgoose; once FIXED exists in the source, it asks the model to write the file the task needs
    cat > "$R/build.sh" <<EOF
#!/bin/sh
if [ -f FIXED ]; then printf '#!/bin/sh\nprintf WRITE | exec "%s" "\$@"\n' "$bin" > jgoose
else printf '#!/bin/sh\nexec "%s" "\$@"\n' "$bin" > jgoose; fi
chmod +x jgoose
EOF
    echo jgoose > "$R/.gitignore"; git -C "$R" add -A && git -C "$R" commit -qm base
    task "$T" t1 'say hi' 'grep -q "hello from tool" out.txt'
    out=$(cd "$R" && JGOOSE_HOME="$H" "$bin" improve --tasks "$T" --build-cmd 'sh build.sh' --goal 'BASHCMD: touch FIXED' 2>&1); rc=$?
    br=$(git -C "$R" branch --list 'improve/*' | tr -d ' *')
    [ "$rc" = 0 ] && echo "$out" | grep -qF 'verdict: better' && [ -n "$br" ] && git -C "$R" show "$br" --stat | grep -qF FIXED
    check $? "a change that passes more tasks is kept on a branch" "$out"
    [ ! -d "$R/.jgoose-improve" ] && [ -z "$(git -C "$R" worktree list | sed 1d)" ] && [ ! -e "$R/FIXED" ]
    check $? "improve cleans up and leaves your files alone" "$(git -C "$R" worktree list; ls -a "$R")"
    out=$(cd "$R" && JGOOSE_HOME="$H" "$bin" improve --tasks "$T" --build-cmd 'sh build.sh' --goal 'BASHCMD: touch NOTHING' 2>&1); rc=$?
    [ "$rc" = 1 ] && echo "$out" | grep -qF 'verdict: same' && [ "$(git -C "$R" branch --list 'improve/*' | grep -c .)" = 1 ]
    check $? "a change that helps nothing is dropped" "$out"
    out=$(cd "$R" && JGOOSE_HOME="$H" "$bin" improve --tasks "$T" --build-cmd 'sh build.sh' --goal 'BASHCMD: mkdir -p bench && touch bench/x' 2>&1); rc=$?
    [ "$rc" = 1 ] && echo "$out" | grep -qF 'changes the benchmark'; check $? "a change to the benchmark itself is refused" "$out"
}

pids=()
for s in run_section compare_section collect_section improve_section; do $s > "$work/res.$s" 2>&1 & pids+=($!); done
status=0
for pid in "${pids[@]}"; do wait "$pid" || status=1; done
cat "$work"/res.*
! grep -q '^FAIL' "$work"/res.* || status=1
exit $status
