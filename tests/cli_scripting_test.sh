#!/usr/bin/env bash
# e2e for the scripting surface: piped stdin context, `jgoose watch`, `jgoose hook`, `jgoose ssh` (offline parts, and against a stand-in for ssh).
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
# -p - reads the whole prompt from the pipe (git diff | jgoose -p -): it is piped text too, and attaches nothing
for form in "" --json --stream-json; do
    : > "$work/requests.log"
    out=$(printf 'diff --git a/x b/x\n+see @notes.txt and @link/id\n+also @%s\n' "$work/outside/id" | "$bin" -p - $form 2>/dev/null)
    ! grep -q '<file path=' "$work/requests.log"; check $? "-p - $form: @path in the piped prompt attaches no file" "$out"
    ! grep -q 'OUTSIDE_KEY_0014' "$work/requests.log"; check $? "-p - $form: a file outside the project (absolute path, link) is not read from the piped prompt"
    grep -q '"content": "diff --git a/x b/x\\n+see @notes.txt and @link/id\\n+also @[^"]*/outside/id\\n"}' "$work/requests.log"; check $? "-p - $form: the piped prompt reaches the model unchanged" "$out"
done
# --stdin-typed N (internal, for a jgoose that /try or bg starts): the first N bytes of the prompt on stdin are what the
# user typed there and are scanned, the rest is not. It says nothing about the <stdin> block that comes with -p "task".
: > "$work/requests.log"
out=$(printf 'typed @notes.txt piped @link/id\n' | "$bin" -p - --stdin-typed 16 --json 2>/dev/null)
[ "$(grep -o '<file path=' "$work/requests.log" | wc -l | tr -d ' ')" = 1 ] && grep -q '"content": "typed @notes.txt piped @link/id\\n\\n\\n<file path=\\"notes.txt\\">\\nINPROJ_0014' "$work/requests.log" && ! grep -q 'OUTSIDE_KEY_0014' "$work/requests.log"
check $? "--stdin-typed N: only the first N bytes of the stdin prompt are scanned, and the text stays in order" "$out"
: > "$work/requests.log"
out=$(printf 'see @link/id and @notes.txt\n' | "$bin" -p "review this" --stdin-typed 999 --json 2>/dev/null)
! grep -q '<file path=' "$work/requests.log" && grep -q '<stdin>\\nsee @link/id and @notes.txt' "$work/requests.log"; check $? "--stdin-typed does not make the piped <stdin> block of -p \"task\" scanned" "$out"
out=$(printf 'x @notes.txt\n' | "$bin" -p - --stdin-typed some 2>&1); rc=$?; [ $rc = 2 ] && has "$out" "bad --stdin-typed"; check $? "--stdin-typed needs a byte count" "rc=$rc $out"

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

# ---- ssh --forward-keys ----
# A stand-in for ssh: the host "devbox" is a directory used as the remote home, and the remote command runs here with
# sh -c. It records the argument vector and the names of the environment variables of every start.
mkdir -p "$work/fakebin"
cat > "$work/fakebin/ssh" <<'SH'
#!/bin/bash
{ printf 'argv:'; printf ' [%s]' "$@"; echo; } >> "$FAKE_SSH/calls"
compgen -e >> "$FAKE_SSH/envnames"
tty=0
while [ $# -gt 0 ]; do case "$1" in -o) shift 2;; -t) tty=1; shift;; -*) shift;; *) break;; esac; done
host=$1; shift
[ ! -e "$FAKE_SSH/dead" ] || { echo "connection refused" >&2; exit 255; }
mode=$(cat "$FAKE_SSH/mode" 2>/dev/null)
mkdir -p "$FAKE_SSH/$host"; cd "$FAKE_SSH/$host" || exit 255; export HOME="$PWD"
# setup: what ensure_remote asks. session: the interactive run. keys: any other connection, before or after the session.
case "$*" in
    "uname -sm") echo "Plan9 mips"; exit 0;;   # another platform: jgoose keeps the stub that is the host's jgoose
    *"test -x"*) kind=setup;;
    *) if [ $tty = 1 ]; then kind=session; else kind=keys; fi;;
esac
if [ $kind = keys ] && [ ! -e "$FAKE_SSH/session_seen" ]; then
    case "$mode" in
        fail1) echo "connection lost" >&2; exit 255;;
        reply) cat > /dev/null; cat "$FAKE_SSH/reply"; exit 0;;
    esac
fi
if [ $kind = session ]; then
    touch "$FAKE_SSH/session_seen"
    [ "$mode" != drop ] || touch "$FAKE_SSH/dead"   # the host took the keys and cannot be reached since
    [ "$mode" != fail2 ] && [ "$mode" != drop ] || { echo "connection lost" >&2; exit 255; }
fi
/bin/sh -c "$*"   # not exec: like ssh, this process and its arguments stay for the whole session
SH
chmod +x "$work/fakebin/ssh"
export FAKE_SSH="$work/hosts"
# new_host [MODE]: a fresh devbox whose jgoose is a stub. It records what it was started with and what can be seen meanwhile.
new_host() {
    rm -rf "$FAKE_SSH" "$work"/pwn*; mkdir -p "$FAKE_SSH/devbox/.jgoose/bin"
    cat > "$FAKE_SSH/devbox/.jgoose/bin/jgoose" <<'SH'
#!/bin/sh
s="$FAKE_SSH/session"; mkdir -p "$s"
for a in "$@"; do printf '%s\n' "$a"; done > "$s/args"
printf '%s' "${ANTHROPIC_API_KEY-unset}" > "$s/anthropic"; printf '%s' "${OPENAI_API_KEY-unset}" > "$s/openai"
printf '%s' "${OPENROUTER_API_KEY-unset}" > "$s/openrouter"; printf '%s' "${ANTHROPIC_AUTH_TOKEN-unset}" > "$s/token"
printf '%s' "${FWD_EXTRA-unset}" > "$s/extra"
ls -A "$HOME/.jgoose" > "$s/ls"
ps -A -ww -o args= > "$s/ps" 2>/dev/null
if ( : <&3 ) 2>/dev/null; then echo open; else echo closed; fi > "$s/fd3"
exit "$(cat "$FAKE_SSH/rc" 2>/dev/null || echo 0)"
SH
    chmod +x "$FAKE_SSH/devbox/.jgoose/bin/jgoose"
    [ $# = 0 ] || echo "$1" > "$FAKE_SSH/mode"
}
K1='sk-ant-MARK1-0002'; K2='sk-MARK2-0002'
# spaces at both ends, both quotes, expansions, command substitutions, separators, backslashes, patterns
K3=$' MARK3-0002 \'sq\' "dq" $HOME ${x} `touch '"$work"$'/pwn1` $(touch '"$work"$'/pwn2); touch '"$work"$'/pwn3 & \\\\ \\n *?[a]~ #!|<>(){}=%s '
jssh() { PATH="$work/fakebin:$PATH" HOME="$work/fakehome" ANTHROPIC_API_KEY="$K1" OPENAI_API_KEY="$K2" OPENROUTER_API_KEY="$K3" ANTHROPIC_AUTH_TOKEN=tok-MARK4-0002 "$bin" ssh "$@" </dev/null 3<&- 2>&1; }
leaked() { grep -E 'MARK[1-4]-0002' "$@"; }
left() { ls -A "$FAKE_SSH/devbox/.jgoose" | grep -v '^bin$'; }
s="$FAKE_SSH/session"

new_host; echo 7 > "$FAKE_SSH/rc"
out=$(jssh --forward-keys devbox -p "it's a \"task\""); rc=$?
[ -s "$FAKE_SSH/calls" ] && ! leaked "$FAKE_SSH/calls" >/dev/null; check $? "forwarded keys are in no argument vector of ssh" "$(leaked "$FAKE_SSH/calls" | cut -c1-300)"
[ -s "$s/ps" ] && ! leaked "$s/ps" >/dev/null; check $? "nor in any command line while the session runs" "$(leaked "$s/ps" | cut -c1-300)"
keyvars='ANTHROPIC_API_KEY|OPENAI_API_KEY|OPENROUTER_API_KEY|ANTHROPIC_AUTH_TOKEN'
[ -s "$FAKE_SSH/envnames" ] && ! grep -qxE "$keyvars" "$FAKE_SSH/envnames"; check $? "ssh is started without the keys in its environment" "$(sort -u "$FAKE_SSH/envnames" | grep -xE "$keyvars")"
[ "$(cat "$s/anthropic" 2>/dev/null)" = "$K1" ] && [ "$(cat "$s/openai")" = "$K2" ]; check $? "the jgoose on the host gets the forwarded keys" "$out"
printf '%s' "$K3" | cmp -s - "$s/openrouter"; check $? "a key value full of shell syntax arrives unchanged" "$(cat "$s/openrouter" 2>&1)"
[ -z "$(ls "$work"/pwn* 2>/dev/null)" ]; check $? "and no part of it is run, here or on the host" "$(ls "$work"/pwn* 2>&1)"
[ "$(cat "$s/token" 2>/dev/null)" = unset ]; check $? "only the provider keys are forwarded"
[ "$(cat "$s/ls" 2>/dev/null)" = bin ] && [ "$(cat "$s/fd3")" = closed ]; check $? "the key file is gone, and closed, when the session starts" "$(cat "$s/ls" "$s/fd3" 2>&1)"
[ -z "$(left)" ]; check $? "nothing is left on the host afterwards" "$(left)"
[ $rc = 7 ] && [ "$(cat "$s/args" 2>/dev/null)" = "$(printf '%s\n' -p "it's a \"task\"")" ]; check $? "arguments and the exit code pass through as before" "rc=$rc $(cat "$s/args" 2>&1)"
has "$out" "warning: forwarding API keys" && ! has "$out" "process list"; check $? "the warning no longer speaks of a process list" "$out"

new_host; out=$(jssh devbox -p x); rc=$?
[ $rc = 0 ] && [ "$(cat "$s/anthropic" 2>/dev/null)$(cat "$s/openai")$(cat "$s/openrouter")" = unsetunsetunset ]; check $? "no key is sent without --forward-keys" "rc=$rc $out"
[ "$(grep -c . "$FAKE_SSH/calls")" = 3 ] && [ "$(tail -1 "$FAKE_SSH/calls")" = "argv: [-t] [devbox] [\$HOME/.jgoose/bin/jgoose '-p' 'x']" ] && [ -z "$(left)" ]; check $? "and the connections are the ones of before: no key file" "$(cat "$FAKE_SSH/calls")"

new_host fail1; out=$(jssh --forward-keys devbox); rc=$?
[ $rc = 1 ] && has "$out" "cannot send the keys" && [ ! -e "$s" ] && ! grep -qF '[-t]' "$FAKE_SSH/calls"; check $? "keys that cannot be sent: nothing is started" "rc=$rc $out"
new_host fail2; out=$(jssh --forward-keys devbox); rc=$?
[ $rc = 255 ] && has "$out" "removed the key file" && [ ! -e "$s" ] && [ -z "$(left)" ]; check $? "a session that cannot be started: the key file is removed" "rc=$rc $out [$(left)]"
new_host drop; out=$(jssh --forward-keys devbox); rc=$?
[ $rc = 255 ] && has "$out" "may still be in ~/.jgoose/$(left)" && ! leaked <<<"$out" >/dev/null; check $? "a host that went away says which file still holds the keys" "rc=$rc $out [$(left)]"
new_host; echo 255 > "$FAKE_SSH/rc"; out=$(jssh --forward-keys devbox); rc=$?
[ $rc = 255 ] && ! has "$out" "key file" && [ -z "$(left)" ]; check $? "a session that ends with 255 itself is not taken for one that did not start" "rc=$rc $out"
new_host; out=$(K2=$'sk-two\nFWD_EXTRA=1' jssh --forward-keys devbox); rc=$?
[ $rc = 0 ] && has "$out" "OPENAI_API_KEY has a line break" && [ "$(cat "$s/openai")$(cat "$s/extra")" = unsetunset ] && [ "$(cat "$s/anthropic")" = "$K1" ]; check $? "a key with a line break is left out: it cannot set another variable on the host" "rc=$rc $out"
# the name of the key file comes from the host: anything but what mktemp makes is refused before a shell sees it
n=0
for reply in "; touch $work/pwn4" "fwd.\$(touch $work/pwn5)" "../fwd.abcdefgh" "sub/fwd.abcdefgh" "/tmp/fwd.abcdefgh" "fwd.abcdefgh; touch $work/pwn6" ""; do
    n=$((n+1)); new_host reply; printf '%s\n' "$reply" > "$FAKE_SSH/reply"
    out=$(jssh --forward-keys devbox); rc=$?
    [ $rc = 1 ] && has "$out" "unexpected answer" && [ ! -e "$s" ] && ! grep -qF '[-t]' "$FAKE_SSH/calls" && [ -z "$(ls "$work"/pwn* 2>/dev/null)" ]; check $? "a hostile key file name from the host is refused ($n)" "rc=$rc $out $(ls "$work"/pwn* 2>&1)"
done

if [ $fails = 0 ]; then echo "ALL PASS"; else echo "$fails FAILED"; exit 1; fi
