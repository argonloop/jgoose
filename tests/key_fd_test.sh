#!/usr/bin/env bash
# End-to-end: a jgoose that jgoose starts gets the provider API keys over a descriptor, never in its environment.
# Each way jgoose starts a jgoose is run with a stand-in in place of the second jgoose, which writes down what it was
# started with, and for real where no other suite does that, where the request to the fake provider has to carry the key.
#
# No hook in jgoose puts the stand-in there. jgoose starts a copy of itself by the path of its own file, so the test
# replaces that file while the first jgoose runs: from a command of the session, or from a program the first jgoose
# calls before it starts the second one (the "gate": git, mktemp). Linux names a replaced file "<path> (deleted)" from then
# on, so the stand-in is put under that name too.
set -u
. "$(dirname "$0")/fixtures/clean_env.sh"
root=$(pwd); bin="${JGOOSE_BIN:-$root/jgoose}"
case "$bin" in /*) ;; *) bin="$root/$bin" ;; esac
[ -x "$bin" ] || { echo "FAIL jgoose binary missing (goose build jgoose.goose)"; exit 1; }
work=$(cd "$(mktemp -d)" && pwd -P)
source "$root/tests/fixtures/start_fake_provider.sh"
wpid=""
trap 'cd /; stop_fake_provider; [ -z "$wpid" ] || kill "$wpid" 2>/dev/null; rm -rf "$work"' EXIT
log="$work/requests.log"
start_fake_provider "$log" || exit 1
key=sk-fd-one
unset ANTHROPIC_API_KEY OPENROUTER_API_KEY ANTHROPIC_AUTH_TOKEN JGOOSE_HOME   # three keys are not set: they stay unset in a child
export HOME="$work/home" JGOOSE_PROVIDER=openai OPENAI_API_KEY=$key JGOOSE_BASE_URL="http://127.0.0.1:$port/v1" JGOOSE_MODEL=fake-model
export GIT_AUTHOR_NAME=t GIT_AUTHOR_EMAIL=t@t GIT_COMMITTER_NAME=t GIT_COMMITTER_EMAIL=t@t
mkdir -p "$HOME/.jgoose/sessions" "$work/proj"; cd "$work/proj"
fails=0
check() { if [ "$1" = 0 ]; then echo "ok   $2"; else echo "FAIL $2"; echo "  got: ${3:0:1500}"; fails=$((fails+1)); fi; }
has() { case "$1" in *"$2"*) return 0;; *) return 1;; esac; }
repo() { mkdir -p "$work/$1" && cd "$work/$1" && git init -q -b main . && echo base > README && git add README && git commit -q -m base; }

# ---- the stand-in and how it gets in place ----
seen="$work/seen"; standin="$work/standin"
cat > "$standin" <<EOF
#!/usr/bin/env bash
# In place of a jgoose that jgoose starts: the provider keys in its environment, and the lines on JGOOSE_KEY_FD.
unset GATE_SWAP
e=\$(compgen -e | grep -xE 'ANTHROPIC_API_KEY|OPENAI_API_KEY|OPENROUTER_API_KEY|ANTHROPIC_AUTH_TOKEN' | sort | tr '\n' ' ')
f=; [ -z "\${JGOOSE_KEY_FD:-}" ] || f=\$(cat <&"\$JGOOSE_KEY_FD" | sort | tr '\n' ' ')
echo "env=[\$e] fd=[\$f]" >> '$seen'
exit 1
EOF
chmod +x "$standin"
# copy NAME: $p is a jgoose of its own, $swap the command that puts the stand-in where that jgoose finds itself.
copy() { p="$work/$1/jgoose"; mkdir -p "$work/$1"; cp "$bin" "$p"; cp "$standin" "$p (deleted)"; swap="cp $standin $p.new && mv $p.new $p"; }
# saw NAME: the stand-in was started, with no key in its environment and the one key that is set on the descriptor.
saw() {
    for _ in $(seq 150); do [ -s "$seen" ] && break; sleep 0.1; done
    [ "$(sort -u "$seen" 2>/dev/null)" = "env=[] fd=[OPENAI_API_KEY=$key ]" ]; check $? "no provider key is in the environment of the jgoose started by $1" "$(cat "$seen" 2>&1) ${out:-}"
    rm -f "$seen"
}
# sent NAME PATTERN: the request of the real second jgoose, the line of the log with PATTERN, carries the key.
sent() { grep -e "$2" "$log" | grep -v 'SEQ: \[\[\\"subagent' | grep -q "\"auth\": \"Bearer $key\""; check $? "and the jgoose started by $1 still gets the key" "$(grep -e "$2" "$log" | cut -c1-160) ${out:-}"; }
# The gate: stand-ins for git, mktemp and ssh, first in PATH only where a call says so. They run \$GATE_SWAP, then the real program.
mkdir -p "$work/gate"
for t in git mktemp; do printf '#!/bin/sh\n[ -z "${GATE_SWAP:-}" ] || eval "$GATE_SWAP"\nexec "%s" "$@"\n' "$(command -v $t)" > "$work/gate/$t"; done
printf '#!/bin/sh\nexit 255\n' > "$work/gate/ssh"   # fleet gets to no host
chmod +x "$work/gate/"*
gated() { PATH="$work/gate:$PATH" GATE_SWAP="$swap" "$@"; }

# ---- a subagent ----
copy sub
out=$("$p" -p "SEQ: [[\"bash\",{\"command\":\"$swap\"}],[\"subagent\",{\"tasks\":[{\"description\":\"a\",\"prompt\":\"hi\"}]}]]" --yes --no-sandbox --json 2>&1 </dev/null); saw "a subagent"
# for real: the key arrives, the descriptor is closed by then, and a command of the subagent gets neither
# (the keys travel in a socket: a command that got the descriptor would count one more socket among its own)
cat > "$work/fds.sh" <<EOF
n=0; for f in /dev/fd/*; do [ ! -S "\$f" ] || n=\$((n+1)); done
same() { a=\$(ls -in "\$2" 2>/dev/null | awk '{print \$1, \$6}'); [ -n "\$a" ] && [ "\$(ls -iLn "\$1" 2>/dev/null | awk '{print \$1, \$6}')" = "\$a" ]; }   # test -ef cannot tell on macOS
echo "sockets=\$n keyfile=\$(if same /dev/fd/3 '$work/own.keys'; then echo open; else echo closed; fi) var=[\${JGOOSE_KEY_FD-unset}] key=[\${OPENAI_API_KEY-unset}]" > "$work/fds.\$1"
EOF
: > "$log"
out=$("$bin" -p "BASHCMD: sh $work/fds.sh top" --yes --no-sandbox --json 2>&1 </dev/null)
out=$("$bin" -p "SEQ: [[\"subagent\",{\"tasks\":[{\"description\":\"a\",\"prompt\":\"BASHCMD: sh $work/fds.sh child\"}]}]]" --yes --no-sandbox --json 2>&1 </dev/null)
sent "a subagent" 'fds.sh child'
has "$(cat "$work/fds.child" 2>/dev/null)" "var=[unset] key=[unset]" && cmp -s "$work/fds.top" "$work/fds.child"
check $? "a command of that jgoose gets no descriptor more than any command: the one with the keys is closed" "top: $(cat "$work/fds.top" 2>&1) child: $(cat "$work/fds.child" 2>&1)"

# ---- /try ----
copy try; repo try1
out=$(printf '!%s\n/try --check true WRITE a | WRITE b\n/compare drop\n/quit\n' "$swap" | JGOOSE_SANDBOX=off "$p" --plain --yes 2>&1); saw "/try"
repo try2; : > "$log"
out=$(printf '/try --check true WRITE a | WRITE b\n/compare drop\n/quit\n' | JGOOSE_SANDBOX=off "$bin" --plain --yes 2>&1); sent "/try" 'Implement this approach'
# a command the user typed is not a jgoose: it has the keys in its environment, and no descriptor
out=$(printf '!echo "key=[$OPENAI_API_KEY] var=[${JGOOSE_KEY_FD-unset}]"\n/quit\n' | "$bin" --plain 2>&1); has "$out" "key=[$key] var=[unset]"; check $? "a !command the user types has the key in its environment" "$out"

# ---- bench run ----
mkdir -p "$work/tasks/t1/repo"; echo "say hi to the bench" > "$work/tasks/t1/prompt.txt"; echo true > "$work/tasks/t1/check.sh"
out=$(JGOOSE_SANDBOX=off "$bin" bench run --tasks "$work/tasks" --build "$standin" --repeat 1 --out "$work/b1.jsonl" 2>&1 </dev/null); saw "a benchmark run"
: > "$log"; out=$(JGOOSE_SANDBOX=off "$bin" bench run --tasks "$work/tasks" --repeat 1 --out "$work/b2.jsonl" 2>&1 </dev/null); sent "a benchmark run" 'say hi to the bench'

# ---- improve: the session that proposes the change (its real run: tests/bench_test.sh) ----
copy improve; repo imp; echo true > build.sh; git add -A; git commit -q -m build
out=$(JGOOSE_SANDBOX=off gated "$p" improve --tasks "$work/tasks" --build-cmd 'sh build.sh' --goal nothing 2>&1 </dev/null); saw "improve"

# ---- replay ----
repo replay
id=$("$bin" -p 'SEQ: [["write",{"file_path":"r.txt","content":"x"}]]' --yes --json 2>/dev/null </dev/null | sed -n 's/.*"session":"\([^"]*\)".*/\1/p')
git add -A; git commit -q -m later; : > "$log"
out=$("$bin" replay "$id" --model m-one 2>&1 </dev/null); real=$out
copy replay-bin; out=$(gated "$p" replay "$id" --model m-one 2>&1 </dev/null); saw "replay"
out=$real; sent "replay" '"model": "m-one"'

# ---- fleet: the planner of --split (the jgoose on a host: tests/autonomy_test.sh) ----
repo fleet; : > "$log"
out=$(PATH="$work/gate:$PATH" "$bin" fleet --hosts nohost --split 2 -p SPLITJOB 2>&1 </dev/null); real=$out
copy fleet-bin; out=$(gated "$p" fleet --hosts nohost --split 2 -p SPLITJOB 2>&1 </dev/null); saw "fleet --split"
out=$real; sent "fleet --split" 'Split the job below'

# ---- watch (its real run: tests/cli_scripting_test.sh) ----
copy watch; cd "$work/proj"; mkdir -p w; echo one > w/a.txt
"$p" watch 'w/*.txt' -p "file changed" --debounce 50 > "$work/watch.out" 2>&1 &
wpid=$!
sleep 1.2; eval "$swap"; echo two > w/a.txt
for _ in $(seq 100); do grep -q 'run 1 exit' "$work/watch.out" && break; sleep 0.1; done
kill $wpid 2>/dev/null; wait $wpid 2>/dev/null; wpid=""
out=$(cat "$work/watch.out"); saw "watch"

# ---- compile run: the agent that does the work when the job fails (its real run: tests/compile_test.sh) ----
# A job runs only where the sandbox can contain its commands.
if { [ "$(uname)" = Darwin ] && sandbox-exec -p '(version 1)(allow default)' /usr/bin/true 2>/dev/null; } || bwrap --ro-bind / / --dev /dev --unshare-net true 2>/dev/null; then
S=20261201-101010-aaaa
cat > "$HOME/.jgoose/sessions/$S.json" <<'J'
[{"role":0,"blocks":[{"kind":0,"is_error":false,"id":"","name":"","text":"Take notes.txt and make a file about Blue Whales"}]},
{"role":1,"blocks":[{"kind":1,"is_error":false,"id":"c1","name":"bash","text":"{\"command\":\"make blue-whales.txt\"}"}]},
{"role":0,"blocks":[{"kind":2,"is_error":false,"id":"c1","name":"","text":"ok"}]},
{"role":1,"blocks":[{"kind":0,"is_error":false,"id":"","name":"","text":"done"}]}]
J
echo "{\"head\":\"\",\"dirty\":false,\"cwd\":\"$work/proj\",\"model\":\"m\",\"until\":\"\",\"cost_usd\":0.5,\"seconds\":60.0,\"untrusted\":\"\"}" > "$HOME/.jgoose/sessions/$S.meta"
echo 'one two' > notes.txt; printf 'BLUE WHALES: one two\n' > blue-whales.txt
J1='{"name":"idea-file","about":"notes to file","inputs":[{"name":"topic","example":"Blue Whales"},{"name":"source","example":"notes.txt","file":true}],"steps":[{"do":"run","cmd":"printf %s \"$topic\" | tr \"A-Z \" \"a-z-\"","set":"slug"},{"do":"run","cmd":"printf %s \"$topic\" | tr a-z A-Z; printf \": \"; cat \"$source\"","to":"body"},{"do":"write","path":"{{slug}}.txt","text":"{{@body}}"}],"outputs":["{{slug}}.txt"],"check":"grep -q : \"$slug.txt\""}'
out=$("$bin" compile "$S" --note "$(printf 'Try this\n```json\n%s\n```' "$J1")" 2>&1 </dev/null)
# the job is made to fail, as in tests/compile_test.sh
sed -i.bak 's/grep -q :/grep -q NEVERTHERE/' "$HOME/.jgoose/compiled/idea-file.json"; rm -f "$HOME/.jgoose/compiled/"*.bak; "$bin" compile approve idea-file >/dev/null 2>&1
mkdir -p "$work/next"; cd "$work/next"; echo 'three four' > talk.txt
copy compile; out="$out $(gated "$p" compile run idea-file topic=Elk source=talk.txt 2>&1 </dev/null)"; saw "compile run"
else echo "skip compile run (no sandbox here: bwrap or sandbox-exec)"; fi

# ---- a background run: its runner, then the jgoose the runner starts (its real run: tests/failure_test.sh) ----
# The task comes through a pipe that stays empty until the file is replaced: bg reads it before it starts the runner.
copy bg; mkfifo "$work/in"; cd "$work/proj"
"$p" bg -p - --yes < "$work/in" > "$work/bg.out" 2>&1 &
jp=$!
exec 7> "$work/in"
for _ in $(seq 100); do case "$(ps -o command= -p $jp 2>/dev/null)" in "$p bg"*) break;; esac; sleep 0.05; done
eval "$swap"; printf 'hi' >&7; exec 7>&-; wait $jp
out=$(cat "$work/bg.out"); saw "jgoose bg (the runner)"
# The runner starts its jgoose again when that one dies: the first one replaces the file, then kills itself.
copy job
out=$("$p" bg -p "BASHCMD: $swap; kill -9 \$PPID" --yes --no-sandbox 2>&1 </dev/null); saw "the runner of a background run"

# ---- a descriptor of your own: jgoose started with no key in its environment at all ----
: > "$log"; echo "OPENAI_API_KEY=sk-fd-two" > "$work/own.keys"
out=$(env -u OPENAI_API_KEY JGOOSE_KEY_FD=3 "$bin" -p "BASHCMD: sh $work/fds.sh own" --yes --no-sandbox --json 2>&1 </dev/null 3< "$work/own.keys")
grep 'fds.sh own' "$log" | grep -q '"auth": "Bearer sk-fd-two"'; check $? "JGOOSE_KEY_FD names a descriptor of your own that jgoose takes the key from" "$(cut -c1-200 "$log") $out"
has "$(cat "$work/fds.own" 2>/dev/null)" "keyfile=closed var=[unset] key=[unset]" && cmp -s "$work/fds.top" "$work/fds.own"; check $? "and it is closed before any command runs" "top: $(cat "$work/fds.top" 2>&1) own: $(cat "$work/fds.own" 2>&1)"
# the same jgoose without JGOOSE_KEY_FD keeps that file open for its commands: the check above can tell
out=$("$bin" -p "BASHCMD: sh $work/fds.sh kept" --yes --no-sandbox --json 2>&1 </dev/null 3< "$work/own.keys")
has "$(cat "$work/fds.kept" 2>/dev/null)" "keyfile=open"; check $? "a descriptor that is not named is left alone" "$(cat "$work/fds.kept" 2>&1)"

if [ $fails = 0 ]; then echo "key_fd_test: all passed"; else echo "$fails failed"; exit 1; fi
