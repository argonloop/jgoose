#!/usr/bin/env bash
# End-to-end /try -> /compare -> /compare keep, /compare drop, and /branch, in a temp git repo against the fake provider.
set -u
root=$(pwd)
bin="$root/jgoose"
[ -x "$bin" ] || { echo "FAIL jgoose binary missing"; exit 1; }
work=$(mktemp -d)
port=$((20000 + RANDOM % 20000))
python3 "$root/tests/fixtures/fake_provider.py" "$port" "$work/requests.log" &
srv=$!
trap 'kill $srv 2>/dev/null; rm -rf "$work"' EXIT
for _ in $(seq 50); do (echo > /dev/tcp/127.0.0.1/$port) 2>/dev/null && break; sleep 0.1; done
fails=0
check() { if [ "$1" = 0 ]; then echo "ok   $2"; else echo "FAIL $2"; [ $# -gt 2 ] && echo "  got: $3"; fails=$((fails+1)); fi; }
has() { case "$1" in *"$2"*) return 0;; *) return 1;; esac; }
export JGOOSE_HOME="$work/home" JGOOSE_PROVIDER=openai OPENAI_API_KEY=sk-test JGOOSE_BASE_URL="http://127.0.0.1:$port/v1" JGOOSE_MODEL=fake-model
export GIT_AUTHOR_NAME=t GIT_AUTHOR_EMAIL=t@t GIT_COMMITTER_NAME=t GIT_COMMITTER_EMAIL=t@t
unset ANTHROPIC_API_KEY OPENROUTER_API_KEY
mkdir -p "$work/repo" "$JGOOSE_HOME"; cd "$work/repo"
git init -q -b main . && echo base > README && git add README && git commit -q -m base

echo x > dirty.txt
out=$(printf '/try WRITE a | WRITE b\n/quit\n' | "$bin" --plain --yes 2>&1)
has "$out" "clean worktree"; check $? "/try refuses a dirty repo" "$out"
[ -z "$(ls .jgoose-try 2>/dev/null)" ]; check $? "no worktrees when dirty"
rm dirty.txt

out=$(printf 'the goal\n/try WRITE first way | WRITE second way\n/compare\n/compare 2\n/compare keep 1\n/quit\n' | "$bin" --plain --yes 2>&1)
has "$out" "running 2 approaches"; check $? "/try starts 2 approaches" "$out"
has "$out" "[1] WRITE first way"; check $? "summary lists approach 1" "$out"
has "$out" "status: done"; check $? "children finished" "$out"
has "$out" "1 file changed"; check $? "diff stat shown" "$out"
has "$out" "+hello from tool"; check $? "/compare 2 shows the diff" "$out"
has "$out" "kept approach 1"; check $? "keep merges" "$out"
[ "$(cat out.txt 2>/dev/null)" = "hello from tool" ]; check $? "merged file present in main worktree"
[ -z "$(git status --porcelain)" ]; check $? "main worktree clean after keep" "$(git status --porcelain)"
[ -z "$(git branch --list 'jgoose-try/*')" ]; check $? "try branches removed" "$(git branch)"
[ ! -e .jgoose-try ]; check $? "try dir removed"
[ "$(git worktree list | wc -l | tr -d ' ')" = 1 ]; check $? "try worktrees removed" "$(git worktree list)"
grep -q 'Implement this approach: WRITE first way' "$work/requests.log" && grep -q 'Goal: the goal' "$work/requests.log"; check $? "child got approach + goal"

out=$(printf '/try WRITE a | plain b\n/compare drop\n/compare\n/quit\n' | "$bin" --plain --yes 2>&1)
has "$out" "dropped 2 approaches"; check $? "/compare drop" "$out"
has "$out" "no pending /try"; check $? "nothing pending after drop" "$out"
[ -z "$(git branch --list 'jgoose-try/*')" ]; check $? "drop leaves no branches"

out=$(printf 'first\nsecond\n/branch 1\n/branch list\n/quit\n' | "$bin" --plain 2>&1)
has "$out" "branched at message 1"; check $? "/branch 1" "$out"
has "$out" "return with: /resume"; check $? "/branch prints how to return" "$out"
has "$out" "(forked at message 1)"; check $? "/branch list shows tree" "$out"

[ $fails = 0 ]
