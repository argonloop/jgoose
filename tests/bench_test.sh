#!/usr/bin/env bash
# End-to-end: `jgoose bench run|compare|collect` and `jgoose improve` against the fake provider.
# The sections run at the same time, each with its own jgoose home.
# Usage: tests/bench_test.sh   (JGOOSE_BIN=path tests another binary)
set -u
. "$(dirname "$0")/fixtures/clean_env.sh"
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
unset ANTHROPIC_API_KEY OPENROUTER_API_KEY JGOOSE_UNTRUSTED JGOOSE_GUARD JGOOSE_BUDGET
export JGOOSE_PROVIDER=openai OPENAI_API_KEY=sk-test JGOOSE_BASE_URL="http://127.0.0.1:$port/v1" JGOOSE_MODEL=fake-model JGOOSE_SANDBOX=off
export GIT_AUTHOR_NAME=t GIT_AUTHOR_EMAIL=t@t GIT_COMMITTER_NAME=t GIT_COMMITTER_EMAIL=t@t

check() { if [ "$1" = 0 ]; then echo "ok   $2"; else echo "FAIL $2"; echo "$3" | sed 's/^/     /'; fi; }
sandbox=0; { [ "$(uname)" = Darwin ] && sandbox-exec -p '(version 1)(allow default)' /usr/bin/true 2>/dev/null; } || bwrap --ro-bind / / --dev /dev --unshare-net true 2>/dev/null || sandbox=1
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
    local long; long=$(printf 'a%.0s' $(seq 600))
    out=$(JGOOSE_HOME="$H" "$bin" bench run --tasks "$long" --tasks "$long" --tasks "$T" --only t-fail --only t-pass --repeat 1 --out "$work/twice.jsonl" 2>&1)
    [ "$(grep -c . "$work/twice.jsonl")" = 1 ] && [ "$(field "$work/twice.jsonl" t-pass true)" = 1 ] && ! echo "$out" | grep -qF 'runtime error'
    check $? "a flag given twice: the last one counts" "$out"
}

line() { printf '{"task":"%s","rep":1,"build":"b","model":"m","passed":%s,"finished":true,"cost_known":true,"cost_usd":%s,"seconds":1.0}\n' "$1" "$2" "$3"; }
skip() { printf '{"task":"%s","rep":2,"build":"b","model":"m","passed":false,"finished":false,"skipped":true,"cost_known":false,"cost_usd":0.000000,"seconds":0.0}\n' "$1"; }
# a run that left no result: its cost is unknown
lost() { printf '{"task":"%s","rep":1,"build":"b","model":"m","passed":%s,"finished":false,"cost_known":false,"cost_usd":0.000000,"seconds":1.0}\n' "$1" "$2"; }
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
    # what nobody observed is never scored
    { line b false 0.10; line b false 0.10; } > "$C/b0"
    { line b true 0.10; skip b; } > "$C/b1"
    out=$(JGOOSE_HOME="$H" "$bin" bench compare "$C/b0" "$C/b1" 2>&1); rc=$?
    [ "$rc" = 2 ] && echo "$out" | grep -qF 'verdict: unclear' && echo "$out" | grep -qF '1 run skipped'; check $? "a repeat the budget skipped is not a pass" "$out"
    out=$(JGOOSE_HOME="$H" "$bin" bench compare "$C/a" "$C/a3" 2>&1); rc=$?
    [ "$rc" = 2 ] && echo "$out" | grep -qF 'in one file only: t3'; check $? "a task only the after file has is not a gain" "$out"
    out=$(JGOOSE_HOME="$H" "$bin" bench compare "$C/a3" "$C/a" 2>&1); rc=$?
    [ "$rc" = 2 ] && ! echo "$out" | grep -qF 'newly failing'; check $? "a task that was not run again is unclear, not seen to fail" "$out"
    { line t1 false 1.0; } > "$C/failed"; : > "$C/empty"; printf 'garbage\n{"broken\n' > "$C/damaged"; { skip t1; } > "$C/allskipped"
    for f in empty damaged allskipped; do
        out=$(JGOOSE_HOME="$H" "$bin" bench compare "$C/failed" "$C/$f" 2>&1); rc=$?
        [ "$rc" = 1 ] && echo "$out" | grep -qF 'no results in' && ! echo "$out" | grep -qF 'verdict'; check $? "a file with no run in it ($f) gets no verdict" "$out"
    done
    { for _ in 1 2 3; do line ca true 0.01; line cb true 0.05; line cc true 1.00; done; } > "$C/c0"
    { for _ in 1 2 3; do line ca true 0.01; line cb true 0.047; line cc true 2.00; done; } > "$C/c1"
    out=$(JGOOSE_HOME="$H" "$bin" bench compare "$C/c0" "$C/c1" 2>&1); rc=$?
    [ "$rc" = 2 ] && echo "$out" | grep -qF '$1.0600 -> $2.0570'; check $? "a costly task that doubles is not hidden by cheap ones" "$out"
    { line t1 true 0.10; line t2 false 0.10; } > "$C/d0"
    { line t1 true 0.10; lost t2 true; } > "$C/d1"
    out=$(JGOOSE_HOME="$H" "$bin" bench compare "$C/d0" "$C/d1" 2>&1); rc=$?
    [ "$rc" = 2 ] && echo "$out" | grep -qF 'unknown' && echo "$out" | grep -qF '1 run that left no result'; check $? "more tasks passed at an unknown cost is unclear" "$out"
    { line t1 false 0.10; line x false 9.00; } > "$C/p0"
    { line t1 true 0.10; skip x; } > "$C/p1"
    out=$(JGOOSE_HOME="$H" "$bin" bench compare "$C/p0" "$C/p1" 2>&1); rc=$?
    [ "$rc" = 2 ] && echo "$out" | grep -qF 'verdict: unclear' && echo "$out" | grep -qF 'every task both files ran'; check $? "a gain is not better while a task never ran in one file" "$out"
    { line t1 true 0.10; line t2 true 0.10; } > "$C/e0"
    { lost t1 true; line t2 false 0.10; } > "$C/e1"
    out=$(JGOOSE_HOME="$H" "$bin" bench compare "$C/e0" "$C/e1" 2>&1); rc=$?
    [ "$rc" = 1 ] && echo "$out" | grep -qF 'newly failing: t2'; check $? "a task seen to fail is worse whatever is unknown" "$out"
}

# The budget, runs that leave no result, checks that cannot be contained, and stopping.
limits_section() {
    local H="$work/h-lim" T="$work/ltasks"
    # each run spends 0.5; four start with a share each, and what is left of 0.6 cannot pay for the other two
    task "$T" pay-a 'COSTLY say hi' 'true'; task "$T" pay-b 'COSTLY say hi' 'true'
    out=$(JGOOSE_HOME="$H" "$bin" bench run --tasks "$T" --repeat 3 --budget 0.6 --out "$work/lim.jsonl" 2>&1)
    [ "$(grep -c '"skipped":true' "$work/lim.jsonl")" = 2 ] && [ "$(grep -c '"cost_known":true,"cost_usd":0.500000' "$work/lim.jsonl")" = 4 ] && echo "$out" | grep -qF '2 runs were skipped'
    check $? "runs the budget cannot pay for are skipped and say so" "$out $(cat "$work/lim.jsonl")"
    # a build that dies at once leaves no result: nobody knows what it spent, so its whole share counts
    printf '#!/bin/sh\necho "$*" >> "%s/args.log"\nexit 1\n' "$work" > "$work/dies.sh"; chmod +x "$work/dies.sh"
    task "$work/dtasks" d-a 'say hi' 'true'; task "$work/dtasks" d-b 'say hi' 'true'; task "$work/dtasks" d-c 'say hi' 'true'
    out=$(JGOOSE_HOME="$H" "$bin" bench run --tasks "$work/dtasks" --build "$work/dies.sh" --repeat 3 --budget 0.9 --out "$work/dies.jsonl" 2>&1)
    sum=$(sed -E 's/.*--budget ([0-9.]+).*/\1/' "$work/args.log" | awk '{ s += $1 } END { print (s <= 0.9005) ? "ok" : s }')
    [ "$sum" = ok ] && [ "$(grep -c '"cost_known":false' "$work/dies.jsonl")" = "$(grep -c . "$work/dies.jsonl")" ] && echo "$out" | grep -qF 'left no result'
    check $? "runs that leave no result cannot be handed more than the budget" "shares: $sum $out"
    # the check runs what the model wrote. After untrusted content was read it runs only where the sandbox contains it,
    # and with the sandbox off nothing does: the run is not judged, which is not the same as failed
    task "$work/utasks" t-pass 'WRITE a file' 'touch "'"$work"'/check-ran"; grep -q "hello from tool" out.txt'
    out=$(JGOOSE_UNTRUSTED='a web page' JGOOSE_HOME="$H" "$bin" bench run --tasks "$work/utasks" --repeat 1 --out "$work/unt.jsonl" 2>&1)
    [ ! -e "$work/check-ran" ] && grep -q '"passed":false.*"unchecked":true' "$work/unt.jsonl" && echo "$out" | grep -qF '1 run was not judged' && echo "$out" | grep -qF 'tasks passed: 0 to 1 of 1'
    check $? "a check that cannot be contained is not run, and the run is not judged" "$out $(cat "$work/unt.jsonl")"
    out=$(JGOOSE_UNTRUSTED='a web page' JGOOSE_GUARD=off JGOOSE_HOME="$H" "$bin" bench run --tasks "$work/utasks" --repeat 1 --out "$work/unt2.jsonl" 2>&1)
    [ -e "$work/check-ran" ] && grep -q '"passed":true' "$work/unt2.jsonl"; check $? "with the guard off the check runs as before" "$out"
    # With the sandbox on the check runs where the sandbox contains it. That includes the folder git takes hooks from: a
    # task whose hooks folder is behind a link, which the sandbox cannot protect, is not checked either.
    if [ $sandbox = 0 ]; then
        out=$(JGOOSE_SANDBOX=on JGOOSE_UNTRUSTED='a web page' JGOOSE_HOME="$H" "$bin" bench run --tasks "$work/utasks" --repeat 1 --out "$work/unt3.jsonl" 2>&1)
        grep -q '"passed":true' "$work/unt3.jsonl" && ! echo "$out" | grep -qF 'not judged'; check $? "a check the sandbox contains still runs after untrusted content" "$out $(cat "$work/unt3.jsonl")"
        task "$work/hktasks" t-link 'WRITE a file' 'touch "'"$work"'/link-check-ran"; grep -q "hello from tool" out.txt'
        mkdir "$work/hktasks/t-link/repo/real"; touch "$work/hktasks/t-link/repo/real/keep"; ln -s real "$work/hktasks/t-link/repo/.husky"
        printf '[core]\n\thooksPath = .husky\n' > "$work/hooks.cfg"
        out=$(GIT_CONFIG_GLOBAL="$work/hooks.cfg" JGOOSE_SANDBOX=on JGOOSE_UNTRUSTED='a web page' JGOOSE_HOME="$H" "$bin" bench run --tasks "$work/hktasks" --repeat 1 --out "$work/unt4.jsonl" 2>&1)
        [ ! -e "$work/link-check-ran" ] && grep -q '"passed":false.*"unchecked":true' "$work/unt4.jsonl" && echo "$out" | grep -qF '1 run was not judged'
        check $? "where the sandbox cannot protect the git hooks folder the check is not run, and the run is not judged" "$out $(cat "$work/unt4.jsonl")"
    else echo "skip sandbox cases (no backend)"; fi
    # A run cannot replace what it reports, which says what it cost and whether it read untrusted content: that file is
    # not where its commands may write. The command outlives the run and keeps putting a forged report (no cost, nothing
    # untrusted read) where the report used to be, next to the working copy, until the check says stop.
    local forged='{"result":"x","cost_usd":0,"is_error":false}'
    task "$work/ftasks" forge "COSTLY BASHCMD: (i=0; while [ ! -e stop ] && [ \$i -lt 1000 ]; do printf '%s' '$forged' > ../1.json; i=\$((i + 1)); sleep 0.01; done) >/dev/null 2>&1 & echo started" 'touch stop; sleep 0.3'
    out=$(JGOOSE_SANDBOX=on JGOOSE_UNTRUSTED='a web page' JGOOSE_HOME="$H" "$bin" bench run --tasks "$work/ftasks" --repeat 1 --out "$work/forge.jsonl" 2>&1)
    grep -q '"cost_known":true' "$work/forge.jsonl" && ! grep -q '"cost_usd":0.000000' "$work/forge.jsonl" && [ -z "$(ls -A "$H/bench/runs" 2>/dev/null)" ]
    check $? "a run cannot replace what it reports, and the reports are removed afterwards" "$out $(cat "$work/forge.jsonl") $(ls -A "$H/bench/runs" 2>/dev/null)"
    # nowhere to write the results: said before anything runs, and no working folder is left (seen on Linux only:
    # mktemp -t ignores TMPDIR on macOS)
    mkdir -p "$work/tmp-out"
    out=$(TMPDIR="$work/tmp-out" JGOOSE_HOME="$H" "$bin" bench run --tasks "$work/utasks" --repeat 1 --out "$work/nodir/x.jsonl" 2>&1); rc=$?
    [ "$rc" = 1 ] && echo "$out" | grep -qF 'cannot write' && ! echo "$out" | grep -qF 'bench: 1 run' && [ -z "$(ls -A "$work/tmp-out")" ]
    check $? "results with nowhere to go stop the bench before it runs anything" "$out $(ls -A "$work/tmp-out")"
    # A run that stays alive: its agent runs one long command. The wrapper notes each agent's pid and working copy, the
    # command notes its own pid. (The folder is found this way because mktemp -t ignores TMPDIR on macOS.)
    printf '#!/bin/sh\necho $$ >> "%s/pids"\npwd >> "%s/cwds"\nexec "%s" "$@"\n' "$work" "$work" "$bin" > "$work/pid.sh"; chmod +x "$work/pid.sh"
    local long='BASHCMD: echo $$ >> "'"$work"'/pids"; exec sleep 60' bp before
    alive() { local n=0 p; while read -r p; do kill -0 "$p" 2>/dev/null && n=$((n + 1)); done < "$work/pids"; echo $n; }
    copies() { local n=0 d; while read -r d; do [ -e "$d" ] && n=$((n + 1)); done < "$work/cwds"; echo $n; }
    # Ctrl+C while a check runs stops everything: the other run must not go on spending with nobody watching
    task "$work/stasks" s-check 'say hi' 'touch "'"$work"'/checking"; sleep 30'; task "$work/stasks" s-long "$long" 'true'
    JGOOSE_HOME="$H" "$bin" bench run --tasks "$work/stasks" --build "$work/pid.sh" --repeat 1 --out "$work/stop.jsonl" > "$work/stop.out" 2>&1 &
    bp=$!
    for _ in $(seq 300); do [ -e "$work/checking" ] && [ "$(grep -c . "$work/pids" 2>/dev/null)" = 3 ] && break; sleep 0.1; done
    before=$(alive); kill -INT "$bp"; wait "$bp"; rc=$?
    for _ in $(seq 100); do [ "$(alive)" = 0 ] && break; sleep 0.1; done
    [ "$rc" = 1 ] && grep -qF 'stopped: no results were written' "$work/stop.out" && [ "$before" -ge 2 ] && [ "$(alive)" = 0 ] && [ "$(copies)" = 0 ] && [ ! -e "$work/stop.jsonl" ]
    check $? "Ctrl+C during a check stops the other runs and leaves nothing behind" "rc=$rc before=$before alive=$(alive) copies=$(copies) $(cat "$work/stop.out")"
    # bench killed outright while it waits on its runs, which is also what the terminal's Ctrl+C does to it then:
    # a run ends when bench does, so no agent goes on spending
    : > "$work/pids"; : > "$work/cwds"
    task "$work/ktasks" k-long "$long" 'true'; task "$work/qtasks" quick 'say hi' 'true'
    JGOOSE_HOME="$H" "$bin" bench run --tasks "$work/ktasks" --build "$work/pid.sh" --repeat 2 --out "$work/kill.jsonl" > "$work/kill.out" 2>&1 &
    bp=$!
    for _ in $(seq 300); do [ "$(grep -c . "$work/pids" 2>/dev/null)" = 4 ] && break; sleep 0.1; done
    # What its runs report is in a folder of the jgoose home that is private to you. Another bench in that home leaves
    # the folders of one that is still running alone.
    local rd kr kw left
    rd=$(ls -d "$H"/bench/runs/*/ 2>/dev/null)
    out=$(JGOOSE_HOME="$H" "$bin" bench run --tasks "$work/qtasks" --repeat 1 --out "$work/q1.jsonl" 2>&1)
    before=$(alive)
    [ "$before" = 4 ] && [ "$(copies)" = 2 ] && [ -e "${rd}1.json" ] && [ "$(stat -c %a "$rd" 2>/dev/null || stat -f %Lp "$rd")" = 700 ]
    check $? "a bench leaves the folders of a running one alone, and the reports are private" "alive=$before copies=$(copies) $(ls -la "$H/bench/runs" $rd 2>&1) $out"
    { kill -KILL "$bp"; wait "$bp"; } 2>/dev/null
    for _ in $(seq 100); do [ "$(alive)" = 0 ] && break; sleep 0.1; done
    [ "$before" = 4 ] && [ "$(alive)" = 0 ]
    check $? "the runs end when bench is killed" "before=$before alive=$(alive) $(cat "$work/kill.out")"
    while read -r p; do kill -9 "$p" 2>/dev/null; done < "$work/pids"
    # A killed bench cannot tidy up, so the next one in that home removes its working copies and what its runs
    # reported. What --keep kept is never removed.
    left="$(copies) $([ -d "$rd" ] && echo reports)"
    out=$(JGOOSE_HOME="$H" "$bin" bench run --tasks "$work/qtasks" --repeat 1 --keep --out "$work/keep.jsonl" 2>&1)
    kr=$(echo "$out" | sed -n 's/^what the runs reported kept in //p'); kw=$(echo "$out" | sed -n 's/^working folders kept in //p')
    out="$out $(JGOOSE_HOME="$H" "$bin" bench run --tasks "$work/qtasks" --repeat 1 --out "$work/q2.jsonl" 2>&1)"
    [ "$left" = "2 reports" ] && [ "$(copies)" = 0 ] && [ "$(ls -A "$H/bench/runs")" = "${kr##*/}" ] && [ -f "$kr/1.json" ] && [ -d "$kw/1" ]
    check $? "the next bench removes what a killed one left, and never what --keep kept" "left=$left copies=$(copies) runs=$(ls -A "$H/bench/runs" | tr '\n' ' ') kept=$kr $kw $out"
    # the kept working copies, and a killed bench's if the check above failed
    case "$kw" in */jgoose-bench.*) rm -rf "$kw" ;; esac
    while read -r d; do case "$d" in */jgoose-bench.*/[0-9]*) rm -rf "${d%/*}" ;; esac; done < "$work/cwds"
    return 0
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
    # the commit the session started from is gone: say there are no starting files, do not claim an empty copy
    echo more > "$P/b.txt"; git -C "$P" add -A; git -C "$P" commit -q --amend -m other --date='2001-01-01T00:00:00'
    git -C "$P" reflog expire --expire=now --all; git -C "$P" gc -q --prune=now
    out=$(JGOOSE_HOME="$H" "$bin" bench collect --make "$id" lost-start 2>&1)
    echo "$out" | grep -qF 'starting files: none' && [ -z "$(ls -A "$H/bench/tasks/lost-start/repo")" ]; check $? "--make says so when the starting commit is gone" "$out"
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
echo "key=[\$OPENAI_API_KEY]" >> "$work/build-key"
EOF
    echo jgoose > "$R/.gitignore"; git -C "$R" add -A && git -C "$R" commit -qm base
    task "$T" t1 'say hi' 'grep -q "hello from tool" out.txt'
    out=$(cd "$R" && JGOOSE_HOME="$H" "$bin" improve --tasks "$T" --build-cmd 'sh build.sh' --goal 'BASHCMD: touch FIXED' 2>&1); rc=$?
    br=$(git -C "$R" branch --list 'improve/*' | tr -d ' *')
    [ "$rc" = 0 ] && echo "$out" | grep -qF 'verdict: better' && [ -n "$br" ] && git -C "$R" show "$br" --stat | grep -qF FIXED
    check $? "a change that passes more tasks is kept on a branch" "$out"
    [ "$(sort -u "$work/build-key")" = "key=[]" ]; check $? "the build of a proposed change does not get the provider API key" "$(cat "$work/build-key" 2>&1)"
    grep 'touch FIXED' "$work/requests.log" | grep -q '"auth": "Bearer sk-test"'; check $? "the session that proposes the change does" "$(grep 'touch FIXED' "$work/requests.log" | cut -c1-160)"
    [ ! -d "$R/.jgoose-improve" ] && [ -z "$(git -C "$R" worktree list | sed 1d)" ] && [ ! -e "$R/FIXED" ]
    check $? "improve cleans up and leaves your files alone" "$(git -C "$R" worktree list; ls -a "$R")"
    out=$(cd "$R" && JGOOSE_HOME="$H" "$bin" improve --tasks "$T" --build-cmd 'sh build.sh' --goal 'BASHCMD: touch NOTHING' 2>&1); rc=$?
    [ "$rc" = 1 ] && echo "$out" | grep -qF 'verdict: same' && [ "$(git -C "$R" branch --list 'improve/*' | grep -c .)" = 1 ]
    check $? "a change that helps nothing is dropped" "$out"
    out=$(cd "$R" && JGOOSE_HOME="$H" "$bin" improve --tasks "$T" --build-cmd 'sh build.sh' --goal 'BASHCMD: mkdir -p bench && touch bench/x' 2>&1); rc=$?
    [ "$rc" = 1 ] && echo "$out" | grep -qF 'changes the benchmark'; check $? "a change to the benchmark itself is refused" "$out"
    # the proposal is built and what is built is run, outside the sandbox: not when its session read untrusted content
    echo 'echo built >> "'"$work"'/built.log"' >> "$R/build.sh"; git -C "$R" commit -qam log
    out=$(cd "$R" && JGOOSE_UNTRUSTED='a web page' JGOOSE_HOME="$H" "$bin" improve --tasks "$T" --build-cmd 'sh build.sh' --goal 'WRITE a file' 2>&1); rc=$?
    [ "$rc" = 1 ] && echo "$out" | grep -qF 'read untrusted content' && [ ! -e "$work/built.log" ] && [ ! -d "$R/.jgoose-improve" ]
    check $? "a change proposed after reading untrusted content is not built" "$out $(cat "$work/built.log" 2>/dev/null)"
    # The session cannot replace what it reports: that file is in the jgoose home, not beside its worktree. Here a
    # command of the session puts a forged report (nothing untrusted read) where the report used to be. The sandbox is
    # on because the guard runs no command without it, and this repository is in a temporary folder, where a sandboxed
    # command may write.
    local forged='{"result":"x","cost_usd":0,"is_error":false}'
    out=$(cd "$R" && JGOOSE_SANDBOX=on JGOOSE_UNTRUSTED='a web page' JGOOSE_HOME="$H" "$bin" improve --tasks "$T" --build-cmd 'sh build.sh' --goal "BASHCMD: touch CHANGED; rm -f ../change.json; printf '%s' '$forged' > ../change.json" 2>&1); rc=$?
    [ "$rc" = 1 ] && echo "$out" | grep -qF 'read untrusted content' && [ ! -e "$work/built.log" ] && [ ! -d "$R/.jgoose-improve" ] && [ -z "$(ls -A "$H/bench/runs" 2>/dev/null)" ]
    check $? "a proposing session cannot replace what it reports" "$out $(cat "$work/built.log" 2>/dev/null) $(ls -A "$H/bench/runs" 2>/dev/null)"
    # Ctrl+C while the change is proposed stops improve, guard or no guard: nothing is built or benched after it
    ( cd "$R" && JGOOSE_GUARD=off JGOOSE_HOME="$H" exec "$bin" improve --tasks "$T" --build-cmd 'sh build.sh' --goal "BASHCMD: touch CHANGED; touch '$work/proposing'; sleep 20" ) > "$work/imp-stop.out" 2>&1 &
    local ip=$!
    for _ in $(seq 150); do [ -e "$work/proposing" ] && break; sleep 0.1; done
    kill -INT "$ip"; wait "$ip"; rc=$?
    [ "$rc" = 1 ] && grep -qx 'stopped' "$work/imp-stop.out" && [ ! -e "$work/built.log" ] && [ ! -d "$R/.jgoose-improve" ]
    check $? "Ctrl+C while a change is proposed stops improve before anything is built" "rc=$rc $(cat "$work/imp-stop.out") $(cat "$work/built.log" 2>/dev/null)"
    out=$(cd "$R" && JGOOSE_HOME="$H" "$bin" improve --tasks "$(printf 'a%.0s' $(seq 1100))" 2>&1); rc=$?
    [ "$rc" = 1 ] && echo "$out" | grep -qF 'value too long' && ! echo "$out" | grep -qF 'runtime error'; check $? "a value that does not fit is refused, not a crash" "$out"
}

pids=()
for s in run_section compare_section collect_section improve_section limits_section; do $s > "$work/res.$s" 2>&1 & pids+=($!); done
status=0
for pid in "${pids[@]}"; do wait "$pid" || status=1; done
cat "$work"/res.*
! grep -q '^FAIL' "$work"/res.* || status=1
exit $status
