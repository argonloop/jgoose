#!/usr/bin/env bash
# e2e for live text from the claude provider. No network or real credentials: a fake Claude CLI sends stream-json.
set -u
. "$(dirname "$0")/fixtures/clean_env.sh"
bin=$PWD/jgoose
[ -x "$bin" ] || { echo "FAIL jgoose binary missing (goose build jgoose.goose)"; exit 1; }
work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT
mkdir -p "$work/bin" "$work/home" "$work/proj"
echo 'fixture content' > "$work/proj/fixture.txt"
cat > "$work/bin/claude" <<'PY'
#!/usr/bin/env python3
import json, os, sys, time
args = sys.argv[1:]
if args[-3:] == ['auth', 'status', '--json']:
    print(json.dumps(dict(loggedIn=True, authMethod='claude.ai')))
    sys.exit(0)
assert args[args.index('--output-format') + 1] == 'stream-json'
assert '--include-partial-messages' in args and '--json-schema' in args
case = os.environ['CASE']
data = json.loads(sys.stdin.read().split(chr(10), 1)[1])
after_tool = data['messages'][-1]['content'][0]['type'] == 'tool_result'
TEXT = os.environ['TEXT']

def send(**o):
    print(json.dumps(o), flush=True)

def event(**e):
    send(type='stream_event', event=e, parent_tool_use_id=None)

def block(js, pause=''):  # 3 characters per piece, so escapes are split
    event(type='content_block_start', index=1, content_block=dict(type='tool_use', id='t', name='StructuredOutput', input={}))
    sent = ''
    for i in range(0, len(js), 3):
        sent += js[i:i + 3]
        event(type='content_block_delta', index=1, delta=dict(type='input_json_delta', partial_json=js[i:i + 3]))
        if pause and pause in sent:
            time.sleep(1)
            pause = ''
    event(type='content_block_stop', index=1)

def result(reply, error=False):
    send(type='result', is_error=error, structured_output=reply, usage=dict(input_tokens=12, output_tokens=5), total_cost_usd=0.25)

send(type='system', subtype='init')
event(type='content_block_start', index=0, content_block=dict(type='thinking'))
event(type='content_block_delta', index=0, delta=dict(type='thinking_delta', thinking=''))
event(type='content_block_stop', index=0)
reply = dict(text=TEXT, tool='', arguments='{}')
if case == 'tool' and not after_tool:
    reply = dict(text='reading first', tool='read', arguments=json.dumps(dict(file_path='fixture.txt')))
    block(json.dumps(reply))
elif case == 'tool':
    assert 'fixture content' in str(data['messages'][-1])
    block(json.dumps(reply))
elif case == 'twice':
    block(json.dumps(dict(reply, text='first try')))
    block(json.dumps(reply))
elif case == 'order':
    block(json.dumps(dict(tool='', arguments='{}', text=TEXT)))
elif case == 'aside':
    event(type='content_block_start', index=1, content_block=dict(type='text', text=''))
    event(type='content_block_delta', index=1, delta=dict(type='text_delta', text='not the answer'))
    event(type='content_block_stop', index=1)
    block(json.dumps(reply))
elif case == 'error':
    block(json.dumps(reply)[:20])
    result(None, True)
    sys.exit(1)
else:
    block(json.dumps(reply), 'alpha')
result(reply)
PY
chmod +x "$work/bin/claude"
python3 - "$bin" "$work" <<'PY'
import json, os, pty, subprocess, sys, time
bin, work = sys.argv[1:]
TEXT = 'alpha "q" ' + chr(92) + ' ' + chr(0x1F600) + chr(10) + 'omega'
env = {k: v for k, v in os.environ.items() if not k.startswith(('JGOOSE_', 'CLAUDE_'))}
env.update(HOME=work + '/home', JGOOSE_HOME=work + '/home/jgoose', PATH=work + '/bin:' + env['PATH'], TEXT=TEXT)
fails = 0

def run(case, *flags, tty=False, marks=(b'alpha', b'omega')):  # live: the first mark came clearly before the second
    r, w = pty.openpty() if tty else os.pipe()
    p = subprocess.Popen([bin, '--provider', 'claude', '-p', 'hello', '--yes', '--no-sandbox', *flags], cwd=work + '/proj',
                         env=dict(env, CASE=case), stdin=subprocess.DEVNULL, stdout=w, stderr=subprocess.DEVNULL)
    os.close(w)
    out, seen = b'', {}
    while True:
        try:
            d = os.read(r, 65536)
        except OSError:  # Linux: the terminal was closed
            break
        if not d:
            break
        out += d
        for word in marks:
            if word in out:
                seen.setdefault(word, time.monotonic())
    code = p.wait()
    live = len(seen) == 2 and seen[marks[1]] - seen[marks[0]] > 0.5
    return code, live, out.decode().replace('\r\n', '\n')

def check(ok, name, got):
    global fails
    print(('ok   ' if ok else 'FAIL ') + name)
    if not ok:
        fails += 1
        print('  got:', repr(got)[:1500])

def events(case):
    # a word can be split between two events, so time the events
    code, live, out = run(case, '--stream-json', marks=(b'"type":"text"', b'"type":"result"'))
    return code, live, [json.loads(l) for l in out.splitlines()]

def text(ev):
    return ''.join(e['text'] for e in ev if e['type'] == 'text')

got = run('plain', tty=True)
check(got == (0, True, TEXT + '\n'), '-p in a terminal shows the text live, once', got)
got = run('plain')
check(got == (0, False, TEXT + '\n'), '-p into a pipe prints the answer at the end', got)
code, live, out = run('plain', '--json')
r = json.loads(out)
check(code == 0 and not live and r['result'] == TEXT and r['usage'] == dict(input_tokens=12, output_tokens=5) and r['cost_usd'] == 0.25,
      '--json keeps result, usage and cost', out)
code, live, ev = events('plain')
check(code == 0 and live and text(ev) == TEXT and ev[-1]['result'] == TEXT and all(e['type'] != 'retry' for e in ev),
      '--stream-json sends split escapes correctly', ev)
code, _, ev = events('tool')
kinds = [e['type'] for e in ev]
a = kinds.index('tool_start') if 'tool_start' in kinds else 0
check(code == 0 and a > 0 and text(ev[:a]) == 'reading first' and text(ev[a:]) == TEXT and ev[a]['name'] == 'read',
      'a tool request is not shown as text, and runs', ev)
code, _, ev = events('twice')
kinds = [e['type'] for e in ev]
a = kinds.index('retry') if 'retry' in kinds else 0
check(code == 0 and kinds.count('retry') == 1 and text(ev[:a]) == 'first try' and text(ev[a:]) == TEXT and ev[-1]['result'] == TEXT,
      'an answer that starts again sends retry', ev)
for case, name in (('order', 'text that is not the first field still arrives once'), ('aside', 'text outside the structured answer is not shown')):
    code, _, ev = events(case)
    check(code == 0 and text(ev) == TEXT and all(e['type'] != 'retry' for e in ev), name, ev)
code, _, ev = events('error')
check(code != 0 and ev[-1]['type'] == 'result' and ev[-1]['is_error'] is True, 'a failed CLI run is an error', ev)
sys.exit(1 if fails else 0)
PY
