#!/usr/bin/env bash
# jgoose's home, its sessions folder and session files are private to you: folders 0700, session files 0600.
# Usage: tests/private_files_test.sh   (JGOOSE_BIN=path tests another binary)
set -u
. "$(dirname "$0")/fixtures/clean_env.sh"
root=$(pwd)
bin="${JGOOSE_BIN:-$root/jgoose}"
case "$bin" in /*) ;; *) bin="$root/$bin" ;; esac
[ -x "$bin" ] || { echo "FAIL jgoose binary missing (goose build jgoose.goose)"; exit 1; }
work=$(mktemp -d)
source "$root/tests/fixtures/start_fake_provider.sh"
trap 'stop_fake_provider; rm -rf "$work"' EXIT
start_fake_provider "$work/requests.log" || exit 1
unset ANTHROPIC_API_KEY OPENROUTER_API_KEY
export JGOOSE_PROVIDER=openai OPENAI_API_KEY=sk-test JGOOSE_BASE_URL="http://127.0.0.1:$port/v1" JGOOSE_MODEL=fake-model JGOOSE_SANDBOX=off
umask 022   # the usual default, under which a plain create is readable by everyone
mode() { stat -c %a "$1" 2>/dev/null || stat -f %Lp "$1"; }
fails=0
check() { if [ "$1" = 0 ]; then echo "ok   $2"; else echo "FAIL $2"; echo "     $3"; fails=$((fails + 1)); fi; }

P="$work/proj"; mkdir "$P"   # the data directories lie beside the project, never in it
H="$work/fresh"
(cd "$P" && JGOOSE_HOME="$H" "$bin" -p 'say hi' --session s1 > /dev/null 2>&1)
[ "$(mode "$H")" = 700 ]; check $? "a new home is private" "$(mode "$H")"
[ "$(mode "$H/sessions")" = 700 ]; check $? "a new sessions folder is private" "$(mode "$H/sessions")"
f=$(ls "$H/sessions"/s1*.json 2>/dev/null | head -1)
[ -n "$f" ] && [ "$(mode "$f")" = 600 ]; check $? "a new session file is private" "$f $(mode "$f" 2>&1)"
m=$(ls "$H/sessions"/s1*.meta 2>/dev/null | head -1)
[ -n "$m" ] && [ "$(mode "$m")" = 600 ]; check $? "a new session meta file is private" "$m $(mode "$m" 2>&1)"

O="$work/old"; mkdir -p "$O/sessions"; chmod 755 "$O" "$O/sessions"
(cd "$P" && JGOOSE_HOME="$O" "$bin" -p 'say hi' --session s2 > /dev/null 2>&1)
f2=$(ls "$O/sessions"/s2*.json | head -1); [ -n "$f2" ] && chmod 644 "$f2"   # never chmod "": on macOS that is the current folder
(cd "$P" && JGOOSE_HOME="$O" "$bin" -p 'say again' --resume s2 > /dev/null 2>&1)
[ "$(mode "$O")" = 700 ] && [ "$(mode "$O/sessions")" = 700 ]; check $? "an existing open home is made private" "$(mode "$O") $(mode "$O/sessions")"
[ "$(mode "$f2")" = 600 ]; check $? "an existing open session file is private after the next save" "$(mode "$f2")"

# a sessions folder that is a symlink is never followed: the folder it points to keeps its mode
L="$work/link"; mkdir -p "$L" "$work/elsewhere"; chmod 755 "$work/elsewhere"; ln -s "$work/elsewhere" "$L/sessions"
out=$(cd "$P" && JGOOSE_HOME="$L" "$bin" -p 'say hi' 2>&1)
[ "$(mode "$work/elsewhere")" = 755 ]; check $? "a symlinked sessions folder is not followed" "$(mode "$work/elsewhere")"
echo "$out" | grep -qF "could not make"; check $? "it says the folder could not be made private" "$out"
# a home that is itself a symlink you made (dotfiles setups) still works and is made private
R="$work/real-home"; mkdir -p "$R"; chmod 755 "$R"; ln -s "$R" "$work/home-link"
(cd "$P" && JGOOSE_HOME="$work/home-link" "$bin" -p 'say hi' > /dev/null 2>&1)
[ "$(mode "$R")" = 700 ]; check $? "a symlinked home is made private" "$(mode "$R")"
[ "$fails" = 0 ]
