#!/usr/bin/env bash
# e2e for the scripting surface: piped stdin context, `jgoose watch`, `jgoose hook`, `jgoose ssh` (offline parts).
# Real ./jgoose against tests/fixtures/fake_provider.py. Run from repo root after `goose build jgoose.goose`.
set -u
. "$(dirname "$0")/fixtures/clean_env.sh"
root=$(pwd -P)   # jgoose writes its resolved path into the hook
bin="$root/jgoose"
[ -x "$bin" ] || { echo "FAIL jgoose binary missing (goose build jgoose.goose)"; exit 1; }
work=$(mktemp -d)
source "$root/tests/fixtures/start_fake_provider.sh"
wpid=""
trap 'stop_fake_provider; if [ -n "$wpid" ]; then kill "$wpid" 2>/dev/null; fi; rm -rf "$work"' EXIT
start_fake_provider "$work/requests.log" || exit 1

fails=0
check() { if [ "$1" = 0 ]; then echo "ok   $2"; else echo "FAIL $2"; [ $# -gt 2 ] && echo "  got: $3"; fails=$((fails+1)); fi; }
has() { case "$1" in *"$2"*) return 0;; *) return 1;; esac; }

export JGOOSE_HOME="$work/home" JGOOSE_PROVIDER=openai OPENAI_API_KEY=sk-test JGOOSE_BASE_URL="http://127.0.0.1:$port/v1" JGOOSE_MODEL=fake-model
unset ANTHROPIC_API_KEY OPENROUTER_API_KEY
mkdir -p "$work/proj" "$JGOOSE_HOME"
cd "$work/proj"

# ---- pipes ----
out=$(printf 'diff --git a/x b/x\n+PIPED_MARKER_42\n' | "$bin" -p review --json 2>/dev/null); rc=$?
check $rc "piped -p --json exits 0" "$out"
grep -q 'PIPED_MARKER_42' "$work/requests.log"; check $? "piped stdin reaches the request"
grep -q '<stdin>' "$work/requests.log"; check $? "piped stdin is wrapped as context"
has "$out" '"result":"pong: review'; check $? "task text comes first" "$out"
out=$(echo "only stdin" | "$bin" -p - 2>/dev/null); [ "$out" = "pong: only stdin" ]; check $? "-p - unchanged" "$out"
out=$("$bin" -p "no pipe" </dev/null 2>/dev/null); [ "$out" = "pong: no pipe" ]; check $? "-p with empty stdin adds nothing" "$out"
head -c 250000 /dev/zero | tr '\0' 'a' > big.txt
out=$("$bin" -p big < big.txt 2>&1 >/dev/null); has "$out" "truncated"; check $? "stdin over 200 KB is truncated with a warning" "$out"
grep -q 'truncated to the first 200 KB' "$work/requests.log"; check $? "truncation note sent to the model"
# piped text is data: an @path in it attaches nothing, only the typed task is scanned for @file
mkdir -p "$work/outside"; echo "OUTSIDE_KEY_0014" > "$work/outside/id"; ln -s "$work/outside" link; echo "INPROJ_0014" > notes.txt
: > "$work/requests.log"
out=$(printf 'note: see @link/id and @notes.txt\nalso @%s\n' "$work/outside/id" | "$bin" -p "review this" --json 2>/dev/null)
! grep -q '<file path=' "$work/requests.log"; check $? "@path in piped stdin attaches no file" "$out"
! grep -q 'OUTSIDE_KEY_0014' "$work/requests.log"; check $? "a file behind a link out of the project is not read from piped text"
grep -q '<stdin>\\nnote: see @link/id and @notes.txt\\nalso @' "$work/requests.log"; check $? "the piped text arrives unchanged in the <stdin> block" "$out"
: > "$work/requests.log"
out=$(echo "piped @link/id" | "$bin" -p "look at @notes.txt" --json 2>/dev/null)
[ "$(grep -o '<file path=' "$work/requests.log" | wc -l | tr -d ' ')" = 1 ] && grep -q '<file path=\\"notes.txt\\">\\nINPROJ_0014' "$work/requests.log"; check $? "@file typed after -p still attaches" "$out"
grep -q '<stdin>\\npiped @link/id' "$work/requests.log"; check $? "next to the piped <stdin> block" "$out"

# ---- watch ----
mkdir -p w; echo one > w/a.txt
"$bin" watch 'w/*.txt' -p "file changed" --debounce 50 > watch.out 2>&1 &
wpid=$!
sleep 1.2
echo two > w/a.txt
for _ in $(seq 60); do grep -q 'run 1 exit' watch.out && break; sleep 0.1; done
sleep 1
kill $wpid 2>/dev/null; wait $wpid 2>/dev/null; wpid=""
w=$(cat watch.out)
has "$w" "run 1: w/a.txt changed"; check $? "watch prints a run header" "$w"
has "$w" "pong: file changed"; check $? "watch runs the task headlessly" "$w"
grep 'file changed' "$work/requests.log" | grep -q '"auth": "Bearer sk-test"'; check $? "the jgoose that watch starts gets the provider API key" "$(grep 'file changed' "$work/requests.log" | cut -c1-200)"
[ "$(grep -c ' changed ──' watch.out)" = 1 ]; check $? "one change gives exactly one run" "$w"
"$bin" watch 'w/*.txt' >/dev/null 2>&1; [ $? = 2 ]; check $? "watch without -p exits 2"

# ---- hook ----
git init -q repo && cd repo
git config user.email t@t; git config user.name t
git config core.hooksPath .git/hooks   # a global core.hooksPath of the user must not move the hook
"$bin" hook install pre-commit >/dev/null; check $? "hook install exits 0"
grep -q 'jgoose-hook' .git/hooks/pre-commit && [ -x .git/hooks/pre-commit ]; check $? "hook written and executable"
echo ok > f.txt; git add f.txt
git commit -qm one >/dev/null 2>&1; check $? "commit allowed when the reply does not start with BLOCK"
"$bin" hook install pre-commit --task "SAYBLOCK please" >/dev/null; check $? "reinstall over own hook works without --force"
echo two > f.txt; git add f.txt
err=$(git commit -qm two 2>&1); rc=$?
[ $rc != 0 ]; check $? "commit blocked when the reply starts with BLOCK" "$err"
grep -q '+two' "$work/requests.log"; check $? "hook sends the staged diff"
# the review said BLOCK and then ended with an error (cut off, over budget): the verdict counts
printf '#!/bin/sh\necho "BLOCK: half a review"\nexit 1\n' > "$work/halfbin"; chmod +x "$work/halfbin"
sed "s|'$bin'|'$work/halfbin'|" .git/hooks/pre-commit > "$work/hook" && cp "$work/hook" .git/hooks/pre-commit
grep -q halfbin .git/hooks/pre-commit && ! git commit -qm two >/dev/null 2>&1; check $? "BLOCK stops the commit even when the review ended with an error"
printf '#!/bin/sh\nexit 1\n' > "$work/halfbin"; git commit -qm two >/dev/null 2>&1; check $? "a review that failed without a verdict allows the commit"
"$bin" hook uninstall pre-commit >/dev/null; [ ! -e .git/hooks/pre-commit ]; check $? "hook uninstall removes it"
printf '#!/bin/sh\nexit 0\n' > .git/hooks/pre-commit
"$bin" hook install pre-commit >/dev/null 2>&1; [ $? = 1 ]; check $? "refuses to overwrite a foreign hook"
"$bin" hook uninstall pre-commit >/dev/null 2>&1; [ $? = 1 ] && [ -e .git/hooks/pre-commit ]; check $? "refuses to remove a foreign hook"
"$bin" hook install pre-commit --force >/dev/null 2>&1 && grep -q 'jgoose-hook' .git/hooks/pre-commit; check $? "--force overwrites a foreign hook"
cd ..

# ---- ssh ----
"$bin" ssh >/dev/null 2>&1; [ $? = 2 ]; check $? "ssh without host exits 2"
out=$("$bin" ssh nonexistent.invalid 2>&1); [ $? = 1 ]; check $? "ssh to an unreachable host fails cleanly" "$out"
if ssh -o BatchMode=yes -o ConnectTimeout=3 localhost true 2>/dev/null; then
    out=$("$bin" ssh localhost --version 2>&1); has "$out" "jgoose "; check $? "ssh localhost runs the copied binary" "$out"
else
    echo "skip ssh localhost (no non-interactive ssh)"
fi

if [ $fails = 0 ]; then echo "ALL PASS"; else echo "$fails FAILED"; exit 1; fi
