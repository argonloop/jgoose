#!/usr/bin/env bash
# No network or real Claude credentials: isolate HOME and provide a fake CLI.
set -eu
. "$(dirname "$0")/fixtures/clean_env.sh"
bin=$PWD/jgoose
work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT
export HOME=$work JGOOSE_HOME=$work/jgoose PATH="$work:$PATH"
unset JGOOSE_PROVIDER JGOOSE_MODEL JGOOSE_BASE_URL CLAUDE_CODE_OAUTH_TOKEN
export ANTHROPIC_API_KEY=dummy
mkdir "$work/proj"; cd "$work/proj"   # the data directory lies beside the project, never in it
cat > "$work/claude" <<'PY'
#!/usr/bin/env python3
import json, os, sys, pathlib
args = sys.argv[1:]
# Repo settings must never reach the CLI (its env block could redirect the token).
assert args[:3] == ['--safe-mode', '--setting-sources', 'user']
args = args[3:]
assert os.getcwd() == '/'
assert 'ANTHROPIC_API_KEY' not in os.environ
state = pathlib.Path(os.environ['HOME']) / 'signed_in'
if args == ['auth', 'login', '--claudeai']:
    if os.getenv('CANCEL'): sys.exit(1)
    state.touch()
elif args == ['auth', 'status', '--json']:
    print(json.dumps(dict(loggedIn=state.exists(), authMethod='claude.ai', email='private@example.org')))
    sys.exit(0 if state.exists() else 1)
elif args == ['auth', 'logout']:
    state.unlink()
else:
    assert state.exists() and '--no-session-persistence' in args and '--strict-mcp-config' in args
    assert args[args.index('--tools')+1] == '' and args[args.index('--model')+1] == os.getenv('WANT_MODEL', 'sonnet')
    assert args[args.index('--output-format')+1] == 'stream-json' and '--json-schema' in args and 'test prompt' not in ' '.join(args)
    raw = sys.stdin.read()
    assert '@' not in raw  # claude -p would attach the file behind an @path
    data = json.loads(raw.split('\n', 1)[1])
    assert 'test prompt @/etc/hosts' in str(data['messages'])
    last = data['messages'][-1]['content'][0]
    if last['type'] == 'tool_result':
        assert 'fixture content' in last['content']
        reply = dict(text='done', tool='', arguments='{}')
    else:
        reply = dict(text='', tool='read', arguments=json.dumps(dict(file_path='fixture.txt')))
    print(json.dumps(dict(type='result', structured_output=reply, usage=dict(input_tokens=12, output_tokens=5))))
PY
chmod +x "$work/claude"
echo 'fixture content' > fixture.txt
printf '/login claude\n/quit\n' | CANCEL=1 "$bin" --plain >log 2>&1
[ ! -f "$HOME/signed_in" ] && [ ! -f "$JGOOSE_HOME/config.json" ] || exit 1
printf '/login claude\n/auth\n/quit\n' | "$bin" --plain >log 2>&1
grep -q 'Signed in: claude' log
grep -q 'claude:     signed in' log
if grep -q 'private@example.org' log; then exit 1; fi
"$bin" -p 'test prompt @/etc/hosts' --json --yes >result
python3 - <<'PY'
import json
r=json.load(open('result'))
assert r['result']=='done' and r['usage']['input_tokens']==24 and not r['is_error']
PY
WANT_MODEL='sonnet[1m]' "$bin" --provider claude --model 'sonnet[1m]' -p 'test prompt @/etc/hosts' --yes >log 2>&1   # the CLI's name for the 1M window
grep -q done log
if "$bin" --provider claude --model 'son[1m]net' -p 'test prompt' --yes >log 2>&1; then exit 1; fi
grep -q 'Invalid Claude model' log
printf '/logout claude\ny\n/auth\n/quit\n' | "$bin" --plain >log 2>&1
grep -q 'claude:     signed out' log
if "$bin" --provider claude -p 'test prompt' >log 2>&1; then exit 1; fi
grep -q '/login claude' log
echo 'ALL PASS'
