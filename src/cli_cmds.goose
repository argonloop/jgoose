// Scripting subcommands: `jgoose watch`, `jgoose hook`, `jgoose ssh`, `jgoose signal link`. OWNER: cli lane.
namespace clicmd;
import std;
import os;
import src.sys;
import src.mcp_rpc;
import src.gitinfo;
import src.update;

let HOOK_MARK = "# jgoose-hook: pre-commit";
let DEFAULT_HOOK_TASK = "Review this staged git diff (in <stdin>) for bugs, leaked secrets and broken code. Reply BLOCK on the first line followed by the reasons if this commit must not go in; otherwise reply OK on the first line with a one-line summary.";
let INSTALL_URL = "https://raw.githubusercontent.com/argonloop/jgoose/master/install.sh";

fn err(msg: const u8[:]) { ::write_stderr(str("jgoose: ", msg, "\n")); }

// Shell single-quote: abc -> 'abc', it's -> 'it'\''s'.
fn sq(out: u8[>..]&, s: const u8[:]) { mcprpc::shell_quote(out, s); }

// Runs a command line through /bin/sh with the terminal inherited (stdin/stdout/stderr). Returns exit code.
// The child gets no provider API keys: ssh, an installer and signal-cli have no use for them.
fn shell(cmd: const u8[:]) -> i32 { return sys::system(cmd); }

// Captures a command's stdout+stderr. Returns exit code.
fn capture(cmd: const u8[:], out: u8[>..]&) -> i32 { return sys::run(cmd, "", 120000, out); }

fn maybe_run() -> i32 {
    let a = ::args();
    guard a.len >= 2 else { return -1; }
    if a[1] == "watch" { return watch(a); }
    if a[1] == "hook" { return hook(a); }
    if a[1] == "ssh" { return ssh(a); }
    // Anything longer is a prompt that happens to start with "signal".
    if a[1] == "signal" && (a.len == 2 || (a.len == 3 && a[2] == "link")) { return signal_link(a.len == 3); }
    if a[1] == "update" {
        var rest: const u8[:][>..] = []; for i in 2..a.len { rest.push(a[i]); }
        if update::ours(rest) { return update::cli(rest); }
    }
    return -1;
}

fn self_path(out: u8[>..]&) { sys::self_exe(out); if out.len == 0 { out.append("jgoose"); } }

// ---- signal link ----
// Links signal-cli to the user's Signal account as a secondary device. The key directory is the one sig::start uses.
// The link URI grants access to the account: it goes to qrencode on stdin (printf is a shell builtin), so it is in no
// argument list, file or log. Phone numbers are not shown. signal-cli does not get the provider API keys.
let LINK_SCRIPT = """
    set -eu
    umask 077
    unset ANTHROPIC_API_KEY OPENAI_API_KEY OPENROUTER_API_KEY
    DIR="${JGOOSE_SIGNAL_DIR:-${JGOOSE_HOME:-$HOME/.jgoose}/signal}"
    for tool in signal-cli qrencode; do
        command -v "$tool" >/dev/null 2>&1 || { echo "jgoose: $tool is missing (brew install $tool)" >&2; exit 1; }
    done
    mkdir -p "$DIR"
    chmod 700 "$DIR"
    accounts() { signal-cli --config "$DIR" listAccounts 2>/dev/null | grep -c '+' || true; }
    if [ "$(accounts)" != 0 ]; then
        echo "Already linked. Type /signal on in a jgoose session."
        exit 0
    fi
    echo "This computer will be able to read new messages of the whole Signal account."
    echo "signal-cli makes its own TLS connections, and jgoose cannot enforce post-quantum key exchange for them."
    echo "Version 0.14.10 on macOS used classical key exchange when tested on 2026-12-30."
    echo "On your phone: Signal > Settings > Linked devices > Link new device, then scan this code."
    echo "Waiting for the code..."
    signal-cli --config "$DIR" link -n jgoose | while IFS= read -r line; do
        case "$line" in
            sgnl://*|tsdevice:*) printf '%s' "$line" | qrencode -t ANSIUTF8 ;;
        esac
    done
    if [ "$(accounts)" != 0 ]; then
        echo "Linked. Clear this terminal, then type /signal on in a jgoose session."
    else
        echo "jgoose: not linked (the code may have expired). Run jgoose signal link again." >&2
        exit 1
    fi
""";

fn signal_link(link: bool) -> i32 {
    guard link else { err("usage: jgoose signal link"); return 2; }
    guard sys::isatty(1) != 0 else { err("signal link: run this directly in a terminal, without a pipe or redirect"); return 1; }
    return shell(LINK_SCRIPT);
}

// ---- watch ----
fn watch<A>(argv: const A&) -> i32 {
    var globs:    u8[>..] = []; var task: u8[>..] = []; var extra: u8[>..] = [];
    var debounce: i64     = 300;
    var i = 2;
    while i < argv.len {
        let x = argv[i];
        let need = x == "-p" || x == "--debounce" || x == "--model" || x == "--provider" || x == "--mode";
        if need && i + 1 >= argv.len { err(str("missing value for ", x)); return 2; }
        if x == "-p" { task.clear(); task.append(argv[i + 1]); i += 2; }
        else if x == "--debounce" {
            let n, ok = parse_int(argv[i + 1]);
            guard ok && n >= 0 else { err("--debounce needs milliseconds"); return 2; }
            debounce = n; i += 2;
        }
        else if need { extra.push(' '); extra.append(x); extra.push(' '); sq(extra, argv[i + 1]); i += 2; }
        else if x == "--yes" || x == "-y" || x == "--json" { extra.push(' '); extra.append(x); i++; }
        else if x.len > 1 && x[0] == '-' { err(str("watch: unknown flag: ", x)); return 2; }
        else { globs.push(' '); globs.append(x); i++; }
    }
    guard globs.len > 0 && task.len > 0 else { err("usage: jgoose watch <glob>... -p <task> [--yes] [--debounce ms]"); return 2; }
    var tmp: u8[>..] = [];
    if !::env("TMPDIR", tmp) || tmp.len == 0 { tmp.clear(); tmp.append("/tmp"); }
    var stamp: u8[>..] = [];
    stamp.append(trim_end(tmp)); if stamp[stamp.len - 1] != '/' { stamp.push('/'); }
    stamp.append(str("jgoose-watch-", ::time_ns()));
    var qs: u8[>..] = []; sq(qs, stamp);
    var o:  u8[>..] = [];
    capture(str("touch ", qs), o);
    var exe: u8[>..] = []; self_path(exe);
    var run: u8[>..] = []; run.append("exec "); sq(run, exe); run.append(" -p "); sq(run, task); run.append(extra); run.append(" </dev/null");
    // globs are shell patterns, expanded by sh on each poll so new files count
    let probe = str("find", globs, " -newer ", qs, " -type f -print 2>/dev/null | grep -v '/\\.git/' | head -1");
    print(str("watching", globs, " (Ctrl+C stops)"));
    var n = 0;
    loop {
        ::sleep_ms(250);
        o.clear();
        capture(probe, o);
        guard trim(o).len > 0 else { continue; }
        var f: u8[>..] = []; f.append(trim(o));
        if debounce > 0 { ::sleep_ms(debounce); }
        o.clear(); capture(str("touch ", qs), o);
        n++;
        print(str("── run ", n, ": ", f, " changed ──"));
        ::flush_stdout();
        let rc = sys::system_keys(run);   // another jgoose
        print(str("── run ", n, " exit ", rc, " ──"));
        ::flush_stdout();
        if rc == 130 { break; }
    }
    ::delete_file(stamp);
    return 0;
}

// ---- hook ----
fn hook_script(out: u8[>..]&, exe: const u8[:], task: const u8[:]) {
    out.append("#!/bin/sh\n"); out.append(HOOK_MARK);
    out.append("\n# Installed by `jgoose hook install pre-commit`. Blocks the commit only when the reply starts with BLOCK.\n");
    // This git runs inside the user's own `git commit`, which says which index it is about: the environment stays as
    // it is. The diff is the plain one, whatever the repository's config says about diff programs and submodules.
    out.append(str("diff=$(GIT_NO_LAZY_FETCH=1 git ", gitinfo::DIFF, "--cached)\n[ -z \"$diff\" ] && exit 0\n"));
    out.append("out=$(printf '%s\\n' \"$diff\" | "); sq(out, exe); out.append(" -p "); sq(out, task); out.append(" 2>/dev/null)\n");
    out.append("rc=$?\n");
    // the verdict first: a review can say BLOCK and then end with an error (cut off, over budget)
    out.append("case \"$out\" in\n  BLOCK*) printf '%s\\n' \"$out\" >&2; exit 1;;\nesac\n");
    out.append("if [ $rc -ne 0 ]; then echo \"jgoose pre-commit: review failed (exit $rc), allowing commit\" >&2; exit 0; fi\n");
    out.append("printf '%s\\n' \"$out\"\nexit 0\n");
}

fn hook<A>(argv: const A&) -> i32 {
    var action: u8[>..] = []; var name: u8[>..] = []; var task: u8[>..] = []; var force = false;
    var i = 2;
    while i < argv.len {
        let x = argv[i];
        if x == "--task" { guard i + 1 < argv.len else { err("missing value for --task"); return 2; } task.append(argv[i + 1]); i += 2; }
        else if x == "--force" { force = true; i++; }
        else if action.len == 0 { action.append(x); i++; }
        else if name.len == 0 { name.append(x); i++; }
        else { err(str("hook: unexpected argument: ", x)); return 2; }
    }
    guard (action == "install" || action == "uninstall") && name == "pre-commit" else {
        err("usage: jgoose hook install pre-commit [--task \"...\"] [--force] | jgoose hook uninstall pre-commit"); return 2;
    }
    var dir: u8[>..] = [];
    // Not gitinfo::cmd: that one turns the hooks folder off, and this asks where it is. It reads config, no more.
    guard capture(str(sys::GIT, " rev-parse --git-path hooks 2>/dev/null"), dir) == 0 else { err("not inside a git repository"); return 1; }
    var path: u8[>..] = []; path.append(trim(dir)); path.append("/pre-commit");
    var old:  u8[>..] = [];
    // The hooks folder is where git says it is. What is in it came with the project: a link at pre-commit would take
    // the hook to a file of the link's choice, so it is not followed and not replaced.
    var hd: u8[>..] = []; if !sys::realpath(trim(dir), hd) { hd.append(trim(dir)); }
    let was = if ::is_dir(hd) { sys::at_read(hd, "pre-commit", old) } else { 0 };
    guard was != -1 else { err(str(path, " is a symbolic link, which jgoose does not follow or replace: remove it first")); return 1; }
    let exists = was != 0;
    let ours = exists && find(old, HOOK_MARK) >= 0;
    if action == "uninstall" {
        guard exists else { print("no pre-commit hook installed"); return 0; }
        guard ours || force else { err(str(path, " was not installed by jgoose (use --force to remove it)")); return 1; }
        sys::at_unlink(hd, "pre-commit");
        print(str("removed ", path));
        return 0;
    }
    guard !exists || ours || force else { err(str(path, " already exists and was not installed by jgoose (use --force to overwrite)")); return 1; }
    var o: u8[>..] = []; var qd: u8[>..] = []; sq(qd, trim(dir));
    capture(str("mkdir -p ", qd), o);
    var exe: u8[>..] = []; self_path(exe);
    var s:   u8[>..] = [];
    hook_script(s, exe, if task.len > 0 { task } else { DEFAULT_HOOK_TASK });
    hd.clear(); if !sys::realpath(trim(dir), hd) { hd.append(trim(dir)); }   // it may be new
    guard sys::at_write(hd, "pre-commit", s, 0) == 1 else { err(str("cannot write ", path)); return 1; }
    var qp: u8[>..] = []; sq(qp, path);
    o.clear(); capture(str("chmod +x ", qp), o);
    print(str("installed ", path, " (a reply starting with BLOCK stops the commit; skip once with git commit --no-verify)"));
    return 0;
}

// ---- ssh ----
// Normalizes `uname -sm` output ("Linux aarch64") to "linux-arm64".
fn platform(uname: const u8[:], out: u8[>..]&) {
    let t = trim(uname);
    let sp = find(t, " ");
    guard sp > 0 else { out.append(t); return; }
    let os = t[0..sp]; let m = trim(t[sp + 1..]);
    if os == "Darwin" { out.append("darwin"); } else if os == "Linux" { out.append("linux"); } else { out.append(os); }
    out.push('-');
    if m == "aarch64" || m == "arm64" { out.append("arm64"); }
    else if m == "x86_64" || m == "amd64" { out.append("x64"); }
    else { out.append(m); }
}

fn same_platform(local_uname: const u8[:], remote_uname: const u8[:]) -> bool {
    var a: u8[>..] = []; var b: u8[>..] = [];
    platform(local_uname, a); platform(remote_uname, b);
    return a.len > 0 && a == b;
}

let KEY_VARS = "ANTHROPIC_API_KEY,OPENAI_API_KEY,OPENROUTER_API_KEY";
// --forward-keys: a key is never part of a command line, here or on the host. The keys go through the stdin of a first
// ssh into a private file there, and the session takes them from that file. Fixed texts for the host's sh:
// KEY_STASH ($1: seconds) puts the "NAME=value" lines of stdin in a new file only the user can read and prints its
// name. The host owns the lifetime of that file, because this side can end in ways that run no code: a job of its own,
// with nothing of the connection open, looks once a second and is gone soon after the session took the file, or
// removes it after $1 seconds.
let KEY_STASH = "umask 077; d=\"$HOME/.jgoose\"; mkdir -p \"$d\" && f=$(mktemp \"$d/fwd.XXXXXXXX\") || exit 1; cat > \"$f\" || { rm -f \"$f\"; exit 1; }; (trap \"\" HUP; n=0; while [ -e \"$f\" ] && [ $n -lt \"$1\" ]; do sleep 1; n=$((n + 1)); done; rm -f \"$f\") < /dev/null > /dev/null 2>&1 & printf \"%s\\n\" \"${f##*/}\"";
// KEY_LOAD ($1: that name, then the arguments of jgoose) opens the file, deletes it before anything else, and becomes
// jgoose with the open file as JGOOSE_KEY_FD: jgoose takes the keys from it before its main() runs. They are in no
// environment on the host, where other programs of the user could read them while jgoose starts, and nothing in them
// is evaluated. A jgoose from before JGOOSE_KEY_FD would run without the keys: it is not started.
let KEY_LOAD = "f=\"$HOME/.jgoose/$1\"; shift; [ -f \"$f\" ] || { echo \"jgoose: the forwarded keys expired before the session started, nothing was started. Run the command again\" >&2; exit 1; }; exec 3< \"$f\" || exit 1; rm -f \"$f\"; LC_ALL=C grep -q JGOOSE_KEY_FD \"$HOME/.jgoose/bin/jgoose\" 3<&- || { echo \"jgoose: the jgoose on this host is too old to take forwarded keys, nothing was started. Update it there\" >&2; exit 1; }; JGOOSE_KEY_FD=3; export JGOOSE_KEY_FD; exec \"$HOME/.jgoose/bin/jgoose\" \"$@\"";
let KEY_DROP = "rm \"$HOME/.jgoose/$1\"";   // fails if the file is gone: the session took it, or it expired
// How long the host keeps a key file no session took. Long enough for a slow login on the second connection (a
// passphrase, a key to touch, a jump host), short enough that keys nobody came for are not lying there for long:
// a session that comes later is told that they expired, and the command is run again.
let KEY_TTL_S: i64 = 300;

// JGOOSE_SSH_KEY_TTL (seconds) is for the tests. It can only shorten the time. knob: its value, "" if unset.
fn key_ttl(knob: const u8[:]) -> i64 {
    let n, ok = parse_int(trim(knob));
    return if ok && n >= 1 && n < KEY_TTL_S { n } else { KEY_TTL_S };
}

// The host's login shell can be any shell: the texts above run in sh.
fn remote_sh(script: const u8[:]) -> u8[>..] {
    var r: u8[>..] = []; r.append("exec sh -c "); sq(r, script);
    return r;
}

// Is s a name KEY_STASH can print? It comes from the host: only what mktemp makes of "fwd.XXXXXXXX" gets near a shell.
fn key_file_name(s: const u8[:]) -> bool {
    guard s.len == 12 && starts_with(s, "fwd.") else { return false; }
    for c in s[4..] {
        guard (c >= 'a' && c <= 'z') || (c >= 'A' && c <= 'Z') || (c >= '0' && c <= '9') else { return false; }
    }
    return true;
}

// The first connection of --forward-keys. keys: "NAME=value\n" lines. name: the file in ~/.jgoose on host that holds them now.
fn stash_keys(host: const u8[:], keys: const u8[:], name: u8[>..]&) -> bool {
    var knob: u8[>..] = []; ::env("JGOOSE_SSH_KEY_TTL", knob);
    var c:    u8[>..] = []; c.append("exec ssh -o BatchMode=yes "); sq(c, host); c.push(' '); sq(c, str(remote_sh(KEY_STASH), " sh ", key_ttl(knob)));
    let h = sys::proc_open(c, "", 1);   // without the keys in its environment, like every ssh here
    guard h >= 0 else { err("cannot start ssh"); return false; }
    let sent = sys::proc_write(h, keys); sys::proc_close_stdin(h);
    var o: u8[>..] = [];
    while sys::proc_read(h, 200, o) == 1 {}
    let code = sys::proc_exit_code(h); sys::proc_close(h);
    guard sent == 0 && code == 0 else { err(str("cannot send the keys to ", host, ", nothing was started: ", trim(o))); return false; }
    each_split(o, '\n') { if key_file_name(it) { name.clear(); name.append(it); } };   // ssh may print lines of its own
    guard name.len > 0 else {
        err(str("unexpected answer from ", host, " when it stored the keys, nothing was started. A file ~/.jgoose/fwd.* there may hold them: remove it"));
        return false;
    }
    return true;
}

// The session did not end well: a key file that is still there means it never started (its ssh was killed, or failed
// before the host ran anything). One try to remove it now, not when the host does. A session that ran has deleted the
// file, whatever its exit code: nothing to say then. lost: ssh's own error code, 255, so the host may be out of reach.
fn drop_keys(host: const u8[:], name: const u8[:], lost: bool) {
    var r = remote_sh(KEY_DROP); r.append(" sh "); sq(r, name);
    var c: u8[>..] = []; c.append("ssh -o BatchMode=yes -o ConnectTimeout=10 "); sq(c, host); c.push(' '); sq(c, r);
    var o: u8[>..] = [];
    let code = capture(c, o);
    if code == 0 { err(str("the session did not start; removed the key file from ", host)); }
    else if lost && code == 255 { err(str(host, " cannot be reached. If the session never started, your keys may still be in ~/.jgoose/", name, " there: ", host, " removes that file ", KEY_TTL_S / 60, " minutes after it got them, or remove it yourself")); }
}

// The final interactive command: ssh -t host '~/.jgoose/bin/jgoose args...'. keyfile: the name stash_keys gave, "" without keys.
fn ssh_command<A>(out: u8[>..]&, host: const u8[:], args: const A&, from: i64, keyfile: const u8[:]) {
    var remote: u8[>..] = [];
    if keyfile.len > 0 { remote.append(remote_sh(KEY_LOAD)); remote.append(" sh "); sq(remote, keyfile); }
    else { remote.append("$HOME/.jgoose/bin/jgoose"); }
    var i = from;
    while i < args.len { remote.push(' '); sq(remote, args[i]); i++; }
    out.append("ssh -t "); sq(out, host); out.push(' '); sq(out, remote);
}

fn sha_cmd(path: const u8[:]) -> u8[>..] {
    return str("(sha256sum ", path, " 2>/dev/null || shasum -a 256 ", path, " 2>/dev/null) | cut -d' ' -f1");
}

// Makes sure host runs this jgoose: copies the binary (same OS and CPU) or installs it.
fn ensure_remote(host: const u8[:]) -> bool {
    var qh: u8[>..] = []; sq(qh, host);
    let pre = str("ssh -o BatchMode=yes ", qh, " ");
    var ru: u8[>..] = [];
    guard capture(str(pre, "uname -sm"), ru) == 0 else { err(str("cannot reach ", host, " non-interactively: ", trim(ru))); return false; }
    var lu: u8[>..] = []; sys::uname_sm(lu);
    if same_platform(lu, ru) {
        var exe: u8[>..] = []; self_path(exe);
        var qe:  u8[>..] = []; sq(qe, exe);
        var ls:  u8[>..] = []; capture(sha_cmd(qe), ls);
        var rs:  u8[>..] = []; var rq: u8[>..] = []; sq(rq, sha_cmd("$HOME/.jgoose/bin/jgoose"));
        capture(str(pre, rq), rs);
        if trim(ls).len == 0 || trim(ls) != trim(rs) {
            ::write_stderr(str("jgoose: copying ", exe, " to ", host, ":~/.jgoose/bin/jgoose\n"));
            var o: u8[>..] = [];
            guard capture(str(pre, "'mkdir -p $HOME/.jgoose/bin'"), o) == 0 else { err(str("mkdir failed: ", trim(o))); return false; }
            o.clear();
            var dst: u8[>..] = []; sq(dst, str(host, ":.jgoose/bin/jgoose"));
            guard capture(str("scp -q -o BatchMode=yes ", qe, " ", dst), o) == 0 else { err(str("scp failed: ", trim(o))); return false; }
            o.clear(); capture(str(pre, "'chmod +x $HOME/.jgoose/bin/jgoose'"), o);
        }
    } else {
        var o: u8[>..] = [];
        if capture(str(pre, "'test -x $HOME/.jgoose/bin/jgoose'"), o) != 0 {
            ::write_stderr(str("jgoose: ", host, " is ", trim(ru), ", installing with install.sh\n"));
            var cmd: u8[>..] = []; sq(cmd, str("curl -fsSL ", INSTALL_URL, " | JGOOSE_INSTALL_DIR=$HOME/.jgoose/bin sh"));
            guard shell(str(pre, cmd)) == 0 else { err("remote install failed"); return false; }
        }
    }
    return true;
}

fn ssh<A>(argv: const A&) -> i32 {
    var host: u8[>..] = []; var fwd = false;
    var i = 2;
    while i < argv.len && host.len == 0 {
        if argv[i] == "--forward-keys" { fwd = true; } else { host.append(argv[i]); }
        i++;
    }
    guard host.len > 0 else { err("usage: jgoose ssh [--forward-keys] <host> [jgoose args...]"); return 2; }
    guard ensure_remote(host) else { return 1; }
    var name: u8[>..] = [];
    if fwd {
        var keys: u8[>..] = [];
        each_split(KEY_VARS, ',') {
            var v: u8[>..] = [];
            if ::env(it, v) && v.len > 0 {
                if find(v, "\n") >= 0 { err(str(it, " has a line break in it and is not forwarded")); }
                else { keys.append(it); keys.push('='); keys.append(v); keys.push('\n'); }
            }
        };
        ::write_stderr(str("jgoose: warning: forwarding API keys over ssh: ", host, " gets them (the jgoose it runs takes them from a private file in ~/.jgoose there, which is gone once the session starts, ", KEY_TTL_S / 60, " minutes at most)\n"));
        guard keys.len == 0 || stash_keys(host, keys, name) else { return 1; }
    }
    var cmd: u8[>..] = [];
    ssh_command(cmd, host, argv, i, name);
    let code = shell(cmd);
    if name.len > 0 && code != 0 { drop_keys(host, name, code == 255); }
    return code;
}
