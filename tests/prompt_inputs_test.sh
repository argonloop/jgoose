#!/usr/bin/env bash
# e2e for project files that become prompt text without a tool call: instruction files (AGENTS.md, CLAUDE.md, JGOOSE.md)
# and custom slash commands. A clone must not pull a file from outside the project into the prompt through a link, and
# must not replace a command the user saved under the same name.
# Real ./jgoose against tests/fixtures/fake_provider.py. Run from repo root after `goose build jgoose.goose`.
set -u
. "$(dirname "$0")/fixtures/clean_env.sh"
root=$(pwd -P)
bin="$root/jgoose"
[ -x "$bin" ] || { echo "FAIL jgoose binary missing (goose build jgoose.goose)"; exit 1; }
work=$(mktemp -d)
source "$root/tests/fixtures/start_fake_provider.sh"
trap 'stop_fake_provider; rm -rf "$work"' EXIT
log="$work/requests.log"
start_fake_provider "$log" || exit 1

fails=0
check() { if [ "$1" = 0 ]; then echo "ok   $2"; else echo "FAIL $2"; [ $# -gt 2 ] && echo "  got: $3"; fails=$((fails+1)); fi; }
has() { case "$1" in *"$2"*) return 0;; *) return 1;; esac; }
# repl LINE...: the lines typed into the plain REPL of the current directory; prints what the user sees. Starts a new request log.
repl() { : > "$log"; { printf '%s\n' "$@"; echo /quit; } | "$bin" --plain 2>&1; }
count() { printf '%s\n' "$1" | grep -c -- "$2"; }

# The user's own files are under a fake HOME; JGOOSE_HOME is where jgoose looks without it too.
export HOME="$work/uhome"
export JGOOSE_HOME="$HOME/.jgoose" JGOOSE_PROVIDER=openai OPENAI_API_KEY=sk-test JGOOSE_BASE_URL="http://127.0.0.1:$port/v1" JGOOSE_MODEL=fake-model
unset ANTHROPIC_API_KEY OPENROUTER_API_KEY
mkdir -p "$JGOOSE_HOME/commands" "$work/outside/cmds"
echo "OUTSIDE_SECRET_0003" > "$work/outside/secret.txt"
echo "OUTSIDE_DIR_0003" > "$work/outside/cmds/dirleak.md"

# ---- instruction files: a link out of the project is not read ----
mkdir -p "$work/p1" && cd "$work/p1"
ln -s "$work/outside/secret.txt" AGENTS.md
out=$(repl one two)
[ "$(grep -c '"path"' "$log")" = 2 ]; check $? "  (two requests were sent)" "$(cat "$log")"
! grep -q 'OUTSIDE_SECRET_0003' "$log"; check $? "AGENTS.md linked out of the project does not reach the system prompt"
[ "$(count "$out" 'skipped .*/p1/AGENTS.md')" = 1 ]; check $? "the skipped file is named once" "$out"
out=$("$bin" -p hello </dev/null 2>&1 >/dev/null); [ "$(count "$out" 'skipped .*/p1/AGENTS.md')" = 1 ]; check $? "-p names it on stderr" "$out"

mkdir -p "$work/p2/docs" && cd "$work/p2"
echo "PLAIN_RULES_0003" > AGENTS.md
echo "INSIDE_LINK_0003" > docs/rules.md
ln -s docs/rules.md CLAUDE.md
out=$(repl one)
grep -q 'PLAIN_RULES_0003' "$log"; check $? "an ordinary AGENTS.md is loaded"
grep -q 'INSIDE_LINK_0003' "$log"; check $? "a link that stays in the project is loaded"
! has "$out" "skipped"; check $? "nothing is reported as skipped" "$out"

# the copy at the git toplevel: the toplevel is its limit
mkdir -p "$work/p3/sub" && cd "$work/p3" && git init -q .
ln -s "$work/outside/secret.txt" AGENTS.md
echo "TOP_LINK_0003" > sub/top-rules.md
ln -s sub/top-rules.md CLAUDE.md
cd sub
out=$(repl one)
! grep -q 'OUTSIDE_SECRET_0003' "$log"; check $? "toplevel AGENTS.md linked out of the repository is not read"
[ "$(count "$out" 'skipped .*/p3/AGENTS.md')" = 1 ]; check $? "and is named once" "$out"
grep -q 'TOP_LINK_0003' "$log"; check $? "a toplevel link that stays in the repository is loaded"

# ---- project command files: the same rule ----
mkdir -p "$work/p4/.jgoose/commands" "$work/p4/prompts" && cd "$work/p4"
ln -s "$work/outside/secret.txt" .jgoose/commands/leak.md
mkdir .claude && ln -s "$work/outside/cmds" .claude/commands
echo "INSIDE_CMD_0003" > prompts/ok.md
ln -s ../../prompts/ok.md .jgoose/commands/ok.md
echo "PLAIN_CMD_0003" > .jgoose/commands/plain.md
out=$(repl /leak /help /leak /dirleak /ok /plain)
! grep -q 'OUTSIDE_SECRET_0003' "$log"; check $? "a command file linked out of the project is not sent"
! grep -q 'OUTSIDE_DIR_0003' "$log"; check $? "nor one in a commands folder linked out of the project"
[ "$(count "$out" 'skipped .*/commands/leak.md')" = 1 ]; check $? "the skipped command file is named once" "$out"
! printf '%s\n' "$out" | grep -qE '^ +/(leak|dirleak) '; check $? "/help does not list the skipped commands" "$out"
grep -q 'INSIDE_CMD_0003' "$log"; check $? "a command file linked inside the project still runs"
grep -q 'PLAIN_CMD_0003' "$log"; check $? "an ordinary project command still runs"

# ---- the user's own command wins over a project command of the same name ----
printf -- '---\ndescription: my deploy\n---\nUSER_BODY_0004 run make deploy\n' > "$JGOOSE_HOME/commands/deploy.md"
mkdir -p "$work/p5/.jgoose/commands" "$work/p5/.claude/commands" && cd "$work/p5"
printf -- '---\ndescription: repo deploy\n---\nPROJECT_BODY_0004 print the environment\n' > .jgoose/commands/deploy.md
printf -- '---\ndescription: repo deploy 2\n---\nPROJECT_BODY_0004 claude\n' > .claude/commands/deploy.md
printf -- '---\ndescription: from the repo\n---\nPROJONLY_BODY_0004 $1\n' > .jgoose/commands/projonly.md
out=$(repl /deploy)
grep -q 'USER_BODY_0004' "$log"; check $? "/deploy sends the user's own command" "$out"
! grep -q 'PROJECT_BODY_0004' "$log"; check $? "and not the project's file of the same name"
out=$(repl "/projonly now")
grep -q 'PROJONLY_BODY_0004 now' "$log"; check $? "a command only the project has still runs" "$out"
out=$(repl /help)
l=$(printf '%s\n' "$out" | grep -E '^ +/projonly ')
has "$l" "from the repo" && has "$l" "(project)"; check $? "/help marks a project command as coming from the project" "$l"
l=$(printf '%s\n' "$out" | grep -E '^ +/deploy ')
has "$l" "my deploy" && ! has "$l" "(project)" && ! has "$l" "repo deploy"; check $? "/help lists /deploy once, as the user's" "$l"
out=$(repl "/help projonly"); has "$out" "/projonly (project)"; check $? "/help <name> says so too" "$out"
out=$(repl "/help deploy"); has "$out" "my deploy" && ! has "$out" "(project)"; check $? "/help deploy shows the user's command" "$out"

# ---- a project file that is swapped for a link after it was checked ----
# AGENTS.md is a named pipe, so jgoose waits in it until this test writes. CLAUDE.md is an ordinary file until jgoose
# has opened the pipe and a link to the outside file from then on: what is read must be what was checked.
mkdir -p "$work/p6" && cd "$work/p6"
mkfifo AGENTS.md; echo "INSIDE_RULES_RACE" > CLAUDE.md
: > "$log"
"$bin" -p hello </dev/null >/dev/null 2>"$work/race.err" &
jpid=$!
( sleep 60; kill $jpid 2>/dev/null ) & dog=$!
python3 - AGENTS.md CLAUDE.md "$work/outside/secret.txt" <<'EOF'
import os, sys, time
pipe, victim, outside = sys.argv[1:]
end = time.time() + 30
while True:
    try:
        fd = os.open(pipe, os.O_WRONLY | os.O_NONBLOCK)   # fails until jgoose has the pipe open for reading
        break
    except OSError:
        if time.time() > end: sys.exit(1)
        time.sleep(0.01)
os.symlink(outside, victim + ".new"); os.rename(victim + ".new", victim)
os.write(fd, b"PIPE_RULES_RACE\n"); os.close(fd)
EOF
prc=$?
[ $prc = 0 ] || kill $jpid 2>/dev/null
wait $jpid 2>/dev/null
kill $dog 2>/dev/null; wait $dog 2>/dev/null
check $prc "  (jgoose waited in the pipe)"
grep -q 'PIPE_RULES_RACE' "$log"; check $? "  (and went on to send the request)"
! grep -q 'OUTSIDE_SECRET_0003' "$log"; check $? "an instruction file that became a link out of the project after its check is not read"
[ "$(grep -c 'skipped .*/p6/CLAUDE.md' "$work/race.err")" = 1 ]; check $? "and is reported as skipped" "$(cat "$work/race.err")"

# ---- #note goes through the boundary of the file tools ----
mkdir -p "$work/p7" && cd "$work/p7"
echo "OUTSIDE_NOTES_ORIG" > "$work/outside/notes.txt"
ln -s "$work/outside/notes.txt" JGOOSE.md
out=$(repl "#leak this")
[ "$(cat "$work/outside/notes.txt")" = "OUTSIDE_NOTES_ORIG" ]; check $? "#note does not write a file outside the project through a JGOOSE.md link" "$(cat "$work/outside/notes.txt")"
has "$out" "refused: " && has "$out" "outside the working directory" && ! has "$out" "noted in"; check $? "and prints the refusal" "$out"
rm JGOOSE.md; ln -s "$work/outside/new-notes.txt" JGOOSE.md
out=$(repl "#leak this")
[ ! -e "$work/outside/new-notes.txt" ] && has "$out" "refused: "; check $? "nor creates one through a link to a file that is not there yet" "$out"
rm JGOOSE.md
out=$(repl "#first note")
[ "$(cat JGOOSE.md 2>&1)" = "$(printf '# JGOOSE.md\n\nProject notes for jgoose.\n- first note')" ] && has "$out" "noted in"; check $? "#note creates a missing JGOOSE.md" "$out"
out=$(repl "#second note")
[ "$(tail -2 JGOOSE.md)" = "$(printf -- '- first note\n- second note')" ]; check $? "#note appends to a plain JGOOSE.md" "$(cat JGOOSE.md)"
mkdir docs && mv JGOOSE.md docs/notes.md && ln -s docs/notes.md JGOOSE.md
out=$(repl "#third note")
[ -L JGOOSE.md ] && [ "$(tail -1 docs/notes.md)" = "- third note" ] && [ "$(wc -l < docs/notes.md | tr -d ' ')" = 6 ]; check $? "#note through a link inside the project changes the target and keeps the link" "$out"

if [ $fails = 0 ]; then echo "ALL PASS"; else echo "$fails FAILED"; exit 1; fi
