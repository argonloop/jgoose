#!/usr/bin/env bash
# e2e for smaller requests: MCP tools loaded on demand, a stable request start, and prompt cache marks (offline).
# Real ./jgoose against tests/fixtures/fake_provider.py. Run from repo root after `goose build jgoose.goose`.
set -u
. "$(dirname "$0")/fixtures/clean_env.sh"
root=$(pwd)
bin="$root/jgoose"
[ -x "$bin" ] || { echo "FAIL jgoose binary missing (goose build jgoose.goose)"; exit 1; }
work=$(mktemp -d)
source "$root/tests/fixtures/start_fake_provider.sh"
trap 'stop_fake_provider; rm -rf "$work"' EXIT
log="$work/requests.log"
start_fake_provider "$log" || exit 1

fails=0
check() { if [ "$1" = 0 ]; then echo "ok   $2"; else echo "FAIL $2"; [ $# -gt 2 ] && echo "  got: ${3:0:600}"; fails=$((fails+1)); fi; }
has() { case "$1" in *"$2"*) return 0;; *) return 1;; esac; }
hasnt() { ! has "$1" "$2"; }
req() { grep '"body"' "$log" | grep -v '"get"' | sed -n "$1p"; }          # request number $1 since the last reset
tools_of() { req "$1" | sed 's/.*"tools": \(\[.*\]\), "messages": .*/\1/'; }
system_of() { req "$1" | sed 's/.*"role": "system", "content": \("[^"\\]*\(\\.[^"\\]*\)*"\).*/\1/'; }

export JGOOSE_HOME="$work/home" JGOOSE_PROVIDER=openai OPENAI_API_KEY=sk-test JGOOSE_BASE_URL="http://127.0.0.1:$port/v1" JGOOSE_MODEL=fake-model
unset ANTHROPIC_API_KEY OPENROUTER_API_KEY JGOOSE_TOOLS JGOOSE_PROMPT_CACHE
mkdir -p "$work/proj" "$JGOOSE_HOME"
cd "$work/proj"
printf '{"mcpServers":{"fx":{"command":"python3","args":["%s/tests/fixtures/mcp_server.py"]}}}' "$root" > "$JGOOSE_HOME/mcp.json"

# ---- small MCP setups are unchanged ----
: > "$log"; "$bin" -p hi >/dev/null 2>&1 </dev/null
t=$(tools_of 1); has "$t" '"mcp__fx__echo"' && hasnt "$t" load_tools; check $? "a small tool set is sent whole" "$t"

# ---- on demand ----
export JGOOSE_TOOLS=lazy
: > "$log"
out=$("$bin" --yes -p 'SEQ: [["read", {"file_path": "none"}], ["load_tools", {"server": "fx"}], ["mcp__fx__echo", {"text": "hey"}]]' 2>/dev/null </dev/null)
has "$out" "echo: hey"; check $? "a loaded tool runs in the same turn" "$out"
t1=$(tools_of 1); t2=$(tools_of 2); t3=$(tools_of 3); t4=$(tools_of 4)
has "$t1" '"load_tools"' && has "$t1" "fx (2 tools): echo, add" && hasnt "$t1" '"mcp__fx__echo"'; check $? "first request lists the server without its tools" "$t1"
[ -n "$t1" ] && [ "$t1" = "$t2" ]; check $? "nothing loaded: tool list unchanged"
has "$t3" '"mcp__fx__echo"' && has "$t3" '"mcp__fx__add"'; check $? "the next request has the server's tools" "$t3"
[ "${t3#"${t1%]}"}" != "$t3" ]; check $? "loading appends and changes nothing before it"
[ "$t3" = "$t4" ]; check $? "tool list stable after loading"
s1=$(system_of 1); [ -n "$s1" ] && [ "$s1" = "$(system_of 4)" ]; check $? "system prompt unchanged within a turn" "$s1"
printf '%s' "$s1" | grep -Eq 'Date: [0-9]{4}-[0-9]{2}-[0-9]{2}\\n'; check $? "system prompt has the date and no clock" "$s1"

id=$("$bin" --sessions 2>/dev/null | grep -oE '[0-9]{8}-[0-9]{6}-[0-9a-f]+' | while read -r i; do grep -l load_tools "$JGOOSE_HOME"/sessions/"$i"* >/dev/null 2>&1 && echo "$i" && break; done)
: > "$log"; "$bin" --resume "$id" --yes -p again >/dev/null 2>&1 </dev/null
[ "$(tools_of 1)" = "$t3" ]; check $? "a resumed session has its servers loaded" "id=$id $(tools_of 1)"

: > "$log"
out=$("$bin" --yes -p 'SEQ: [["mcp__fx__echo", {"text": "a"}], ["mcp__fx__echo", {"text": "b"}]]' 2>/dev/null </dev/null)
has "$(req 2)" "nothing was run" && has "$out" "echo: b"; check $? "a call to an unloaded tool loads it, the second call runs" "$out"

: > "$log"
out=$("$bin" -p 'SEQ: [["load_tools", {"server": "fx"}], ["mcp__fx__echo", {"text": "x"}]]' 2>&1 </dev/null)
hasnt "$out" "echo: x"; check $? "a loaded tool still needs approval" "$out"
JGOOSE_TOOLS=all; : > "$log"; "$bin" -p hi >/dev/null 2>&1 </dev/null
hasnt "$(tools_of 1)" load_tools; check $? "JGOOSE_TOOLS=all sends every tool"

# ---- prompt cache marks (Anthropic) ----
export JGOOSE_PROVIDER=anthropic ANTHROPIC_API_KEY=sk-ant-test JGOOSE_BASE_URL="http://127.0.0.1:$port"
: > "$log"; "$bin" -p hi >/dev/null 2>&1 </dev/null
[ "$(req 1 | grep -o '"cache_control"' | wc -l | tr -d ' ')" = 2 ]; check $? "Anthropic request marks the prompt and the message" "$(req 1)"
: > "$log"; JGOOSE_PROMPT_CACHE=0 "$bin" -p hi >/dev/null 2>&1 </dev/null
hasnt "$(req 1)" cache_control && [ -n "$(req 1)" ]; check $? "JGOOSE_PROMPT_CACHE=0 turns caching off"

[ "$fails" = 0 ] && echo "small_requests_test: all passed"
[ "$fails" = 0 ]
