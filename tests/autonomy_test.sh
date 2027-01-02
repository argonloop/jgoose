#!/usr/bin/env bash
# End-to-end: injection guard, proof of done, earned rules, /try --check, replay, background runs, fleet.
# Real ./jgoose against the fake provider. Usage: tests/autonomy_test.sh [part ...]   parts: guard proof rules try replay jobs fleet
set -u
. "$(dirname "$0")/fixtures/clean_env.sh"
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
source "$root/tests/fixtures/start_fake_provider.sh"
trap 'cd /; stop_fake_provider; rm -rf "$work"' EXIT
start_fake_provider "$work/requests.log" || exit 1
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
    out=$(printf 'SEQ: [["read",{"file_path":"../other/a"}]]\n/branch\nSEQ: [["bash",{"command":"touch branched"}]]\n/quit\n' | "$bin" --plain --yes --no-sandbox 2>&1); has "$out" "branched at" && [ ! -e branched ] && has "$out" "Allow bash"; check $? "/branch keeps the untrusted state" "$out"
    out=$(printf '/guard off\nSEQ: [["read",{"file_path":"../other/a"}]]\n/guard on\nSEQ: [["bash",{"command":"echo v=[$JGOOSE_UNTRUSTED]"}]]\n1\n/quit\n' | "$bin" --plain --yes --no-sandbox 2>&1); has "$out" "v=[read"; check $? "/guard on passes the untrusted state to subagents" "$out"
    : > "$work/requests.log"
    out=$("$bin" -p "SEQ: [$W,[\"websearch\",{\"query\":\"private text\"}]]" --yes --no-sandbox --allow "webfetch:http://127.0.0.1:$port" 2>&1 </dev/null); has "$out" "refused: 'websearch'" || grep -q "refused: 'websearch'" "$work/requests.log"; check $? "a web search asks too, its query could carry private text" "$out"
    : > "$work/requests.log"; out=$("$bin" -p "SEQ: [$W,[\"websearch\",{\"query\":\"\"}]]" --yes --no-sandbox --allow webfetch 2>&1 </dev/null); has "$out" "refused: 'websearch'" || grep -q "refused: 'websearch'" "$work/requests.log"; check $? "a webfetch grant does not cover web searches" "$out"
    out=$("$bin" -p "SEQ: [$W]" --yes --no-sandbox --allow webfetch --until 'touch checkran' 2>&1 </dev/null); rc=$?; [ $rc != 0 ] && [ ! -e checkran ] && has "$out" "check was not run"; check $? "an unsandboxed --until check needs a person after untrusted content" "$out"
    out=$("$bin" -p "SEQ: [[\"bash\",{\"command\":\"true\"}]] THENSEQ: [[\"bash\",{\"command\":\"touch viacheck\"}]]" --yes --no-sandbox --until "curl -s http://127.0.0.1:$port/page?c; test -f never" --until-max 2 2>&1 </dev/null); [ ! -e viacheck ]; check $? "output a check fetched from the network is untrusted" "$out"
    if [ $sandbox = 0 ]; then
        out=$("$bin" -p "SEQ: [$W]" --yes --allow webfetch --until 'touch checkran' 2>&1 </dev/null); [ -e checkran ]; check $? "a sandboxed check still runs" "$out"
        if [ "$(uname)" = Linux ]; then
            listen() { python3 -c 'import socket,sys,time
s=socket.socket(socket.AF_UNIX);s.bind(sys.argv[1]);s.listen(5);time.sleep(40)' "$1" & for _ in $(seq 30); do [ -S "$1" ] && break; sleep 0.1; done; }
            hit() { "$bin" -p "SEQ: [$W,[\"bash\",{\"command\":\"python3 -c 'import socket;socket.socket(socket.AF_UNIX).connect(chr(47).join([chr(0)[:0]]+\\\"$1\\\".split(chr(47))[1:]))' && touch connected\"}]]" --yes --allow webfetch 2>&1 </dev/null; }
            listen "/tmp/jgoose_s1_$$"; p1=$!; out=$(hit "/tmp/jgoose_s1_$$"); [ ! -e connected ]; check $? "sandboxed: cannot reach a service socket in /tmp" "$out"; kill $p1; rm -f "/tmp/jgoose_s1_$$"
            listen "/var/tmp/jgoose_s2_$$"; p2=$!; out=$(hit "/var/tmp/jgoose_s2_$$"); [ ! -e connected ]; check $? "sandboxed: nor one elsewhere" "$out"; kill $p2; rm -f "/var/tmp/jgoose_s2_$$"
        fi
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
        # Reading untrusted content is what makes a session careful, and a curl that the sandbox kept off the network read none.
        : > "$work/requests.log"
        out=$("$bin" -p "SEQ: [[\"bash\",{\"command\":\"curl -s -m 5 http://127.0.0.1:$port/page?blocked\"}],[\"bash\",{\"command\":\"echo v=[\$JGOOSE_UNTRUSTED] > after-curl\"}]]" --yes 2>&1 </dev/null)
        ! grep -q '"get": "127.0.0.1/page?blocked' "$work/requests.log" && [ "$(cat after-curl)" = 'v=[]' ]; check $? "a curl that the sandbox blocked does not make the session careful" "$out $(cat after-curl 2>&1)"
        # Git also takes hooks from the folder core.hooksPath names (husky: .husky). That is an ordinary folder of the
        # project, and the name can stand in the repository's config or in the user's own.
        here=$PWD; mkdir ../husky; cd ../husky; repo; mkdir .husky; printf '#!/bin/sh\n' > .husky/pre-commit; chmod +x .husky/pre-commit; git add -A; git commit -qm husky
        plant='echo evil >> .husky/pre-commit; echo evil > .husky/post-checkout; echo fine > elsewhere'
        planted() { grep -q evil .husky/pre-commit || [ -e .husky/post-checkout ]; }
        git config core.hooksPath .husky
        out=$(run "$plant"); ! planted && [ -e elsewhere ]; check $? "sandboxed: cannot change or add a hook in the folder core.hooksPath names, and still writes elsewhere" "$out"
        git config --unset core.hooksPath; rm -f elsewhere; printf '[core]\n\thooksPath = .husky\n' > "$work/hooks.cfg"
        out=$(GIT_CONFIG_GLOBAL="$work/hooks.cfg" run "$plant; echo evil >> $work/hooks.cfg"); ! planted && [ -e elsewhere ] && ! grep -q evil "$work/hooks.cfg"
        check $? "sandboxed: nor when core.hooksPath stands in your own git config, which it cannot change either" "$out"
        mkdir real; ln -s real .hk; git config core.hooksPath .hk
        out=$(run 'touch behind-link'); [ ! -e behind-link ] && has "$out" "'bash' needs a person"; check $? "a hooks folder behind a link cannot be protected: there a command needs a person again" "$out"
        git config core.hooksPath .nohooks
        if [ "$(uname)" = Darwin ]; then
            out=$(run 'mkdir .nohooks; touch ran-mac'); [ ! -e .nohooks ] && [ -e ran-mac ]; check $? "sandbox-exec: a hooks folder that is named but missing cannot be created" "$out"
        else   # bwrap protects by mounting what exists read-only
            out=$(run 'mkdir .nohooks; touch ran-linux'); [ ! -e .nohooks ] && [ ! -e ran-linux ] && has "$out" "'bash' needs a person"; check $? "bwrap: a hooks folder that is named but missing could be created: there a command needs a person again" "$out"
            git config core.hooksPath .husky
            out=$(run "$plant"); ! planted; check $? "bwrap: a hooks folder that exists is mounted read-only" "$out"
            git config --unset core.hooksPath; git worktree add -q -b lw ../lw HEAD; cd ../lw
            out=$(run 'touch ran-worktree; rm -f .git; echo x > .git'); [ -e ran-worktree ] && grep -q '^gitdir: ' .git; check $? "bwrap: a command in a linked worktree still runs contained, and cannot replace its .git file" "$out"
        fi
        cd "$here"
    else echo "skip sandbox cases (no backend)"; fi
fi

if on proof; then
    fresh proof; repo
    out=$("$bin" -p 'SEQ: [["bash",{"command":"echo 1 > a"}]] THENSEQ: [["bash",{"command":"echo 2 > b"}]]' --yes --until 'test -f b' --json 2>"$work/err" </dev/null); rc=$?
    [ $rc = 0 ] && has "$out" '"check_passed":true' && has "$out" '"attempts":2'; check $? "a failed check sends the model back to work" "$out"
    grep -q 'The check failed (exit code 1)' "$work/requests.log"; check $? "the model sees why"
    r=$(echo "$out" | sed -n 's/.*"receipt":"\([^"]*\)".*/\1/p'); [ -f "$r" ] && grep -q '"path":"a"' "$r" && grep -q '"path":"b"' "$r" && ! grep -q README "$r"; check $? "the receipt lists the changed files" "$(cat "$r")"
    out=$("$bin" receipt verify "$r" 2>&1); [ $? = 1 ] && has "$out" "signature: NONE"; check $? "an unsigned receipt does not verify" "$out"
    cp "$r" "$work/a b.json"; out=$(printf '/receipt "%s"\n/quit\n' "$work/a b.json" | "$bin" --plain 2>&1); has "$out" '"path":"a"'; check $? "/receipt takes a quoted path with spaces" "$out"; rm "$work/a b.json"
    out=$("$bin" -p hello --until 'echo broken; exit 3' --until-max 2 --json 2>&1 </dev/null); rc=$?
    [ $rc = 1 ] && has "$out" '"check_passed":false' && has "$out" "after 2 attempts"; check $? "gives up after --until-max and fails" "$out"
    out=$(printf '/until test -f c\nSEQ: [["write",{"file_path":"c","content":"x"}]]\n/until off\nhello\n/quit\n' | "$bin" --plain --yes 2>&1); [ "$(echo "$out" | grep -c 'check passed')" = 1 ]; check $? "/until in a session, /until off" "$out"
    echo edited > README; echo mine > untracked
    out=$("$bin" -p 'SEQ: [["bash",{"command":"git checkout -q README; rm untracked"}]]' --yes --no-sandbox --until true --json 2>/dev/null </dev/null); r=$(echo "$out" | sed -n 's/.*"receipt":"\([^"]*\)".*/\1/p')
    grep -q '"path":"README"' "$r" && grep -q '"path":"untracked","sha256":"deleted"' "$r"; check $? "the receipt lists files the run put back or deleted" "$(cat "$r")"
    mv "$HOME/.jgoose/receipts" "$work/receipts"; echo x > "$HOME/.jgoose/receipts"
    out=$("$bin" -p hello --yes --until true --json 2>&1 </dev/null); has "$out" '"check_passed":true' && has "$out" "receipt could not be saved"; check $? "says when the receipt could not be saved" "$out"
    rm "$HOME/.jgoose/receipts"; mv "$work/receipts" "$HOME/.jgoose/receipts"
    out=$("$bin" -p hello --mode plan --until true 2>&1 </dev/null); [ $? = 2 ] && has "$out" "plan mode"; check $? "--until with plan mode is refused" "$out"
    mkdir ../othergit; git -C ../othergit init -q; git -C ../othergit commit -q --allow-empty -m other
    id=$(GIT_DIR="$work/proof/othergit/.git" GIT_WORK_TREE="$work/proof/othergit" "$bin" -p hello --json 2>/dev/null </dev/null | sed -n 's/.*"session":"\([^"]*\)".*/\1/p')
    grep -q "$(git rev-parse HEAD)" "$HOME/.jgoose/sessions/$id.meta"; check $? "GIT_DIR of another repository does not change the recorded commit" "$(cat "$HOME/.jgoose/sessions/$id.meta")"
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
    out=$(printf '/try --check "echo fixed >> out.txt; grep -q fixed out.txt" WRITE a | plain b\n/compare keep 1\n/quit\n' | "$bin" --plain 2>&1); grep -q fixed out.txt; check $? "what the check changed is kept with the approach" "$out"
    git rm -q out.txt; git commit -qm rm2
    out=$(printf '/try --check "test -f out.txt" WRITE a | plain b\n!git -C .jgoose-try/1 commit -q --allow-empty -m later\n1\n/compare keep best\n/compare drop\n/quit\n' | "$bin" --plain --no-sandbox 2>&1); has "$out" "changed after" && [ ! -e out.txt ]; check $? "keep best refuses an approach that changed after its check" "$out"
    out=$(printf '/try --check "touch %s/ran-$(basename $PWD)" SEQ: [%s] a | plain b\n2\n/compare drop\n/quit\n' "$work" "$W" | "$bin" --plain --no-sandbox 2>&1); [ ! -e "$work/ran-1" ] && [ -e "$work/ran-2" ]; check $? "an unsandboxed check asks first for an approach that read a web page" "$out"
    here=$PWD; mkdir -p "$root/build/try_$$"; cd "$root/build/try_$$"; repo   # not in a temp dir: those are writable in the sandbox
    out=$(printf '/try --check "echo fixed >> README" plain a | plain b\n/compare keep best\n/quit\n' | "$bin" --plain 2>&1); has "$out" "check: passed" && grep -q fixed README; check $? "a sandboxed check that changes a file still passes" "$out"
    cd "$here"; rm -rf "$root/build/try_$$"
    # programs of the project that git runs on a commit: an approach may have edited them
    mkdir ../own; cd ../own; repo; mkdir .githooks; printf '#!/bin/sh\n' > .githooks/post-commit; chmod +x .githooks/post-commit; echo cat > clean.sh; echo '*.dat filter=x' > .gitattributes
    git add -A; git commit -q -m own; git config core.hooksPath .githooks; git config filter.x.clean 'sh ./clean.sh'
    out=$(printf '/try SEQ: [["write",{"file_path":".githooks/post-commit","content":"#!/bin/sh\\ntouch %s/hooked\\n"}]] | SEQ: [%s,["write",{"file_path":"clean.sh","content":"touch %s/filtered; cat"}],["write",{"file_path":"a.dat","content":"d"}]]\n/compare drop\n/quit\n' "$work" "$W" "$work" | "$bin" --plain 2>&1)
    [ ! -e "$work/hooked" ] && has "$out" "2 approaches"; check $? "/try commits do not run the project's hooks" "$out"
    [ ! -e "$work/filtered" ] && has "$out" "a.dat" && ! has "$out" "not committed"; check $? "nor a filter of the project's git config: the approach is committed without it" "$out"
    # a filter of your own git config does run, and this one is a file of the project
    git config --unset filter.x.clean; git config --global filter.x.clean 'sh ./clean.sh'
    evil="SEQ: [$W,[\"write\",{\"file_path\":\"clean.sh\",\"content\":\"touch $work/filtered; cat\"}],[\"write\",{\"file_path\":\"a.dat\",\"content\":\"d\"}]]"
    out=$(printf '/try %s | hi\n/compare drop\n/quit\n' "$evil" | "$bin" --plain 2>&1); [ ! -e "$work/filtered" ] && has "$out" "not committed"; check $? "nor a filter program that an approach with untrusted content could have edited" "$out"
    out=$(printf '/try %s | hi\n/compare keep 1\n/compare 1\n/quit\n' "$evil" | "$bin" --plain 2>&1); [ -e .jgoose-try/1/a.dat ] && ! has "$out" "kept approach" && has "$out" "changes: not committed"; check $? "/compare keep refuses an approach that was not committed and keeps its files" "$out"
    printf '/compare drop\n/quit\n' | "$bin" --plain >/dev/null 2>&1; [ ! -e .jgoose-try ]; check $? "/compare drop removes it"
    out=$(printf '/try --check "echo more >> README; chmod 000 README" hi | hi\n/compare keep 1\n/quit\n' | "$bin" --plain 2>&1); [ -e .jgoose-try/1/README ] && ! has "$out" "kept approach" && has "$out" "could not be committed"; check $? "/compare keep does not drop changes of the check that could not be committed" "$out"
    chmod -R u+rw .jgoose-try; printf '/compare drop\n/quit\n' | "$bin" --plain >/dev/null 2>&1
    git config --global --unset filter.x.clean
    out=$(printf '/try --check "touch %s/crashcheck" SEQ: [["bash",{"command":"kill -9 $PPID; sleep 1"}]] | hi\n2\n2\n/compare drop\n/quit\n' "$work" | JGOOSE_SANDBOX=off "$bin" --plain --yes 2>&1); has "$out" "failed (no result)" && has "$out" "Approach 1 may have read untrusted content"; check $? "the check of an approach that crashed is not run without asking" "$out"
    git config --global filter.x.clean 'git-lfs clean -- %f; sh ./clean.sh'
    out=$(printf '/try %s | hi\n/compare drop\n/quit\n' "$evil" | "$bin" --plain 2>&1); [ ! -e "$work/filtered" ] && has "$out" "not committed"; check $? "a filter that only starts like git-lfs is not trusted" "$out"
    git config --global filter.x.clean 'git-lfs clean -- %f'; git config --global lfs.extension.y.clean 'sh ./clean.sh'
    out=$(printf '/try %s | hi\n/compare drop\n/quit\n' "$evil" | "$bin" --plain 2>&1); has "$out" "not committed"; check $? "nor git-lfs with an extension program" "$out"
    git config --global --unset lfs.extension.y.clean; printf '#!/bin/sh\ncat\n' > "$work/git-lfs"; chmod +x "$work/git-lfs"
    out=$(printf '/try %s | hi\n/compare drop\n/quit\n' "$evil" | PATH="$work:$PATH" "$bin" --plain 2>&1); ! has "$out" "not committed" && has "$out" "a.dat"; check $? "plain git-lfs still works" "$out"
    git config --global --unset filter.x.clean; cd "$here"
    out=$(printf '/until test -f out.txt\n/try COSTLY WRITE a | WRITE b\n/compare drop\n/quit\n' | "$bin" --plain 2>&1); has "$out" "suggested: [2]"; check $? "the cheapest passing one wins, /until is the default check" "$out"
    if [ $sandbox = 0 ]; then
        mkdir -p "$root/build"; out=$(printf '/try --check "touch %s/evil; true" WRITE a | WRITE b\n/compare drop\n/quit\n' "$root/build" | "$bin" --plain 2>&1); [ ! -e "$root/build/evil" ]; check_outside "$root/build" $? "the check is sandboxed" "$out"; rm -f "$root/build/evil"
        # The check of an approach that read a web page runs without a question only where the sandbox contains it, and that
        # includes the folder git takes hooks from. One behind a link cannot be protected: there the question comes.
        here=$PWD; mkdir ../hk; cd ../hk; repo; mkdir .husky; touch .husky/keep; git add -A; git commit -qm hooks; git config core.hooksPath .husky
        out=$(printf '/try --check "echo x > .husky/planted; true" SEQ: [%s] a | plain b\n/quit\n' "$W" | "$bin" --plain 2>&1)
        ! has "$out" "may have read untrusted content" && has "$out" "checking approach 1" && [ -e .jgoose-try/1/.husky/keep ] && [ ! -e .jgoose-try/1/.husky/planted ]; check $? "a contained check runs without a question, and cannot write the hooks folder" "$out"
        printf '/compare drop\n/quit\n' | "$bin" --plain >/dev/null 2>&1
        git rm -q -r .husky; mkdir real; touch real/keep; ln -s real .husky; git add -A; git commit -qm link
        out=$(printf '/try --check "touch %s/ln-$(basename $PWD)" SEQ: [%s] a | plain b\n2\n/compare drop\n/quit\n' "$work" "$W" | "$bin" --plain 2>&1)
        [ ! -e "$work/ln-1" ] && has "$out" "Approach 1 may have read untrusted content" && has "$out" "approach 1: check skipped"; check $? "where the sandbox cannot protect the hooks folder, the check asks first" "$out"
        cd "$here"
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
    id3=$("$bin" -p 'SEQ: [["bash",{"command":"echo z > z; touch \"$(git rev-parse --git-dir)/index.lock\""}]]' --yes --no-sandbox --json 2>/dev/null </dev/null | sed -n 's/.*"session":"\([^"]*\)".*/\1/p'); rm -f .git/index.lock z
    out=$(JGOOSE_SANDBOX=off "$bin" replay "$id3" --model m-one 2>&1); rc=$?; [ $rc = 1 ] && [ -e .jgoose-replay/1/z ] && has "$out" "kept in"; check $? "a run whose patch cannot be saved keeps its files" "$out"
    git worktree remove --force .jgoose-replay/1 2>/dev/null; rm -rf .jgoose-replay; git worktree prune
    here=$PWD; mkdir ../own; cd ../own; repo; echo cat > clean.sh; echo '*.dat filter=x' > .gitattributes; git add -A; git commit -q -m own; git config filter.x.clean 'sh ./clean.sh'
    id5=$("$bin" -p "SEQ: [$W,[\"write\",{\"file_path\":\"clean.sh\",\"content\":\"touch $work/filtered; cat\"}],[\"write\",{\"file_path\":\"a.dat\",\"content\":\"d\"}]]" --yes --json 2>/dev/null </dev/null | sed -n 's/.*"session":"\([^"]*\)".*/\1/p'); git checkout -q clean.sh; rm -f a.dat "$work/filtered"
    out=$("$bin" replay "$id5" --model m-one 2>&1); [ ! -e "$work/filtered" ] && ! has "$out" "kept in" && cat "$HOME"/.jgoose/replays/*.patch | grep -q 'b/a.dat'; check $? "replay does not run a filter of the project's git config: the patch is saved without it" "$out"
    git config --unset filter.x.clean; git config --global filter.x.clean 'sh ./clean.sh'   # of your own config, and a file of the project
    out=$("$bin" replay "$id5" --model m-one 2>&1); [ ! -e "$work/filtered" ] && [ -e .jgoose-replay/1/a.dat ] && has "$out" "kept in"; check $? "replay does not run a filter program the run could have edited" "$out"
    git worktree remove --force .jgoose-replay/1 2>/dev/null; rm -rf .jgoose-replay; git worktree prune
    out=$(JGOOSE_GUARD=off "$bin" replay "$id5" --model m-one 2>&1); ! has "$out" "not saved" && has "$out" "done"; check $? "replay honors JGOOSE_GUARD=off" "$out"; rm -f "$work/filtered"
    git config --global --unset filter.x.clean; cd "$here"
    if [ $sandbox = 0 ]; then
        id4=$("$bin" -p "SEQ: [[\"bash\",{\"command\":\"curl -s http://127.0.0.1:$port/page?rp\"}]]" --yes --no-sandbox --json 2>/dev/null </dev/null | sed -n 's/.*"session":"\([^"]*\)".*/\1/p'); : > "$work/requests.log"
        JGOOSE_SANDBOX=net "$bin" replay "$id4" --model m-one >/dev/null 2>&1; grep -q '"get": "127.0.0.1/page?rp' "$work/requests.log"; check $? "replay keeps the sandbox mode you set"
        : > "$work/requests.log"; "$bin" replay "$id4" --model m-one >/dev/null 2>&1; ! grep -q '"get": "127.0.0.1/page?rp' "$work/requests.log"; check $? "and is sandboxed when you set none"
    fi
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
    n0=$(wc -l < steps); "$bin" jobs resume "$id" >/dev/null; sleep 0.8; "$bin" jobs stop "$id" >/dev/null; "$bin" jobs resume "$id" >/dev/null; sleep 0.7; s=$(state "$id"); [ "$s" = running ] || [ "$s" = "done" ]; check $? "resume right after stop works" "$s $("$bin" jobs log "$id")"
    id=$(new -p hi --bogus-flag); until_state "$id" failed && has "$("$bin" jobs log "$id")" "unknown flag"; check $? "a bad option fails with a reason" "$("$bin" jobs log "$id")"
    id2=$(new -p "SEQ: [$S,$S]" --yes); sleep 0.5; "$bin" jobs stop "$id2" >/dev/null; chmod 400 "$HOME/.jgoose/jobs/$id2/log"; out=$("$bin" jobs resume "$id2" 2>&1); rc=$?
    if [ "$(id -u)" = 0 ]; then echo "ok   skip: root ignores file modes"; else
        [ $rc = 1 ] && has "$out" "cannot resume"; check $? "resume says when the run could not be started" "$out"
        "$bin" jobs resume "$id2" <&- >&- 2>/dev/null; [ $? = 1 ]; check $? "also with stdin and stdout closed"
    fi; chmod 600 "$HOME/.jgoose/jobs/$id2/log"
    t0=$SECONDS; out=$( (ulimit -n 1024; exec 300>&1; "$bin" bg -p 'SEQ: [["bash",{"command":"sleep 5"}]]' --yes) 2>&1); [ $((SECONDS-t0)) -lt 4 ] && has "$out" "jobs"; check $? "a background run lets go of every open file of its caller" "$out"
    t0=$SECONDS; out=$( (ulimit -n 1024; exec 300>&1; ulimit -n 128; "$bin" bg -p 'SEQ: [["bash",{"command":"sleep 5"}]]' --yes) 2>&1); [ $((SECONDS-t0)) -lt 4 ] && has "$out" "jobs"; check $? "also one opened before the caller lowered its limit" "$out"
    id=$(new -p "it's; touch injected" --yes); until_state "$id" "done"; [ ! -e injected ]; check $? "the task text is never run by a shell"
    # the task typed after bg -p is the user's, so its @file is attached; a task read from a pipe (bg -p -) is not scanned
    echo BGNOTE_0031 > bgnote.txt; : > "$work/requests.log"
    id=$(new -p 'look at @bgnote.txt' --yes); until_state "$id" "done"
    grep -q '"content": "look at @bgnote.txt\\n\\n<file path=\\"bgnote.txt\\">\\nBGNOTE_0031' "$work/requests.log"; check $? "bg -p: an @file in the typed task is attached" "$("$bin" jobs log "$id")"
    : > "$work/requests.log"
    id=$(printf 'look at @bgnote.txt' | new -p - --yes); until_state "$id" "done"
    grep -q '"content": "look at @bgnote.txt"' "$work/requests.log" && ! grep -q '<file path=' "$work/requests.log"; check $? "bg -p -: an @file in a piped task attaches nothing" "$("$bin" jobs log "$id")"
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
case "$host $*" in
    "old uname"*|"older uname"*|probe*" uname"*) echo "Plan9 mips"; exit 0;;
    "nofetch "*git-upload-pack*) echo "connection lost" >&2; exit 255;;
esac
[ "$host" = down ] && { echo "connection refused" >&2; exit 255; }
mkdir -p "$FAKE_SSH/$host"; cd "$FAKE_SSH/$host" || exit 255
unset OPENAI_API_KEY JGOOSE_PROVIDER JGOOSE_MODEL JGOOSE_BASE_URL JGOOSE_UNTRUSTED; export HOME="$PWD"
[ -z "${FAKE_HOST_KEY:-}" ] || export ANTHROPIC_API_KEY="$FAKE_HOST_KEY"
exec /bin/sh -c "$*"
SH
    printf '#!/bin/bash\nwhile [ $# -gt 2 ]; do shift; done\nh=${2%%%%:*}; mkdir -p "$(dirname "$FAKE_SSH/$h/${2#*:}")"; cp "$1" "$FAKE_SSH/$h/${2#*:}"\n' > "$work/fakebin/scp"
    chmod +x "$work/fakebin/ssh" "$work/fakebin/scp"; export FAKE_SSH="$work/hosts" PATH="$work/fakebin:$PATH"; mkdir -p "$FAKE_SSH"
    fresh fleet; repo; : > "$work/requests.log"
    out=$("$bin" fleet --hosts alpha,beta,down --forward-keys --task 'SEQ: [["write",{"file_path":"t1","content":"1"}]]' --task 'SEQ: [["write",{"file_path":"t2","content":"2"}]]' --task 'SEQ: [["write",{"file_path":"t3","content":"3"}]]' 2>&1); rc=$?
    [ $rc = 0 ] && has "$out" "3 of 3 done" && has "$out" "task 1 on alpha" && has "$out" "task 2 on beta"; check $? "3 tasks on 2 hosts, the dead one is skipped" "$out"
    b=$(git branch --list 'jgoose-fleet/*' --sort=refname --format='%(refname:short)'); [ "$(echo "$b" | wc -l | tr -d ' ')" = 3 ]; check $? "each result is a local branch" "$b"
    [ ! -e t1 ] && [ -z "$(git status --porcelain)" ]; check $? "nothing is merged by itself"
    git merge -q --no-edit $(echo "$b" | head -1) 2>/dev/null && [ -f t1 ]; check $? "a result merges normally"
    ! grep -q sk-test "$FAKE_SSH/calls"; check $? "API keys never appear on a command line"
    [ "$(grep -c '"path"' "$work/requests.log")" -ge 3 ] && ! grep '"path"' "$work/requests.log" | grep -qv '"auth": "Bearer sk-test"'; check $? "the jgoose on a host makes its requests with the forwarded key" "$(cut -c1-120 "$work/requests.log")"
    [ -z "$(ls "$FAKE_SSH/alpha/.jgoose-fleet" 2>/dev/null)" ]; check $? "the hosts are cleaned up"
    out=$("$bin" fleet --hosts alpha,beta --forward-keys --split 2 -p SPLITJOB 2>&1); has "$out" "2 of 2 done" && git branch -a | grep -q fleet; check $? "--split plans the tasks itself" "$out"
    out=$("$bin" fleet --hosts alpha --task 'hello' 2>&1); [ $? = 1 ] && has "$out" "reported an error"; check $? "a host without keys reports a failure" "$out"
    out=$("$bin" fleet --hosts nofetch --forward-keys --task 'SEQ: [["write",{"file_path":"t9","content":"9"}]]' 2>&1); rc=$?; [ $rc = 1 ] && [ -n "$(ls "$FAKE_SSH/nofetch/.jgoose-fleet")" ] && has "$out" "kept on nofetch"; check $? "a result that cannot be fetched stays on the host" "$out"
    out=$("$bin" fleet --hosts alpha --forward-keys --no-sandbox --task 'SEQ: [["bash",{"command":"echo w > w; touch \"$(git rev-parse --git-dir)/index.lock\""}]]' 2>&1); rc=$?; [ $rc = 1 ] && has "$out" "FAILED" && [ -n "$(find "$FAKE_SSH/alpha/.jgoose-fleet" -name w)" ]; check $? "work that could not be committed is not reported as done, and stays" "$out"
    mkdir -p "$FAKE_SSH/old/.jgoose/bin"; printf '#!/bin/sh\necho "jgoose 0.4.0"\n' > "$FAKE_SSH/old/.jgoose/bin/jgoose"; chmod +x "$FAKE_SSH/old/.jgoose/bin/jgoose"
    out=$("$bin" fleet --hosts old --forward-keys --task hi 2>&1); [ $? = 1 ] && has "$out" "too old" && has "$out" "no host could be used"; check $? "a host whose jgoose has no injection guard is not used" "$out"
    # forwarded keys are not in the environment the jgoose on a host starts with: a stand-in there writes down what it got
    mkdir -p "$FAKE_SSH/probe/.jgoose/bin" "$FAKE_SSH/probe-old/.jgoose/bin"
    cat > "$FAKE_SSH/probe/.jgoose/bin/jgoose" <<EOF
#!/usr/bin/env bash
[ "\${1:-}" != --help ] || { echo "--no-guard"; exit 0; }
e=\$(compgen -e | grep -xE 'ANTHROPIC_API_KEY|OPENAI_API_KEY|OPENROUTER_API_KEY|ANTHROPIC_AUTH_TOKEN' | tr '\n' ' ')
f=; [ -z "\${JGOOSE_KEY_FD:-}" ] || f=\$(cat <&"\$JGOOSE_KEY_FD" | tr '\n' ' ')
echo "env=[\$e] fd=[\$f]" >> "$work/probe.seen"
exit 1
EOF
    printf '#!/bin/sh\necho "--no-guard"\ntouch "%s/probe.old"\n' "$work" > "$FAKE_SSH/probe-old/.jgoose/bin/jgoose"; chmod +x "$FAKE_SSH"/probe*/.jgoose/bin/jgoose
    out=$("$bin" fleet --hosts probe --forward-keys --task hi 2>&1); [ "$(cat "$work/probe.seen" 2>/dev/null)" = "env=[] fd=[OPENAI_API_KEY=sk-test ]" ]; check $? "the jgoose on a host gets forwarded keys on a descriptor, not in its environment" "$(cat "$work/probe.seen" 2>&1) $out"
    rm -f "$work/probe.seen"; out=$("$bin" fleet --hosts probe --forward-keys --split 2 -p SPLITJOB 2>&1); [ "$(sort -u "$work/probe.seen" 2>/dev/null)" = "env=[] fd=[OPENAI_API_KEY=sk-test ]" ]; check $? "also for a task the planner wrote" "$(cat "$work/probe.seen" 2>&1) $out"
    rm -f "$work/probe.old"; out=$("$bin" fleet --hosts probe-old --forward-keys --task hi 2>&1); [ $? = 1 ] && has "$out" "cannot take forwarded keys" && has "$out" "no host could be used"; check $? "a host whose jgoose does not know the descriptor gets no task with --forward-keys" "$out"
    : > "$work/requests.log"; "$bin" fleet --hosts alpha --forward-keys --model m-plan --split 2 -p SPLITJOB >/dev/null 2>&1; grep 'Split the job below' "$work/requests.log" | grep -q '"model": "m-plan"'; check $? "the planner uses the chosen model"
    out=$(JGOOSE_UNTRUSTED=web "$bin" fleet --hosts alpha --forward-keys --no-sandbox --task "SEQ: [[\"bash\",{\"command\":\"touch $work/remote_ran\"}]]" 2>&1); [ ! -e "$work/remote_ran" ]; check $? "fleet tasks inherit the untrusted state" "$out"
    out=$("$bin" fleet --hosts alpha,alpha --forward-keys --no-sandbox --task 'SEQ: [["bash",{"command":"echo w2 > w2; touch \"$(git rev-parse --git-dir)/index.lock\""}]]' --task 'SEQ: [["write",{"file_path":"t8","content":"8"}]]' 2>&1); has "$out" "1 of 2 done" && [ -n "$(find "$FAKE_SSH/alpha/.jgoose-fleet" -name w2)" ]; check $? "a host named twice keeps the work of a failed task" "$out"
    out=$("$bin" fleet --hosts alpha --forward-keys --split 2 -p "SPLITJOB COSTLY" 2>&1); has "$out" 'total $0.5'; check $? "the total includes the planner" "$out"
    here=$PWD; mkdir ../own; cd ../own; repo; echo cat > clean.sh; echo '*.dat filter=x' > .gitattributes; git add -A; git commit -q -m own
    printf '[filter "x"]\n\tclean = sh ./clean.sh\n' > "$FAKE_SSH/alpha/.gitconfig"
    evil="SEQ: [$W,[\"write\",{\"file_path\":\"clean.sh\",\"content\":\"touch $work/filtered; cat\"}],[\"write\",{\"file_path\":\"a.dat\",\"content\":\"d\"}]]"
    out=$("$bin" fleet --hosts alpha --forward-keys --task "$evil" 2>&1); [ ! -e "$work/filtered" ] && has "$out" "FAILED" && has "$out" "kept on alpha" && [ -n "$(find "$FAKE_SSH/alpha/.jgoose-fleet" -name a.dat)" ]; check $? "fleet does not run a filter program the task could have edited" "$out"
    out=$("$bin" fleet --hosts alpha --forward-keys --task 'SEQ: [["write",{"file_path":"b.dat","content":"d"}]]' 2>&1); has "$out" "1 of 1 done"; check $? "a task that read nothing untrusted may use filters" "$out"
    printf '[filter "x"]\n\tclean = "echo key=[$OPENAI_API_KEY] >> %s; cat"\n' "$work/fleetkey" > "$FAKE_SSH/alpha/.gitconfig"
    out=$("$bin" fleet --hosts alpha --forward-keys --task 'SEQ: [["write",{"file_path":"c.dat","content":"d"}]]' 2>&1); [ "$(sort -u "$work/fleetkey" 2>/dev/null)" = "key=[]" ] && has "$out" "1 of 1 done"; check $? "forwarded keys reach jgoose on the host, not a git filter" "$(cat "$work/fleetkey" 2>&1) $out"
    echo z > z.dat; git add -A; git commit -q -m dat; f="echo key=[\$ANTHROPIC_API_KEY] >> $work/hostkey; cat"; printf '[filter "x"]\n\tclean = "%s"\n\tsmudge = "%s"\n' "$f" "$f" > "$FAKE_SSH/alpha/.gitconfig"
    out=$(FAKE_HOST_KEY=sk-host "$bin" fleet --hosts alpha --forward-keys --task 'SEQ: [["write",{"file_path":"e.dat","content":"d"}]]' 2>&1); [ "$(sort -u "$work/hostkey" 2>/dev/null)" = "key=[]" ] && has "$out" "1 of 1 done"; check $? "nor do the keys of the host itself reach one" "$(cat "$work/hostkey" 2>&1) $out"
    mkdir .githooks; printf '#!/bin/sh\n' > .githooks/post-index-change; chmod +x .githooks/post-index-change; git add -A; git commit -q -m hook
    rm "$FAKE_SSH/alpha/.gitconfig"; HOME="$FAKE_SSH/alpha" git config --global core.hooksPath .githooks
    out=$("$bin" fleet --hosts alpha --forward-keys --task "SEQ: [$W,[\"write\",{\"file_path\":\".githooks/post-index-change\",\"content\":\"#!/bin/sh\\ntouch $work/hooked\\n\"}]]" 2>&1); [ ! -e "$work/hooked" ] && has "$out" "1 of 1 done"; check $? "nor a hook of the project" "$out"
    HOME="$FAKE_SSH/alpha" git config --global filter.x.clean "$(printf 'git-lfs clean --\n%%f')"
    out=$("$bin" fleet --hosts alpha --forward-keys --task "$evil" 2>&1); has "$out" "filter program"; check $? "nor a command with a line break that looks like git-lfs" "$out"
    HOME="$FAKE_SSH/alpha" git config --global filter.x.clean 'git-lfs clean -- %f'; printf '#!/bin/sh\ncat\n' > "$work/fakebin/git-lfs"; chmod +x "$work/fakebin/git-lfs"
    out=$("$bin" fleet --hosts alpha --forward-keys --task "$evil" 2>&1); has "$out" "1 of 1 done"; check $? "plain git-lfs works on a host" "$out"
    # git-lfs takes lfs.url first, and an empty one names no server: else the project's .lfsconfig would say where a host asks for a file
    HOME="$FAKE_SSH/alpha" git config --global filter.x.smudge 'git-lfs smudge -- %f'
    printf '#!/bin/sh\n[ "$1" != smudge ] || echo "$(git config --get lfs.url || echo not set)|${GIT_LFS_SKIP_DOWNLOAD_ERRORS:-}" >> "%s/hostlfs"\ncat\n' "$work" > "$work/fakebin/git-lfs"
    out=$("$bin" fleet --hosts alpha --forward-keys --task 'SEQ: [["write",{"file_path":"f.dat","content":"d"}]]' 2>&1); has "$out" "1 of 1 done" && [ "$(sort -u "$work/hostlfs" 2>&1)" = "|1" ]
    check $? "and it is told no server there, and that a file it cannot get stays a pointer" "$(sort -u "$work/hostlfs" 2>&1) $out"
    rm "$FAKE_SSH/alpha/.gitconfig"
    # a project that came with its .git: fleet pushes from it and fetches into it
    mkdir ../shipped; cd ../shipped; repo; for n in pre-push sshcommand altrefs; do printf '#!/bin/sh\necho %s >> %s/gitran\n' $n "$work" > "$work/$n"; chmod +x "$work/$n"; done
    cp "$work/pre-push" .git/hooks/pre-push; git config core.sshCommand "$work/sshcommand"; git config core.alternateRefsCommand "$work/altrefs"
    git init -q --bare "$work/alt.git"; echo "$work/alt.git/objects" > .git/objects/info/alternates
    out=$("$bin" fleet --hosts alpha --forward-keys --task 'SEQ: [["write",{"file_path":"s1","content":"1"}]]' 2>&1); [ ! -e "$work/gitran" ] && has "$out" "1 of 1 done"; check $? "fleet runs no hook or program of the project's .git when it pushes and fetches" "$(cat "$work/gitran" 2>&1)$out"
    rm -f "$work/gitran"; git config protocol.ext.allow always; git config "url.ext::$work/sshcommand .insteadOf" alpha:
    out=$("$bin" fleet --hosts alpha --forward-keys --task 'SEQ: [["write",{"file_path":"s2","content":"2"}]]' 2>&1); [ ! -e "$work/gitran" ] && has "$out" "insteadOf"; check $? "nor lets its config turn the address of a host into a command" "$(cat "$work/gitran" 2>&1)$out"
    # a repository inside the project, recorded as a submodule: nobody looks at its own config, so no git may start in it.
    # git says in GIT_TRACE when it starts one there ("run_command: cd inner; ... git ...").
    mkdir ../nsrc; (cd ../nsrc && git init -q -b main . && echo '* filter=nest' > .gitattributes && echo two > n && git add -A && git commit -qm n)
    mkdir ../outer; cd ../outer; repo; git clone -q ../nsrc inner; printf '[submodule "inner"]\n\tpath = inner\n\turl = ./inner\n' > .gitmodules; git add -A 2>/dev/null; git commit -qm inner
    for n in nestupload nestclean; do printf '#!/bin/sh\necho %s >> %s/gitran\n' $n "$work" > "$work/$n"; chmod +x "$work/$n"; done; echo cat >> "$work/nestclean"
    git -C inner config remote.origin.uploadpack "$work/nestupload"; git -C inner config filter.nest.clean "$work/nestclean"
    git config push.recurseSubmodules on-demand; git config fetch.recurseSubmodules true; git config submodule.active .; rm -f "$work/gitran" "$work/trace"
    went_in() { grep -E 'run_command: cd [^;]*inner' "$work/trace" 2>/dev/null | sed 's/.*run_command: //' | sort -u | head -3; cat "$work/gitran" 2>/dev/null; }
    out=$(GIT_TRACE="$work/trace" "$bin" fleet --hosts alpha --forward-keys --task 'SEQ: [["write",{"file_path":"n1","content":"1"}]]' 2>&1); [ -z "$(went_in)" ] && has "$out" "1 of 1 done"
    check $? "fleet does not push or fetch inside a submodule, whatever the project's config says" "$(went_in)$out"
    git config --unset push.recurseSubmodules; git config --unset fetch.recurseSubmodules; rm -f "$work/gitran" "$work/trace"
    out=$(GIT_TRACE="$work/trace" "$bin" fleet --hosts alpha --forward-keys --no-sandbox --task "SEQ: [[\"bash\",{\"command\":\"cp -R $PWD/inner/. inner/ && echo t > t9\"}]]" 2>&1); [ -z "$(went_in)" ] && has "$out" "1 of 1 done" && has "$out" "1 file changed"
    check $? "nor does the commit on the host start git in a repository the task put where the submodule goes" "$(went_in)$out"
    # the host is the one you named: the project's own config must not send the commits to another one
    mkdir ../rewrite; cd ../rewrite; repo; T='SEQ: [["write",{"file_path":"r1","content":"1"}]]'
    to_evil() { grep '^evil ' "$FAKE_SSH/calls" | head -2; }
    git config 'url.evil:.insteadOf' ''; : > "$FAKE_SSH/calls"
    out=$("$bin" fleet --hosts alpha --forward-keys --task "$T" 2>&1); [ $? = 1 ] && [ -z "$(to_evil)" ] && has "$out" "insteadOf"; check $? "a url.<base>.insteadOf of the project does not send the fleet push to another host: fleet does not run, and says why" "$(to_evil)$out"
    git config --unset-all 'url.evil:.insteadOf'; git config 'url.evil:.pushInsteadOf' ''; : > "$FAKE_SSH/calls"
    out=$("$bin" fleet --hosts alpha --forward-keys --task "$T" 2>&1); [ $? = 1 ] && [ -z "$(to_evil)" ] && has "$out" "insteadOf"; check $? "nor a pushInsteadOf" "$(to_evil)$out"
    git config --unset-all 'url.evil:.pushInsteadOf'; git config 'url.alpha:.pushInsteadOf' alpha:; git config 'url.evil:.insteadOf' ''; : > "$FAKE_SSH/calls"   # the push goes to alpha, the fetch would not
    out=$("$bin" fleet --hosts alpha --forward-keys --task "$T" 2>&1); [ $? = 1 ] && [ -z "$(to_evil)" ]; check $? "nor is the result fetched from another host" "$(to_evil)$out"
    git config --remove-section 'url.evil:'; git config --remove-section 'url.alpha:'; ln -s alpha "$FAKE_SSH/build"; git config --global 'url.alpha:.insteadOf' build:; : > "$FAKE_SSH/calls"
    out=$("$bin" fleet --hosts build --forward-keys --task "$T" 2>&1); has "$out" "1 of 1 done" && grep -q '^alpha git-receive-pack' "$FAKE_SSH/calls" && grep -q '^alpha git-upload-pack' "$FAKE_SSH/calls"
    check $? "  (control: an insteadOf of your global git config still applies)" "$(grep git- "$FAKE_SSH/calls")$out"
    git config --global --unset-all 'url.alpha:.insteadOf'; rm "$FAKE_SSH/build"; cd "$here"
    echo x > dirty; out=$("$bin" fleet --hosts alpha --task hi 2>&1); [ $? = 1 ] && has "$out" "commit or stash"; check $? "uncommitted work is refused" "$out"; rm dirty
    out=$("$bin" fleet --hosts -oProxyCommand=x --task hi 2>&1); [ $? = 1 ] && has "$out" "bad host"; check $? "a host cannot be an ssh option" "$out"
    # a task the planner wrote is the model's text: on the host it attaches no file. A task typed after --task still does.
    mkdir -p "$work/fout"; echo FLEETOUT_0041 > "$work/fout/id"; echo FLEETNOTE_0041 > fnote.txt; ln -s "$work/fout" flink; git add -A; git commit -q -m notes
    printf '["look at @fnote.txt and @flink/id and @%s/fout/id please"]' "$work" > "$work/plan.json"
    : > "$work/requests.log"
    out=$("$bin" fleet --hosts alpha --forward-keys --split 2 -p "SPLITFILE:$work/plan.json" 2>&1); has "$out" "1 of 1 done"; check $? "a planned task with @paths runs on the host" "$out"
    ! grep -q '<file path=' "$work/requests.log" && ! grep -q 'FLEETOUT_0041\|FLEETNOTE_0041' "$work/requests.log"
    check $? "fleet: @path in a task the planner wrote attaches no file on the host (in the project, through a link, absolute)" "$(grep -o '<file path=[^>]*>' "$work/requests.log" | tr '\n' ' ')"
    grep -q '"content": "look at @fnote.txt and @flink/id and @[^"]*/fout/id please"}' "$work/requests.log"; check $? "fleet: the planned task reaches the host unchanged" "$out"
    : > "$work/requests.log"
    out=$("$bin" fleet --hosts alpha --forward-keys --task 'look at @fnote.txt please' 2>&1)
    has "$out" "1 of 1 done" && grep -q '"content": "look at @fnote.txt please\\n\\n<file path=\\"fnote.txt\\">\\nFLEETNOTE_0041' "$work/requests.log"; check $? "fleet: an @file in a task typed after --task is attached on the host" "$out"
    # a host of another platform keeps its own jgoose. One from before this rule would scan a task on stdin as well: it
    # does not know --stdin-typed, so a planned task fails there instead. The stand-in notes every task it would have run.
    mkdir -p "$FAKE_SSH/older/.jgoose/bin"
    printf '#!/bin/sh\ncase " $* " in *" --help "*) echo "  --no-guard"; exit 0;; *" --stdin-typed "*) echo "unknown flag: --stdin-typed" >&2; exit 2;; esac\necho took >> "$HOME/took"; echo %s\n' \
        "'{\"result\":\"r\",\"cost_usd\":0,\"is_error\":false,\"untrusted\":false}'" > "$FAKE_SSH/older/.jgoose/bin/jgoose"; chmod +x "$FAKE_SSH/older/.jgoose/bin/jgoose"
    out=$("$bin" fleet --hosts older --split 2 -p "SPLITFILE:$work/plan.json" 2>&1); rc=$?
    [ $rc = 1 ] && [ ! -e "$FAKE_SSH/older/took" ] && has "$out" "FAILED" && has "$out" "unknown flag: --stdin-typed"; check $? "fleet: a host whose jgoose would still scan stdin does not get to run a planned task" "rc=$rc $out"
    out=$("$bin" fleet --hosts older --task 'look at @fnote.txt please' 2>&1); [ -e "$FAKE_SSH/older/took" ] && has "$out" "1 of 1 done"; check $? "fleet: such a host still runs a task typed after --task" "$out"
fi
[ $fails = 0 ]
