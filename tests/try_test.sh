#!/usr/bin/env bash
# End-to-end /try -> /compare -> /compare keep, /compare drop, and /branch, in a temp git repo against the fake provider.
set -u
. "$(dirname "$0")/fixtures/clean_env.sh"
root=$(pwd)
bin="$root/jgoose"
[ -x "$bin" ] || { echo "FAIL jgoose binary missing"; exit 1; }
work=$(mktemp -d)
source "$root/tests/fixtures/start_fake_provider.sh"
trap 'stop_fake_provider; rm -rf "$work"' EXIT
start_fake_provider "$work/requests.log" || exit 1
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

# an @file in an approach is what the user typed: the jgoose that runs the approach attaches it, images too. The goal is
# the last message as it was sent, with the content of its files: it is not scanned again.
mkdir -p "$work/outside"; echo OUTSIDE_0031 > "$work/outside/id"
echo TRYNOTE_0031 > trynote.txt; printf 'PNGDATA_0031' > shot.png; printf 'more in @%s here\n' "$work/outside/id" > bait.txt
git add -A && git commit -q -m files
: > "$work/requests.log"
out=$(printf 'the goal @bait.txt\n/try WRITE per @trynote.txt and @shot.png | WRITE second way\n/compare drop\n/quit\n' | "$bin" --plain --yes 2>&1)
has "$out" "dropped 2 approaches" && grep -q 'Implement this approach: WRITE per @trynote.txt and @shot.png\\n\\nGoal: the goal @bait.txt.*<file path=\\"trynote.txt\\">\\nTRYNOTE_0031' "$work/requests.log"
check $? "/try: an @file in an approach is attached for its run" "$out"
grep -q "data:image/png;base64,$(printf 'PNGDATA_0031' | base64)" "$work/requests.log"; check $? "/try: an @image in an approach is attached for its run"
grep -q 'Goal: the goal @bait.txt\\n\\n<file path=\\"bait.txt\\">' "$work/requests.log" && ! grep -q OUTSIDE_0031 "$work/requests.log"; check $? "/try: an @path inside the goal's file content attaches nothing"

[ $fails = 0 ]
