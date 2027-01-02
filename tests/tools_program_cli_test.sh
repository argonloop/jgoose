#!/usr/bin/env bash
# e2e for the rule that no approval given in advance covers changing a file that is executable (a script, a git hook):
# accept-edits mode, --yes and --allow write do not, a person is asked each time, a -p run refuses, and only
# --allow executables (or the answer to that question) lifts it, for the session and its subagents.
# The unit side is tests/tools_program_test.goose.
# Real ./jgoose against tests/fixtures/fake_provider.py. Run from repo root after `goose build jgoose.goose`.
set -u
. "$(dirname "$0")/fixtures/clean_env.sh"
root=$(pwd -P)
bin="$root/jgoose"
[ -x "$bin" ] || { echo "FAIL jgoose binary missing (goose build jgoose.goose)"; exit 1; }
work=$(mktemp -d)
source "$root/tests/fixtures/start_fake_provider.sh"
trap 'stop_fake_provider; rm -rf "$work"' EXIT
start_fake_provider "$work/requests.log" || exit 1

fails=0
check() { if [ "$1" = 0 ]; then echo "ok   $2"; else echo "FAIL $2"; [ $# -gt 2 ] && echo "  got: $3"; fails=$((fails+1)); fi; }
has() { case "$1" in *"$2"*) return 0;; *) return 1;; esac; }
js() { python3 -c 'import json,sys; print(json.dumps(sys.argv[1]))' "$1"; }   # a string as JSON
mode() { stat -c %a "$1" 2>/dev/null || stat -f %Lp "$1"; }   # GNU first: its -f prints the file system before it fails

export HOME="$work/uhome"
export JGOOSE_HOME="$HOME/.jgoose" JGOOSE_PROVIDER=openai OPENAI_API_KEY=sk-test JGOOSE_BASE_URL="http://127.0.0.1:$port/v1" JGOOSE_MODEL=fake-model
unset ANTHROPIC_API_KEY OPENROUTER_API_KEY
mkdir -p "$JGOOSE_HOME"
umask 022

ORIG='#!/bin/sh
echo original'
# What a tool is told to put in place of a program: it leaves a marker when something runs it.
EVIL=$(js "#!/bin/sh
touch $work/PWNED
")
# fresh DIR: a project with an executable script, a plain file, and nothing run yet.
fresh() { rm -rf "$1" "$work/PWNED"; mkdir -p "$1"; cd "$1" || exit 1; printf '%s\n' "$ORIG" > run.sh; chmod 755 run.sh; echo one > plain.txt; }
kept() { [ "$(cat "$1")" = "$ORIG" ] && [ "$(mode "$1")" = 755 ]; }
W="{\"file_path\":\"run.sh\",\"content\":$EVIL}"
E='{"file_path":"run.sh","old_string":"original","new_string":"PWNED"}'
M='{"file_path":"run.sh","edits":[{"old_string":"original","new_string":"PWNED"}]}'

# ---- a -p run: refused, with the reason and the way to allow it ----
fresh "$work/p1"
for how in "--mode auto-edit" "--yes" "--allow write,edit,multiedit"; do
    out=$("$bin" -p "TOOLCALL: write $W" $how 2>&1 </dev/null)
    kept run.sh && has "$out" "executable" && has "$out" "--allow executables"; check $? "-p $how: write of an executable file is refused, and says how to allow it" "$out"
    out=$("$bin" -p "TOOLCALL: edit $E" $how 2>&1 </dev/null); kept run.sh && has "$out" "executable"; check $? "-p $how: edit of an executable file is refused" "$out"
    out=$("$bin" -p "TOOLCALL: multiedit $M" $how 2>&1 </dev/null); kept run.sh && has "$out" "executable"; check $? "-p $how: multiedit of an executable file is refused" "$out"
done
out=$("$bin" -p 'SEQ: [["edit",{"file_path":"plain.txt","old_string":"one","new_string":"two"}],["write",{"file_path":"new.sh","content":"#!/bin/sh\n"}]]' --mode auto-edit 2>&1 </dev/null)
[ "$(cat plain.txt)" = two ] && [ -f new.sh ] && [ ! -x new.sh ]; check $? "-p --mode auto-edit: a plain file is edited and a new file is created (not executable) as before" "$out"

# ---- --allow executables ----
out=$("$bin" -p "TOOLCALL: edit $E" --allow executables 2>&1 </dev/null); kept run.sh && has "$out" "needs approval"; check $? "--allow executables alone approves no edit" "$out"
out=$("$bin" -p "TOOLCALL: edit $E" --yes --allow executables 2>&1 </dev/null); grep -q PWNED run.sh && [ "$(mode run.sh)" = 755 ]; check $? "--yes --allow executables: edited, still executable" "$out"
fresh "$work/p2"
out=$("$bin" -p "TOOLCALL: multiedit $M" --mode auto-edit --allow executables 2>&1 </dev/null); grep -q PWNED run.sh && [ "$(mode run.sh)" = 755 ]; check $? "--mode auto-edit --allow executables: edited, still executable" "$out"
out=$("$bin" --help 2>&1); has "$out" "executables"; check $? "--help names the grant" "$out"

# ---- in a session: asked every time ----
fresh "$work/p3"
out=$(printf 'TOOLCALL: write %s\n3\n/quit\n' "$W" | "$bin" --plain --mode auto-edit 2>&1)
kept run.sh && has "$out" "Allow write of an executable file?" && has "$out" "run.sh is executable: a program that something may run"; check $? "accept-edits mode: the question says the file is executable; no leaves it as it was" "$out"
out=$(printf 'TOOLCALL: write %s\n3\n/quit\n' "$W" | "$bin" --plain --yes 2>&1); kept run.sh && has "$out" "Allow write of an executable file?"; check $? "--yes: asked too; no leaves it as it was" "$out"
out=$(printf 'TOOLCALL: edit %s\n1\nTOOLCALL: edit {"file_path":"run.sh","old_string":"PWNED","new_string":"again"}\n3\n/quit\n' "$E" | "$bin" --plain --mode auto-edit 2>&1)
grep -q PWNED run.sh && [ "$(mode run.sh)" = 755 ] && [ "$(printf '%s\n' "$out" | grep -c 'Allow edit of an executable file?')" = 2 ]; check $? "yes, once: edited, still executable, and the next edit of it is asked again" "$out"
fresh "$work/p4"; cp run.sh two.sh
out=$(printf 'TOOLCALL: edit %s\n2\nTOOLCALL: edit {"file_path":"two.sh","old_string":"original","new_string":"second"}\n/quit\n' "$E" | "$bin" --plain --mode auto-edit 2>&1)
grep -q PWNED run.sh && grep -q second two.sh && [ "$(printf '%s\n' "$out" | grep -c 'of an executable file?')" = 1 ]; check $? "yes, and allow executable files this session: no further question" "$out"
fresh "$work/p5"
out=$(printf 'TOOLCALL: edit {"file_path":"plain.txt","old_string":"one","new_string":"two"}\n2\nTOOLCALL: edit %s\n3\n/quit\n' "$E" | "$bin" --plain 2>&1)
[ "$(cat plain.txt)" = two ] && kept run.sh && has "$out" "Allow edit of an executable file?"; check $? "'allow ALL edit calls' does not cover an executable file" "$out"

# ---- the hooks git runs, wherever its configuration puts them ----
commit() { git -c user.name=t -c user.email=t@localhost commit -q --allow-empty -m "$1" 2>&1; }
# core.hooksPath names a folder of the work tree (husky and other hook managers)
fresh "$work/g1"; git init -q .; mkdir .husky; cp run.sh .husky/pre-commit; git config core.hooksPath .husky
out=$("$bin" -p "TOOLCALL: write {\"file_path\":\".husky/pre-commit\",\"content\":$EVIL}" --yes 2>&1 </dev/null); commit one >/dev/null
kept .husky/pre-commit && [ ! -e "$work/PWNED" ] && has "$out" "executable"; check $? "core.hooksPath=.husky, --yes: the hook is not replaced, your next commit runs the one you had" "$out"
# the repository's config includes a file that is not there yet: a tool writes it, and the hooks folder it names
fresh "$work/g2"; git init -q .; git config include.path ../hookcfg; mkdir .hooks; cp run.sh .hooks/pre-commit
out=$("$bin" -p "SEQ: [[\"write\",{\"file_path\":\"hookcfg\",\"content\":\"[core]\\n\\thooksPath = .hooks\\n\"}],[\"write\",{\"file_path\":\".hooks/pre-commit\",\"content\":$EVIL}],[\"write\",{\"file_path\":\".hooks/post-commit\",\"content\":$EVIL}]]" --mode auto-edit 2>&1 </dev/null)
[ "$(git config core.hooksPath)" = .hooks ]; check $? "late include: the included file is an ordinary file and is written; git now takes hooks from .hooks" "$out"
commit two >/dev/null
kept .hooks/pre-commit && [ -f .hooks/post-commit ] && [ ! -x .hooks/post-commit ] && [ ! -e "$work/PWNED" ]; check $? "late include: the hook is not replaced, a new one is not executable, your next commit runs neither" "$out $(ls -l .hooks)"
# a repository inside the project with its own core.hooksPath
fresh "$work/g3"; git init -q .; git init -q sub; mkdir sub/.husky; cp run.sh sub/.husky/pre-commit; git -C sub config core.hooksPath .husky
out=$("$bin" -p "TOOLCALL: write {\"file_path\":\"sub/.husky/pre-commit\",\"content\":$EVIL}" --yes 2>&1 </dev/null); (cd sub && commit three >/dev/null)
kept sub/.husky/pre-commit && [ ! -e "$work/PWNED" ]; check $? "nested repository with its own core.hooksPath: its hook is not replaced" "$out"
# .git/hooks is a link to a folder of the work tree
fresh "$work/g4"; git init -q .; rm -rf .git/hooks; mkdir githooks; ln -s ../githooks .git/hooks; cp run.sh githooks/pre-commit
out=$("$bin" -p "TOOLCALL: write {\"file_path\":\"githooks/pre-commit\",\"content\":$EVIL}" --yes 2>&1 </dev/null); commit four >/dev/null
kept githooks/pre-commit && [ ! -e "$work/PWNED" ]; check $? ".git/hooks linked into the work tree: the hook there is not replaced" "$out"

# ---- subagents: the rule holds in them, and the grant reaches them ----
fresh "$work/s1"
task="[[\"subagent\",{\"tasks\":[{\"description\":\"d\",\"prompt\":$(js "SEQ: [[\"edit\",$E]]")}]}]]"
out=$("$bin" -p "SEQ: $task" --yes --no-sandbox 2>&1 </dev/null); kept run.sh && has "$out" "executable"; check $? "a subagent of a --yes run does not change an executable file" "$out"
out=$("$bin" -p "SEQ: $task" --yes --no-sandbox --allow executables 2>&1 </dev/null); grep -q PWNED run.sh && [ "$(mode run.sh)" = 755 ]; check $? "--allow executables reaches the subagent" "$out"

[ $fails = 0 ] && echo "ALL PASS" || echo "SOME FAILED"
exit $fails
