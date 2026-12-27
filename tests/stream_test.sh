#!/usr/bin/env bash
# e2e for live headless output: -p in a terminal, -p into a pipe, --json and --stream-json.
# Real ./jgoose against tests/fixtures/fake_provider.py. Run from repo root after `goose build jgoose.goose`.
set -u
. "$(dirname "$0")/fixtures/clean_env.sh"
root=$(pwd)
bin="$root/jgoose"
[ -x "$bin" ] || { echo "FAIL jgoose binary missing (goose build jgoose.goose)"; exit 1; }
work=$(mktemp -d)
source "$root/tests/fixtures/start_fake_provider.sh"
trap 'stop_fake_provider; rm -rf "$work"' EXIT
start_fake_provider "$work/requests.log" || exit 1

fails=0
check() { if [ "$1" = 0 ]; then echo "ok   $2"; else echo "FAIL $2"; [ $# -gt 2 ] && echo "  got: $3"; fails=$((fails+1)); fi; }
has() { case "$1" in *"$2"*) return 0;; *) return 1;; esac; }

export JGOOSE_HOME="$work/home" JGOOSE_PROVIDER=openai OPENAI_API_KEY=sk-test JGOOSE_BASE_URL="http://127.0.0.1:$port/v1" JGOOSE_MODEL=fake-model
unset ANTHROPIC_API_KEY OPENROUTER_API_KEY
mkdir -p "$work/proj" "$JGOOSE_HOME"
cd "$work/proj"

# timed.py tty|pipe CMD...: LIVE when "alpha" came clearly before "omega", else HELD; then the output
cat > "$work/timed.py" <<'EOF'
import os, pty, subprocess, sys, time
r, w = pty.openpty() if sys.argv[1] == "tty" else os.pipe()
p = subprocess.Popen(sys.argv[2:], stdin=subprocess.DEVNULL, stdout=w, stderr=subprocess.DEVNULL)
os.close(w)
buf, seen = b"", {}
while True:
    try:
        d = os.read(r, 65536)
    except OSError:  # Linux: the terminal was closed
        break
    if not d:
        break
    buf += d
    for word in (b"alpha", b"omega"):
        if word in buf:
            seen.setdefault(word, time.monotonic())
p.wait()
print("LIVE" if len(seen) == 2 and seen[b"omega"] - seen[b"alpha"] > 0.5 else "HELD")
sys.stdout.write(buf.decode().replace("\r\n", "\n"))
EOF

out=$(python3 "$work/timed.py" tty "$bin" -p SLOWTEXT)
[ "$out" = "$(printf 'LIVE\nalpha omega')" ]; check $? "-p in a terminal shows text as it arrives, once" "$out"
out=$(python3 "$work/timed.py" tty "$bin" -p NARRATE --yes --no-sandbox)
[ "$out" = "$(printf 'HELD\nlooking first\ndone writing')" ]; check $? "text before a tool call ends its line" "$out"
out=$(python3 "$work/timed.py" pipe "$bin" -p SLOWTEXT)
[ "$out" = "$(printf 'HELD\nalpha omega')" ]; check $? "-p into a pipe prints the answer at the end" "$out"
out=$("$bin" -p NARRATE --yes --no-sandbox 2>/dev/null </dev/null); [ "$out" = "done writing" ]; check $? "-p into a pipe prints only the final answer" "$out"
out=$("$bin" -p NARRATE --yes --no-sandbox --json 2>/dev/null </dev/null)
[ "$(printf '%s\n' "$out" | wc -l | tr -d ' ')" = 1 ] && has "$out" '{"result":"done writing"'; check $? "--json is still one object" "$out"

out=$(python3 "$work/timed.py" pipe "$bin" --stream-json -p SLOWTEXT)
has "$out" LIVE; check $? "--stream-json sends text as it arrives" "$out"
"$bin" --stream-json -p NARRATE --yes --no-sandbox > "$work/events" 2>/dev/null </dev/null; check $? "--stream-json exits 0"
python3 - "$work/events" <<'EOF'
import json, sys
ev = [json.loads(l) for l in open(sys.argv[1])]
assert ev[0]["type"] == "start" and ev[0]["session"] and ev[0]["model"] == "fake-model", ev[0]
kinds = [e["type"] for e in ev]
a, b = kinds.index("tool_start"), kinds.index("tool_end")
assert a < b, kinds
assert "".join(e["text"] for e in ev[:a] if e["type"] == "text") == "looking first", ev
assert ev[a]["name"] == "bash" and json.loads(ev[a]["input"]) == {"command": "true"}, ev[a]
assert ev[b]["name"] == "bash" and ev[b]["is_error"] is False, ev[b]
assert "".join(e["text"] for e in ev[b:] if e["type"] == "text") == "done writing", ev
assert kinds.count("result") == 1 and kinds[-1] == "result", kinds
assert ev[-1]["result"] == "done writing" and ev[-1]["is_error"] is False and ev[-1]["session"] == ev[0]["session"], ev[-1]
EOF
check $? "--stream-json events and final result" "$(cat "$work/events")"

# replies cut off at the output token limit: asked again from the start (retry), or continued (no retry)
"$bin" --stream-json -p "CUTOFF:both:20000" --yes --no-sandbox > "$work/restarted" 2>/dev/null </dev/null
python3 - "$work/restarted" <<'EOF'
import json, sys
ev = [json.loads(l) for l in open(sys.argv[1])]
kinds = [e["type"] for e in ev]
assert kinds.count("retry") == 1, kinds
r, t = kinds.index("retry"), kinds.index("tool_start")
text = lambda part: "".join(e["text"] for e in part if e["type"] == "text")
assert r < t and text(ev[:r]) == "looking first" and text(ev[r:t]) == "looking first", ev
assert ev[-1]["type"] == "result" and ev[-1]["result"] == "complete answer" and ev[-1]["is_error"] is False, ev[-1]
EOF
check $? "--stream-json sends retry when a reply starts again" "$(cat "$work/restarted")"
"$bin" --stream-json -p "CUTOFF:text:999999" --yes --no-sandbox > "$work/continued" 2>/dev/null </dev/null
python3 - "$work/continued" <<'EOF'
import json, sys
ev = [json.loads(l) for l in open(sys.argv[1])]
assert "retry" not in [e["type"] for e in ev], ev
assert "".join(e["text"] for e in ev if e["type"] == "text") == "first half, second half", ev
assert ev[-1]["type"] == "result" and ev[-1]["result"] == "first half, second half", ev[-1]
EOF
check $? "--stream-json sends no retry when a reply is continued" "$(cat "$work/continued")"

[ $fails = 0 ]
