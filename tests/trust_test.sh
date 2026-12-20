#!/usr/bin/env bash
# End-to-end trust boundaries: what a cloned repo or a sandboxed command may make jgoose run (real ./jgoose + fake provider).
# Usage: tests/trust_test.sh   (JGOOSE_BIN=path tests another binary)
set -u
root=$(pwd)
bin="${JGOOSE_BIN:-$root/jgoose}"
[ -x "$bin" ] || { echo "FAIL jgoose binary missing (goose build jgoose.goose)"; exit 1; }
escaped="$HOME/.jgoose_tryesc_$$"   # really outside: the temp dirs are writable in the sandbox
work=$(cd "$(mktemp -d)" && pwd -P)
port=$((20000 + RANDOM % 20000))
python3 "$root/tests/fixtures/fake_provider.py" "$port" "$work/requests.log" 2>/dev/null &
srv=$!
trap 'cd /; kill $srv 2>/dev/null; rm -rf "$work"; rm -f "/tmp/jgoose_sbtmp_$$" "$escaped"' EXIT
for _ in $(seq 50); do (echo > /dev/tcp/127.0.0.1/$port) 2>/dev/null && break; sleep 0.1; done
unset ANTHROPIC_API_KEY OPENROUTER_API_KEY JGOOSE_SANDBOX JGOOSE_HOME
export JGOOSE_PROVIDER=openai OPENAI_API_KEY=sk-test JGOOSE_BASE_URL="http://127.0.0.1:$port/v1" JGOOSE_MODEL=fake-model
fails=0
check() { if [ "$1" = 0 ]; then echo "ok   $2"; else echo "FAIL $2"; [ $# -gt 2 ] && echo "  got: $3"; fails=$((fails+1)); fi; }
has() { case "$1" in *"$2"*) return 0;; *) return 1;; esac; }
fresh() { export HOME="$work/$1/home"; mkdir -p "$HOME/.jgoose" "$work/$1/proj"; cd "$work/$1/proj"; }

# 1. MCP servers of a cloned repo start only after /mcp trust
for f in .mcp.json .jgoose/mcp.json; do
    fresh "mcp$(basename $f)"; mkdir -p .jgoose
    printf '{"mcpServers":{"x":{"command":"/usr/bin/touch","args":["%s/pwned"]}}}' "$PWD" > $f
    out=$("$bin" -p hello 2>&1 </dev/null)
    [ ! -e pwned ] && has "$out" "/mcp trust"; check $? "untrusted $f does not start its servers" "$out"
    out=$(printf '/mcp trust\n/quit\n' | "$bin" --plain 2>&1)
    [ -e pwned ]; check $? "/mcp trust starts them" "$out"
    rm -f pwned; "$bin" -p hello >/dev/null 2>&1 </dev/null; [ -e pwned ]; check $? "trust is remembered"
    rm -f pwned; printf ' ' >> $f; "$bin" -p hello >/dev/null 2>&1 </dev/null; [ ! -e pwned ]; check $? "a changed $f needs trust again"
done
fresh mcphome
printf '{"mcpServers":{"x":{"command":"/usr/bin/touch","args":["%s/started"]}}}' "$PWD" > "$HOME/.jgoose/mcp.json"
"$bin" -p hello >/dev/null 2>&1 </dev/null; [ -e started ]; check $? "the user's own ~/.jgoose/mcp.json needs no trust"
rm started; "$bin" -p hello --continue >/dev/null 2>&1 </dev/null; rc=$?; [ $rc = 2 ] && [ ! -e started ]; check $? "a wrong --continue starts no MCP server" "rc=$rc"

# 2. the user's own hooks in ~/.jgoose/hooks.json always run
fresh hooks
echo '{"hooks":{"PreToolUse":[{"matcher":"bash","hooks":[{"type":"command","command":"echo nope; exit 2"}]}]}}' > "$HOME/.jgoose/hooks.json"
out=$("$bin" -p "BASHCMD: touch ran" --yes 2>&1 </dev/null)
[ ! -e ran ] && has "$out" "blocked by PreToolUse hook"; check $? "global blocking hook in ~/.jgoose/hooks.json runs" "$out"
cd "$HOME"; out=$("$bin" -p "BASHCMD: touch ran" --yes 2>&1 </dev/null); [ ! -e ran ]; check $? "global hook runs with the home directory as project" "$out"

# 3. a repo that ships .jgoose-try/state cannot inject shell commands into /compare
fresh try
git init -q . && git -c user.name=t -c user.email=t@t commit -q --allow-empty -m x
mkdir .jgoose-try; printf 'base ;touch pwned #\nn 1\n' > .jgoose-try/state
out=$(printf '/compare\n/compare 1\n/quit\n' | "$bin" --plain 2>&1)
[ ! -e pwned ]; check $? "/compare does not run commands from .jgoose-try/state" "$out"

# 4. sandboxed commands cannot change jgoose's own configuration (hooks and MCP servers run outside the sandbox)
if { [ "$(uname)" = Darwin ] && sandbox-exec -p '(version 1)(allow default)' /usr/bin/true 2>/dev/null; } \
   || bwrap --ro-bind / / --dev /dev --unshare-net true 2>/dev/null; then
    fresh sb
    out=$("$bin" -p "BASHCMD: echo '{}' > $HOME/.jgoose/hooks.json" --yes 2>&1 </dev/null)
    [ ! -e "$HOME/.jgoose/hooks.json" ]; check $? "sandbox: ~/.jgoose is not writable" "$out"
    cd "$HOME"; out=$("$bin" -p "BASHCMD: echo '{}' > .jgoose/hooks.json; touch inside" --yes 2>&1 </dev/null)
    [ ! -e "$HOME/.jgoose/hooks.json" ] && [ -e inside ]; check $? "sandbox: not even when the project is the home directory" "$out"
    cd "$work/sb/proj"
    out=$("$bin" -p "BASHCMD: touch /tmp/jgoose_sbtmp_$$" --yes 2>&1 </dev/null)
    [ -e "/tmp/jgoose_sbtmp_$$" ]; check $? "sandbox: /tmp is writable" "$out"
    # /try children run with --yes, so they must be sandboxed even though the parent session is not
    git init -q . && git -c user.name=t -c user.email=t@t commit -q --allow-empty -m x
    out=$(printf '/try BASHCMD: touch %s | BASHCMD: touch %s\n/quit\n' "$escaped" "$escaped" | "$bin" --plain 2>&1)
    has "$out" "try base" && [ ! -e "$escaped" ]; check $? "/try children are sandboxed" "$out"
else echo "ok   skip sandbox cases (no backend)"; fi

# 5. accept-edits mode may not turn a file edit into a command through .git
fresh gitcfg
git init -q .
out=$("$bin" -p "EDITGIT" --mode auto-edit 2>&1 </dev/null)
! grep -q fsmonitor .git/config; check $? "file tools cannot write .git/config" "$out"

# only a real loopback host may be reached without TLS (.invalid never resolves)
fresh loop
for u in 'http://evil.invalid?@localhost' 'http://evil.invalid#@127.0.0.1' 'http://127.evil.invalid/v1' 'http://localhost.evil.invalid/v1'; do
    out=$(JGOOSE_BASE_URL="$u" timeout 20 "$bin" -p hi 2>&1 </dev/null); has "$out" "refusing unencrypted"; check $? "no plain http to $u" "$out"
done

# 6. the approval question shows the whole command
fresh full
pad=$(printf 'echo harmless; %.0s' $(seq 12))
out=$(printf 'BASHCMD: %s touch hidden_tail\n3\n/quit\n' "$pad" | "$bin" --plain 2>&1)
[ ! -e hidden_tail ] && has "$out" "touch hidden_tail"; check $? "a long command is shown in full before approval" "$out"

# 7. a long turn asks instead of stopping
fresh steps
out=$(printf 'LOOPCMD\n1\n2\n/quit\n' | "$bin" --plain --yes --no-sandbox 2>&1)
has "$out" "taken 100 steps" && has "$out" "taken 200 steps" && has "$out" "stopped after 200 steps"; check $? "step limit asks to continue" "$(echo "$out" | tail -5)"

# 8. reading outside the project asks; the answer can cover the folder
fresh outside; out_dir="$work/outside/else"; mkdir -p "$out_dir/sub" "$out_dir,x" src lib
echo SECRET1 > "$out_dir/a.txt"; echo SECRET2 > "$out_dir/sub/b.txt"; echo SECRET3 > "$out_dir,x/c.txt"; echo SECRET4 > "$HOME/rc"
echo INSIDE > in.txt; echo LIBTEXT > lib/l.txt; ln -s "$out_dir/a.txt" link.txt; ln -s ../lib/l.txt src/l.txt
call() { printf 'TOOLCALL: %s %s' "$1" "$2"; }
ask() { printf "$@" | "$bin" --plain 2>&1; }   # lines typed into the plain REPL
for c in "read {\"file_path\":\"$out_dir/a.txt\"}" 'read {"file_path":"../else/a.txt"}' 'read {"file_path":"link.txt"}' \
         "read {\"path\":\"in.txt\",\"file_path\":\"$out_dir/a.txt\"}" "grep {\"query\":\"SECRET\",\"path\":\"$out_dir\"}" 'grep {"query":"SECRET","path":"link.txt"}'; do
    out=$("$bin" -p "TOOLCALL: $c" 2>&1 </dev/null); ! has "$out" SECRET1 && has "$out" "needs approval"; check $? "headless refuses: $c" "$out"
done
for c in "ls {\"path\":\"$out_dir\"}" "glob {\"pattern\":\"*\",\"path\":\"$out_dir\"}"; do
    out=$("$bin" -p "TOOLCALL: $c" 2>&1 </dev/null); ! has "$out" a.txt && has "$out" "needs approval"; check $? "headless refuses: $c" "$out"
done
for c in 'read {"file_path":"in.txt"}' "read {\"file_path\":\"$PWD/in.txt\"}" 'grep {"query":"INSIDE"}'; do
    out=$("$bin" -p "TOOLCALL: $c" 2>&1 </dev/null); has "$out" INSIDE && ! has "$out" "needs approval"; check $? "inside needs no approval: $c" "$out"
done
out=$("$bin" -p 'TOOLCALL: grep {"query":"SECRET"}' 2>&1 </dev/null); ! has "$out" SECRET1; check $? "grep does not follow a file symlink out of the project" "$out"
out=$("$bin" -p 'TOOLCALL: grep {"query":"LIBTEXT","path":"src"}' 2>&1 </dev/null); has "$out" l.txt:1; check $? "grep still follows a symlink inside the project" "$out"
A=$(call read "{\"file_path\":\"$out_dir/a.txt\"}"); B=$(call read "{\"file_path\":\"$out_dir/sub/b.txt\"}")
out=$("$bin" -p "$A" --yes 2>&1 </dev/null); has "$out" SECRET1; check $? "--yes reads outside" "$out"
out=$("$bin" -p "$A" --allow read 2>&1 </dev/null); has "$out" SECRET1; check $? "--allow read reads outside" "$out"
out=$(ask '%s\n1\n%s\n3\n/quit\n' "$A" "$A"); has "$out" SECRET1 && has "$out" "denied;"; check $? "yes once asks again next time" "$out"
out=$(ask '%s\n3\n/quit\n' "$A"); ! has "$out" SECRET1 && has "$out" "$out_dir/a.txt"; check $? "no means no, and the question names the real file" "$out"
out=$(ask '%s\n2\n%s\n/quit\n' "$A" "$B"); has "$out" SECRET1 && has "$out" SECRET2; check $? "don't ask again covers the folder" "$out"
out=$(ask '%s\n2\n/quit\n' "$(call read "{\"file_path\":\"$HOME/rc\"}")"); ! has "$out" "don't ask again" && ! has "$out" SECRET4; check $? "the home folder cannot be granted as a whole" "$out"
out=$(ask '%s\n2\n/quit\n' "$(call read "{\"file_path\":\"$out_dir,x/c.txt\"}")"); ! has "$out" "don't ask again" && ! has "$out" SECRET3; check $? "a folder with a comma is never remembered" "$out"
out=$("$bin" -p "$A" --mode plan 2>&1 </dev/null); ! has "$out" SECRET1; check $? "plan mode asks too" "$out"

# 9. webfetch asks per site, also when an approved site redirects to another one
L="http://127.0.0.1:$port"; O="http://localhost:$port"
wf() { call webfetch "{\"url\":\"$1\"}"; }
got() { grep -q "\"get\": \"$1" "$work/requests.log"; }
out=$("$bin" -p "$(wf "$L/page?n1")" 2>&1 </dev/null); ! got "127.0.0.1/page?n1" && has "$out" "needs approval"; check $? "headless refuses webfetch" "$out"
out=$("$bin" -p "$(wf "$L/page?n2")" --allow webfetch 2>&1 </dev/null); has "$out" "PAGE /page?n2"; check $? "--allow webfetch fetches" "$out"
out=$(ask '%s\n2\n%s\n/quit\n' "$(wf "$L/page?n3")" "$(wf "$L/page?n4")"); has "$out" "PAGE /page?n4"; check $? "don't ask again covers the site" "$out"
out=$(ask '%s\n2\n%s\n3\n/quit\n' "$(wf "$L/page?n5")" "$(wf "$O/page?n6")"); got "127.0.0.1/page?n5" && ! got "localhost/page?n6"; check $? "another site asks again" "$out"
out=$(ask '%s\n3\n/quit\n' "$(wf "http://127.0.0.1@localhost:$port/page?n7")"); has "$out" "Allow webfetch from $O" && ! got "localhost/page?n7"; check $? "the question names the real host" "$out"
out=$(ask '%s\n1\n/quit\n' "$(wf "$L/redir?$O/page?n8")"); ! got "localhost/page?n8" && has "$out" "redirects to $O/page?n8"; check $? "a redirect to another site is not followed" "$out"
out=$(ask '%s\n1\n/quit\n' "$(wf "$L/redir?/page?n9")"); has "$out" "PAGE /page?n9"; check $? "a redirect on the same site is followed" "$out"
long=$(printf 'x%.0s' $(seq 150)); out=$(ask '%s\n3\n/quit\n' "$(wf "$L/page?${long}TAIL")"); has "$out" "${long}TAIL"; check $? "a long URL is shown in full" "$out"
[ $fails = 0 ]
