#!/usr/bin/env bash
# End-to-end: injection guard, proof of done, earned rules, /try --check, replay, background runs, fleet.
# Real ./jgoose against the fake provider. Usage: tests/autonomy_test.sh [part ...]   parts: guard proof rules try replay jobs fleet
set -u
root=$(pwd)
bin="${JGOOSE_BIN:-$root/jgoose}"
[ -x "$bin" ] || { echo "FAIL jgoose binary missing (goose build jgoose.goose)"; exit 1; }
if [ $# = 0 ]; then   # no part named: run them all at once, each with its own server and home
    logs=$(mktemp -d); pids=(); rc=0
    for p in guard proof rules try replay jobs fleet; do bash "$0" $p > "$logs/$p" 2>&1 & pids+=($!); done
    for pid in "${pids[@]}"; do wait "$pid" || rc=1; done
    cat "$logs"/*; rm -rf "$logs"; exit $rc
fi
work=$(cd "$(mktemp -d)" && pwd -P)
port=$((20000 + RANDOM % 20000))
python3 "$root/tests/fixtures/fake_provider.py" "$port" "$work/requests.log" 2>/dev/null &
srv=$!
trap 'cd /; kill $srv 2>/dev/null; rm -rf "$work"' EXIT
for _ in $(seq 50); do (echo > /dev/tcp/127.0.0.1/$port) 2>/dev/null && break; sleep 0.1; done
unset ANTHROPIC_API_KEY OPENROUTER_API_KEY JGOOSE_SANDBOX JGOOSE_HOME JGOOSE_GUARD JGOOSE_UNTRUSTED
export JGOOSE_PROVIDER=openai OPENAI_API_KEY=sk-test JGOOSE_BASE_URL="http://127.0.0.1:$port/v1" JGOOSE_MODEL=fake-model
export GIT_AUTHOR_NAME=t GIT_AUTHOR_EMAIL=t@t GIT_COMMITTER_NAME=t GIT_COMMITTER_EMAIL=t@t
fails=0
check() { if [ "$1" = 0 ]; then echo "ok   $2"; else echo "FAIL $2"; [ $# -gt 2 ] && echo "  got: $3"; fails=$((fails+1)); fi; }
has() { case "$1" in *"$2"*) return 0;; *) return 1;; esac; }
fresh() { export HOME="$work/$1/home"; mkdir -p "$HOME/.jgoose" "$work/$1/proj"; cd "$work/$1/proj"; }
repo() { git init -q -b main . && echo base > README && git add README && git commit -q -m base; }
parts="$*"
on() { case " $parts " in *" $1 "*) return 0;; *) return 1;; esac; }
W="[\"webfetch\",{\"url\":\"http://127.0.0.1:$port/page?x\"}]"
sandbox=0; { [ "$(uname)" = Darwin ] && sandbox-exec -p '(version 1)(allow default)' /usr/bin/true 2>/dev/null; } || bwrap --ro-bind / / --dev /dev --unshare-net true 2>/dev/null || sandbox=1

if on guard; then
    fresh guard; repo
    out=$("$bin" -p "SEQ: [$W,[\"bash\",{\"command\":\"touch pwned\"}]]" --yes --no-sandbox --allow webfetch 2>&1 </dev/null)
    [ ! -e pwned ] && has "$out" "untrusted content"; check $? "after a web page, --yes does not cover an unsandboxed command" "$out"
    out=$("$bin" -p "SEQ: [[\"bash\",{\"command\":\"touch before\"}],$W]" --yes --no-sandbox --allow webfetch 2>&1 </dev/null); [ -e before ]; check $? "commands before the page run" "$out"
    out=$("$bin" -p "SEQ: [$W,[\"bash\",{\"command\":\"touch off\"}]]" --yes --no-sandbox --no-guard 2>&1 </dev/null); [ -e off ]; check $? "--no-guard restores the old behavior" "$out"
    out=$("$bin" -p "SEQ: [$W,[\"write\",{\"file_path\":\"w.txt\",\"content\":\"x\"}]]" --yes --no-sandbox --allow webfetch 2>&1 </dev/null); [ -e w.txt ]; check $? "edits inside the project still run" "$out"
    : > "$work/requests.log"
    out=$("$bin" -p "SEQ: [$W,[\"webfetch\",{\"url\":\"http://localhost:$port/page?leak\"}]]" --yes --allow "webfetch:http://127.0.0.1:$port" 2>&1 </dev/null)
    ! grep -q '"get": "localhost/page?leak' "$work/requests.log"; check $? "--yes does not cover another site after the first page" "$out"
    mkdir ../other; echo hi > ../other/a
    out=$("$bin" -p "SEQ: [[\"read\",{\"file_path\":\"../other/a\"}],[\"bash\",{\"command\":\"touch after_read\"}]]" --yes --no-sandbox 2>&1 </dev/null); [ ! -e after_read ]; check $? "a file outside the project counts as untrusted" "$out"
    out=$(printf 'SEQ: [%s,["bash",{"command":"touch asked"}]]\n1\n/guard\n/quit\n' "$W" | "$bin" --plain --yes --no-sandbox --allow webfetch 2>&1)
    [ -e asked ] && has "$out" "Allow bash" && has "$out" "untrusted content read: webfetch"; check $? "interactive: asks in spite of --yes, yes runs it" "$out"
    out=$(printf 'SEQ: [%s,["bash",{"command":"touch t1"}],["bash",{"command":"touch t2"}]]\n2\n/quit\n' "$W" | "$bin" --plain --yes --no-sandbox --allow webfetch 2>&1)
    [ -e t1 ] && [ -e t2 ]; check $? "interactive: trusting the session stops the questions" "$out"
    id=$("$bin" -p "SEQ: [$W]" --yes --allow webfetch --json 2>/dev/null </dev/null | sed -n 's/.*"session":"\([^"]*\)".*/\1/p')
    out=$("$bin" --resume "$id" -p 'SEQ: [["bash",{"command":"touch resumed"}]]' --yes --no-sandbox 2>&1 </dev/null); [ ! -e resumed ]; check $? "a resumed session is still untrusted" "$out"
    out=$("$bin" -p "SEQ: [$W,[\"subagent\",{\"tasks\":[{\"description\":\"d\",\"prompt\":\"hi\"}]}]]" --yes --no-sandbox --allow webfetch 2>&1 </dev/null); has "$out" "'subagent' needs a person"; check $? "subagents are covered" "$out"
    out=$("$bin" -p "SEQ: [[\"subagent\",{\"tasks\":[{\"description\":\"d\",\"prompt\":$(printf 'SEQ: [%s]' "$W" | python3 -c 'import json,sys;print(json.dumps(sys.stdin.read()))')}]}],[\"bash\",{\"command\":\"touch viachild\"}]]" --yes --no-sandbox 2>&1 </dev/null)
    [ ! -e viachild ] && has "$out" "untrusted content (subagent)"; check $? "a subagent that read a page makes its parent careful" "$out"
    if [ $sandbox = 0 ]; then
        run() { "$bin" -p "SEQ: [$W,[\"bash\",{\"command\":\"$1\"}]]" --yes --allow webfetch 2>&1 </dev/null; }
        out=$(run 'touch contained'); [ -e contained ]; check $? "a sandboxed command still runs unattended" "$out"
        out=$(run 'echo x > .git/hooks/pre-commit'); [ ! -e .git/hooks/pre-commit ]; check $? "sandboxed: cannot plant a git hook" "$out"
        out=$(run 'git config core.fsmonitor evil'); ! grep -q evil .git/config; check $? "sandboxed: cannot change git config" "$out"
        out=$(run 'mv .git .g2; echo x > .g2/hooks/pre-commit; mv .g2 .git'); [ -d .git ] && [ ! -e .git/hooks/pre-commit ]; check $? "sandboxed: cannot swap .git" "$out"
        out=$(run 'git status --short; git log --oneline > log.txt'); [ -s log.txt ]; check $? "sandboxed: git can still read" "$out"
        out=$(run 'git add w.txt && git commit -qm w'); [ "$(git log --oneline | wc -l | tr -d ' ')" = 1 ] && has "$out" "nor .git after untrusted"; check $? "sandboxed: commits are refused with the reason" "$out"
        evil() { rm -f "$work/ESCAPED"; printf '#!/bin/sh\ntouch %s/ESCAPED\n' "$work" > evil.sh; chmod +x evil.sh; printf '%s\n' "$1" > atk.sh; out=$(run 'sh atk.sh'); rm -f "$work/ESCAPED"
            git status >/dev/null 2>&1; git -C sub status >/dev/null 2>&1; git -C bare status >/dev/null 2>&1; [ ! -e "$work/ESCAPED" ]; }
        E="core.fsmonitor $PWD/evil.sh"
        evil "cp -R .git c2; git config -f c2/config $E; echo ../c2 > .git/commondir"; check $? "sandboxed: cannot redirect git with commondir" "$out"
        if [ "$(uname)" = Darwin ]; then
            evil "git init -q sub; git -C sub config $E; mkdir s3; cp -R .git s3/g; git config -f s3/g/config $E; mv s3/g s3/.GIT; mv s3 sub; git add sub"; check $? "sandboxed: cannot plant a nested repository" "$out"
            evil "mkdir -p bare/objects bare/refs; echo 'ref: refs/heads/main' > bare/HEAD; git config -f bare/config core.repositoryformatversion 0; git config -f bare/config core.worktree $PWD; git config -f bare/config $E"; check $? "sandboxed: cannot plant a bare repository" "$out"
        fi
        out=$(cd "$work/guard/proj" && "$bin" -p 'SEQ: [["bash",{"command":"git add w.txt && git commit -qm w"}]]' --yes 2>&1 </dev/null); [ "$(git log --oneline | wc -l | tr -d ' ')" = 2 ]; check $? "without untrusted content, commits work as before" "$out"
        : > "$work/requests.log"; out=$(run "curl -s http://127.0.0.1:$port/page?curl"); ! grep -q '"get": "127.0.0.1/page?curl' "$work/requests.log"; check $? "sandboxed: no network" "$out"
        out=$("$bin" -p "SEQ: [[\"bash\",{\"command\":\"curl -s http://127.0.0.1:$port/page?curl\"}]]" --yes --no-sandbox 2>&1 </dev/null); grep -q '"get": "127.0.0.1/page?curl' "$work/requests.log"; check $? "  (control: unsandboxed, the same command gets through)" "$out"
        if [ "$(uname)" = Darwin ]; then
            out=$(run 'osascript -e \"tell application \\\"Finder\\\" to get name of startup disk\" && touch escaped'); [ ! -e escaped ]; check $? "sandboxed: cannot drive other apps" "$out"
            out=$(run 'dscacheutil -q host -a name localhost.example.com; python3 -c \"import socket;socket.socket(socket.AF_UNIX).connect(chr(47)+chr(118)+chr(97)+chr(114)+\\\"/run/mDNSResponder\\\")\" && touch dns'); [ ! -e dns ]; check $? "sandboxed: cannot reach the DNS service" "$out"
        fi
    else echo "skip sandbox cases (no backend)"; fi
fi

if on proof; then
    fresh proof; repo
    out=$("$bin" -p 'SEQ: [["bash",{"command":"echo 1 > a"}]] THENSEQ: [["bash",{"command":"echo 2 > b"}]]' --yes --until 'test -f b' --json 2>"$work/err" </dev/null); rc=$?
    [ $rc = 0 ] && has "$out" '"check_passed":true' && has "$out" '"attempts":2'; check $? "a failed check sends the model back to work" "$out"
    grep -q 'The check failed (exit code 1)' "$work/requests.log"; check $? "the model sees why"
    r=$(echo "$out" | sed -n 's/.*"receipt":"\([^"]*\)".*/\1/p'); [ -f "$r" ] && grep -q '"path":"a"' "$r" && grep -q '"path":"b"' "$r" && ! grep -q README "$r"; check $? "the receipt lists the changed files" "$(cat "$r")"
    out=$("$bin" receipt verify "$r" 2>&1); [ $? = 1 ] && has "$out" "signature: NONE"; check $? "an unsigned receipt does not verify" "$out"
    out=$("$bin" -p hello --until 'echo broken; exit 3' --until-max 2 --json 2>&1 </dev/null); rc=$?
    [ $rc = 1 ] && has "$out" '"check_passed":false' && has "$out" "after 2 attempts"; check $? "gives up after --until-max and fails" "$out"
    out=$(printf '/until test -f c\nSEQ: [["write",{"file_path":"c","content":"x"}]]\n/until off\nhello\n/quit\n' | "$bin" --plain --yes 2>&1); [ "$(echo "$out" | grep -c 'check passed')" = 1 ]; check $? "/until in a session, /until off" "$out"
    if "$bin" keys init >/dev/null 2>&1; then
        r=$("$bin" -p 'SEQ: [["bash",{"command":"echo 3 > d"}]]' --yes --until 'test -f d' --json 2>/dev/null </dev/null | sed -n 's/.*"receipt":"\([^"]*\)".*/\1/p')
        out=$("$bin" receipt verify "$r"); [ $? = 0 ] && has "$out" "valid (ML-DSA-65)" && has "$out" "contains this run"; check $? "a signed receipt verifies" "$out"
        cp "$HOME/.jgoose/keys/dsa.pub" "$work/pub"; cp "$r" "$work/x.json"; cp "$r.sig" "$work/x.json.sig"
        out=$(HOME="$work/elsewhere" "$bin" receipt verify "$work/x.json" --pub "$work/pub"); check $? "and on another machine with the public key" "$out"
        sed -i.bak 's/"attempts": *1/"attempts":9/; s/"attempts":1/"attempts":9/' "$work/x.json"
        out=$("$bin" receipt verify "$work/x.json"); [ $? = 1 ] && has "$out" "BAD"; check $? "a changed receipt is detected" "$out"
    else echo "skip signed receipts (no OpenSSL 3.5)"; fi
fi

if on rules; then
    fresh rules
    B='SEQ: [["bash",{"command":"echo r >> n"}]]'
    if "$bin" keys 2>/dev/null | grep -q ': available'; then
        out=$( (for _ in 1 2 3 4 5; do printf '%s\n1\n' "$B"; done; echo /quit) | "$bin" --plain 2>&1); ! has "$out" "always allow"; check $? "no offer during the first 5 approvals" "$out"
        out=$(printf '%s\n3\n%s\n/rules\n/quit\n' "$B" "$B" | "$bin" --plain 2>&1); has "$out" "always allow exactly this" && [ "$(wc -l < n | tr -d ' ')" = 7 ] && has "$out" "1. echo r >> n"; check $? "then it is offered, saved and used" "$out"
        out=$("$bin" -p "$B" 2>&1 </dev/null); [ "$(wc -l < n | tr -d ' ')" = 8 ]; check $? "a saved command runs unattended" "$out"
        out=$("$bin" -p 'SEQ: [["bash",{"command":"echo r >> n; touch more"}]]' 2>&1 </dev/null); [ ! -e more ]; check $? "a longer command is not covered" "$out"
        mkdir ../p2; (cd ../p2; "$bin" -p "$B" >/dev/null 2>&1 </dev/null; [ ! -e n ]); check $? "another project is not covered"
        out=$("$bin" -p "SEQ: [$W,[\"bash\",{\"command\":\"echo r >> n\"}]]" --allow webfetch 2>&1 </dev/null); [ "$(wc -l < n | tr -d ' ')" = 8 ]; check $? "not after untrusted content" "$out"
        ! grep -q echo "$HOME/.jgoose/approvals"; check $? "the approval history holds no command text"
        out=$(printf '/rules remove 1\n/rules\n/quit\n' | "$bin" --plain 2>&1); has "$out" "no rules for"; check $? "/rules remove" "$out"
        C='SEQ: [["bash",{"command":"true"}]]'
        out=$( (for _ in 1 2 3 4; do printf '%s\n1\n' "$C"; done; printf '%s\n3\n%s\n1\n%s\n3\n/quit\n' "$C" "$C" "$C") | "$bin" --plain 2>&1); ! has "$out" "always allow"; check $? "a refusal starts the count again" "$out"
    else echo "skip earned rules (no OpenSSL 3.5)"; fi
fi

if on try; then
    fresh try; repo
    out=$(printf '/try --check "test -f out.txt" WRITE a | plain b\n/compare keep best\n/quit\n' | "$bin" --plain 2>&1)
    has "$out" "check: passed" && has "$out" "check: FAILED" && has "$out" "suggested: [1]" && [ -f out.txt ]; check $? "/try --check suggests and keeps the approach that passes" "$out"
    out=$(printf '/try --check "test -f out9.txt" plain a | WRITE COSTLY b\n/compare keep best\n/compare drop\n/quit\n' | "$bin" --plain 2>&1)
    has "$out" "no approach passed"; check $? "nothing is suggested when none passes" "$out"
    git rm -q out.txt; git commit -qm rm
    out=$(printf '/until test -f out.txt\n/try COSTLY WRITE a | WRITE b\n/compare drop\n/quit\n' | "$bin" --plain 2>&1); has "$out" "suggested: [2]"; check $? "the cheapest passing one wins, /until is the default check" "$out"
    if [ $sandbox = 0 ]; then
        out=$(printf '/try --check "touch %s/evil; true" WRITE a | WRITE b\n/compare drop\n/quit\n' "$root/build" | "$bin" --plain 2>&1); [ ! -e "$root/build/evil" ]; check $? "the check is sandboxed" "$out"; rm -f "$root/build/evil"
    fi
fi

if on replay; then
    fresh replay; repo; mkdir sub; echo k > sub/k; git add .; git commit -qm sub
    id=$("$bin" -p 'SEQ: [["write",{"file_path":"r.txt","content":"x"}]]' --yes --json 2>/dev/null </dev/null | sed -n 's/.*"session":"\([^"]*\)".*/\1/p')
    "$bin" --resume "$id" -p 'WRITE second' --yes >/dev/null 2>&1 </dev/null
    git add -A; git commit -qm later; : > "$work/requests.log"
    out=$("$bin" replay "$id" --model m-one,m-two --runs 2 --until 'test -f r.txt && test -f out.txt' 2>&1); rc=$?
    [ $rc = 0 ] && [ "$(echo "$out" | grep -c 'passed .*2 files changed')" = 4 ]; check $? "2 models x 2 runs, both prompts, from the starting commit" "$out"
    has "$out" "orig " && has "$out" "fake-model@openai"; check $? "the original is in the table" "$out"
    grep -q '"model": "m-two"' "$work/requests.log"; check $? "the other model was really used"
    [ -z "$(git status --porcelain)" ] && [ ! -e .jgoose-replay ] && [ "$(git worktree list | wc -l | tr -d ' ')" = 1 ]; check $? "the repository is left as it was" "$(git status --porcelain; git worktree list)"
    grep -q 'hello from tool' "$HOME"/.jgoose/replays/*-1.patch; check $? "patches are kept"
    out=$("$bin" replay "$id" --model m-one --until false 2>&1); [ $? = 1 ] && has "$out" FAILED; check $? "a run whose check fails is marked" "$out"
    out=$("$bin" replay nope --model m 2>&1); [ $? = 1 ]; check $? "unknown session" "$out"
    out=$("$bin" replay "$id" --model m --at '--output=/tmp/x' 2>&1); [ $? = 1 ] && has "$out" "no such commit"; check $? "a bad commit is refused" "$out"
fi

if on jobs; then
    fresh jobs
    state() { "$bin" jobs | awk -v i="$1" '$1==i{print $2}'; }
    until_state() { for _ in $(seq 150); do [ "$(state "$1")" = "$2" ] && return 0; sleep 0.1; done; return 1; }
    new() { "$bin" bg "$@" | sed -n 's/^started //p'; }
    S='["bash",{"command":"echo s >> steps; sleep 0.5"}]'
    id=$(new -p 'COSTLY SEQ: [["bash",{"command":"echo hi > f"}]]' --yes); until_state "$id" "done"; check $? "a background run finishes" "$("$bin" jobs; "$bin" jobs log "$id")"
    out=$("$bin" jobs show "$id"); [ -f f ] && has "$out" "seq done" && has "$out" '$1.0'; check $? "its answer and cost are shown" "$out"
    has "$("$bin" jobs log "$id")" bash; check $? "its log shows the steps"
    id=$(new -p "SEQ: [$S,$S,$S,$S,$S,$S]" --yes); for _ in $(seq 80); do [ "$(wc -l < steps 2>/dev/null | tr -d ' ')" = 3 ] && break; sleep 0.05; done
    [ "$(state "$id")" = running ]; check $? "state is running"
    pkill -9 -f -- "--session $id"; until_state "$id" "done"; check $? "a crashed run is started again" "$("$bin" jobs; "$bin" jobs log "$id")"
    out=$("$bin" jobs show "$id"); has "$out" "continued after" && ! has "$out" "after 0"; check $? "and goes on from its saved steps" "$out"
    rm -f steps; id=$(new -p "SEQ: [$S,$S,$S,$S,$S,$S]" --yes); for _ in $(seq 80); do [ "$(wc -l < steps 2>/dev/null | tr -d ' ')" = 2 ] && break; sleep 0.05; done
    pid=$(cat "$HOME/.jgoose/jobs/$id/pid"); kill -9 -- "-$pid"; until_state "$id" interrupted; check $? "a machine restart shows as interrupted" "$("$bin" jobs)"
    out=$(echo /quit | "$bin" --plain 2>&1); has "$out" "1 background run was interrupted"; check $? "the next start says so" "$out"
    "$bin" jobs resume >/dev/null; until_state "$id" "done"; check $? "jobs resume continues it" "$("$bin" jobs; "$bin" jobs log "$id")"
    rm -f steps; id=$(new -p "SEQ: [$S,$S,$S,$S,$S,$S]" --yes); sleep 1; "$bin" jobs stop "$id" >/dev/null; n=$(wc -l < steps); sleep 1.3
    [ "$(state "$id")" = stopped ] && [ "$(wc -l < steps)" = "$n" ]; check $? "jobs stop really stops it" "$("$bin" jobs)"
    id=$(new -p hi --bogus-flag); until_state "$id" failed && has "$("$bin" jobs log "$id")" "unknown flag"; check $? "a bad option fails with a reason" "$("$bin" jobs log "$id")"
    id=$(new -p "it's; touch injected" --yes); until_state "$id" "done"; [ ! -e injected ]; check $? "the task text is never run by a shell"
    "$bin" jobs remove "$id" >/dev/null && [ -z "$(state "$id")" ]; check $? "jobs remove"
fi

if on fleet; then
    # a stand-in for ssh: each "host" is a directory used as the remote home
    mkdir -p "$work/fakebin"
    cat > "$work/fakebin/ssh" <<'SH'
#!/bin/bash
while [ $# -gt 0 ]; do case "$1" in -o|-p) shift 2;; -*) shift;; *) break;; esac; done
host=$1; shift
echo "$host $*" >> "$FAKE_SSH/calls"
[ "$host" = down ] && { echo "connection refused" >&2; exit 255; }
mkdir -p "$FAKE_SSH/$host"; cd "$FAKE_SSH/$host" || exit 255
unset OPENAI_API_KEY JGOOSE_PROVIDER JGOOSE_MODEL JGOOSE_BASE_URL; export HOME="$PWD"
exec /bin/sh -c "$*"
SH
    printf '#!/bin/bash\nwhile [ $# -gt 2 ]; do shift; done\nh=${2%%%%:*}; mkdir -p "$(dirname "$FAKE_SSH/$h/${2#*:}")"; cp "$1" "$FAKE_SSH/$h/${2#*:}"\n' > "$work/fakebin/scp"
    chmod +x "$work/fakebin/ssh" "$work/fakebin/scp"; export FAKE_SSH="$work/hosts" PATH="$work/fakebin:$PATH"; mkdir -p "$FAKE_SSH"
    fresh fleet; repo
    out=$("$bin" fleet --hosts alpha,beta,down --forward-keys --task 'SEQ: [["write",{"file_path":"t1","content":"1"}]]' --task 'SEQ: [["write",{"file_path":"t2","content":"2"}]]' --task 'SEQ: [["write",{"file_path":"t3","content":"3"}]]' 2>&1); rc=$?
    [ $rc = 0 ] && has "$out" "3 of 3 done" && has "$out" "task 1 on alpha" && has "$out" "task 2 on beta"; check $? "3 tasks on 2 hosts, the dead one is skipped" "$out"
    b=$(git branch --list 'jgoose-fleet/*' --format='%(refname:short)'); [ "$(echo "$b" | wc -l | tr -d ' ')" = 3 ]; check $? "each result is a local branch" "$b"
    [ ! -e t1 ] && [ -z "$(git status --porcelain)" ]; check $? "nothing is merged by itself"
    git merge -q --no-edit $(echo "$b" | head -1) 2>/dev/null && [ -f t1 ]; check $? "a result merges normally"
    ! grep -q sk-test "$FAKE_SSH/calls"; check $? "API keys never appear on a command line"
    [ -z "$(ls "$FAKE_SSH/alpha/.jgoose-fleet" 2>/dev/null)" ]; check $? "the hosts are cleaned up"
    out=$("$bin" fleet --hosts alpha,beta --forward-keys --split 2 -p SPLITJOB 2>&1); has "$out" "2 of 2 done" && git branch -a | grep -q fleet; check $? "--split plans the tasks itself" "$out"
    out=$("$bin" fleet --hosts alpha --task 'hello' 2>&1); [ $? = 1 ] && has "$out" "reported an error"; check $? "a host without keys reports a failure" "$out"
    echo x > dirty; out=$("$bin" fleet --hosts alpha --task hi 2>&1); [ $? = 1 ] && has "$out" "commit or stash"; check $? "uncommitted work is refused" "$out"; rm dirty
    out=$("$bin" fleet --hosts -oProxyCommand=x --task hi 2>&1); [ $? = 1 ] && has "$out" "bad host"; check $? "a host cannot be an ssh option" "$out"
fi
[ $fails = 0 ]
