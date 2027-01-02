// How the provider API keys reach a child (native/shim.h): another jgoose gets them over a descriptor and has none in
// its environment, a command the user typed has them in its environment, every other child has none. And the start of
// a process: the keys are gone from what the system shows of it before main() runs, and the descriptor is read and closed.
import std;
import os;
import src.sys;

var ok = true;
fn check(cond: bool, name: const u8[:], got: const u8[:]) {
    if cond { print("ok   ", name); } else { print("FAIL ", name, "\n  got: ", got); ok = false; }
}

// How many of the descriptors a command has open are sockets. The keys travel in a socket, and a command has no other.
let SOCKETS = "n=0; for f in /dev/fd/*; do [ ! -S \"$f\" ] || n=$((n+1)); done; echo $n";
// Is descriptor 3 of a command the file $1 (same number and size)? Not whether 3 is open: what starts a command may
// use that number itself. `test -ef` cannot tell: on macOS /dev/fd is a device of its own.
let HOLDS3 = "f() { if [ \"$(ls -iLn /dev/fd/3 2>/dev/null | awk '{print $1, $6}')\" = \"$(ls -in \"$1\" | awk '{print $1, $6}')\" ]; then echo open; else echo closed; fi; }; f";
fn sockets() -> i64 {
    var o: u8[>..] = [];
    sys::run(SOCKETS, "", 10000, o);
    let n, _ok = parse_int(trim(o));
    return n;
}

// Started by the test itself as `<test> child`, the way jgoose starts a jgoose: what main() finds.
fn child() {
    var o: u8[>..] = [];
    for k in ["OPENAI_API_KEY", "ANTHROPIC_AUTH_TOKEN", "OPENROUTER_API_KEY", "JGOOSE_KEY_FD"] {
        var v: u8[>..] = [];
        o.append(str(k, "=[", if ::env(k, v) { v[..] } else { "unset" }, "] "));
    }
    o.append(str("sockets=", sockets()));
    print(o);
}

// Started by the test itself with a key in its environment: can a command read it from what the system shows of this
// process? The same look as tests/failure_test.sh takes at jgoose. Nothing here has asked for the keys to be hidden.
fn startup() {
    var o: u8[>..] = [];
    let me = sys::getpid();
    sys::run(str("if [ -d /proc/self ]; then tr '\\0' '\\n' < /proc/", me, "/environ; else ps eww -o command= -p ", me, "; fi 2>&1 | grep -c 'sk-[s]tart-mark'"), "", 10000, o);
    print("found=", trim(o));
}

fn main() {
    let a = ::args();
    if a.len > 1 && a[1] == "child" { child(); return; }
    if a.len > 1 && a[1] == "startup" { startup(); return; }
    if a.len > 2 && a[1] == "holds3" {   // does a command this process runs have the file a[2] as descriptor 3?
        var o3: u8[>..] = [];
        sys::run(str(HOLDS3, " '", a[2], "'"), "", 10000, o3);
        print(trim(o3));
        return;
    }
    var home: u8[>..] = []; ::env("JGOOSE_HOME", home);
    guard home.len > 0 else { print("FAIL JGOOSE_HOME is not set"); exit(1); }
    ::make_dir(home);
    for k in ["ANTHROPIC_API_KEY", "OPENAI_API_KEY", "OPENROUTER_API_KEY", "ANTHROPIC_AUTH_TOKEN", "JGOOSE_KEEP_KEYS"] { sys::setenv(k, ""); }
    // A stand-in for jgoose: the provider keys in its environment, and the lines on the descriptor it was told of.
    let standin = str(home, "/standin");
    ::write_file(standin, "#!/usr/bin/env bash\ne=$(compgen -e | grep -xE 'ANTHROPIC_API_KEY|OPENAI_API_KEY|OPENROUTER_API_KEY|ANTHROPIC_AUTH_TOKEN' | sort | tr '\\n' ' ')\nf=; [ -z \"${JGOOSE_KEY_FD:-}\" ] || f=$(cat <&\"$JGOOSE_KEY_FD\" | sort | tr '\\n' ' ')\necho \"env=[$e] fd=[$f]\"\n");
    var o: u8[>..] = [];
    sys::run(str("chmod +x ", standin), "", 10000, o);
    let s0 = sockets();

    // no key is set: nothing is handed over, and no descriptor is named
    o.clear(); sys::run_keys(str(standin, "; echo \"var=[${JGOOSE_KEY_FD-unset}]\""), "", 10000, o);
    check(trim(o) == "env=[] fd=[]\nvar=[unset]", "without keys, another jgoose is told of no descriptor", o);

    sys::setenv("OPENAI_API_KEY", "sk-unit-one"); sys::setenv("ANTHROPIC_AUTH_TOKEN", "tok unit 'two' $HOME");
    let by_fd = "env=[] fd=[ANTHROPIC_AUTH_TOKEN=tok unit 'two' $HOME OPENAI_API_KEY=sk-unit-one ]";
    o.clear(); sys::run_keys(standin, "", 10000, o);
    check(trim(o) == by_fd, "run_keys: the keys are on the descriptor, not in the environment", o);
    o.clear();
    let h = sys::proc_open_keys(standin, "", 1);
    while sys::proc_read(h, 100, o) == 1 {}
    sys::proc_close(h);
    check(trim(o) == by_fd, "proc_open_keys: the same", o);
    let f = str(home, "/system.out");
    sys::system_keys(str(standin, " > ", f));
    o.clear(); ::read_file(f, o);
    check(trim(o) == by_fd, "system_keys: the same", o);
    let log = str(home, "/detached.log");
    ::delete_file(log);
    let pid = sys::spawn_detached(standin, home, log);
    var n = 0;
    o.clear();
    while n < 100 && o.len == 0 { ::sleep_ms(50); ::read_file(log, o); n++; }
    check(pid > 0 && trim(o) == by_fd, "spawn_detached: the same", o);
    sys::setenv("JGOOSE_KEEP_KEYS", "1");
    o.clear(); sys::run_keys(standin, "", 10000, o);
    check(trim(o) == by_fd, "JGOOSE_KEEP_KEYS=1 does not put them in the environment of another jgoose", o);
    sys::setenv("JGOOSE_KEEP_KEYS", "");

    // a command the user typed, and every other command
    o.clear(); sys::run_user(standin, "", 10000, o);
    check(trim(o) == "env=[ANTHROPIC_AUTH_TOKEN OPENAI_API_KEY ] fd=[]", "run_user: the keys are in the environment, and there is no descriptor", o);
    o.clear(); sys::run(standin, "", 10000, o);
    check(trim(o) == "env=[] fd=[]", "run: neither", o);

    // a child that does not close the descriptor passes it on to what it starts; this process keeps no end of it
    o.clear(); sys::run_keys(SOCKETS, "", 10000, o);
    check(trim(o) == str(s0 + 1), "the descriptor is a socket, open in the child until it closes it", str(o, "before: ", s0));
    check(sockets() == s0, "none is left open here, or handed to a later command", str(sockets(), " before: ", s0));
    // Linux only: another program of the user can open a file or a pipe of a process through /proc/PID/fd, a socket not
    if ::is_dir("/proc/self/fd") {
        let via = "if cat /proc/$$/fd/$N > /dev/null 2>&1; then echo opened; else echo refused; fi";
        o.clear(); sys::run(str("N=3; ", via, " 3< ", standin), "", 10000, o);
        let file = str(trim(o));
        o.clear(); sys::run_keys(str("N=$JGOOSE_KEY_FD; ", via), "", 10000, o);
        check(file == "opened" && trim(o) == "refused", "the descriptor cannot be opened through /proc/PID/fd, as a file can", str("file: ", file, " keys: ", o));
    }

    // the other side: a program with the shim takes the keys before main(), closes the descriptor and forgets its number
    var me: u8[>..] = []; sys::self_exe(me);
    o.clear(); sys::run_keys(str("exec '", me, "' child"), "", 20000, o);
    check(trim(o) == str("OPENAI_API_KEY=[sk-unit-one] ANTHROPIC_AUTH_TOKEN=[tok unit 'two' $HOME] OPENROUTER_API_KEY=[unset] JGOOSE_KEY_FD=[unset] sockets=", s0),
          "a child finds the keys that were set, and only those; the descriptor is closed and not passed on", o);
    // other names on the descriptor are not taken
    let lines = str(home, "/lines");
    ::write_file(lines, "OPENAI_API_KEY=sk-from-file\nJGOOSE_KEY_FD=7\nPATH=/nowhere\nOPENROUTER_API_KEY=sk-router\n");
    o.clear(); sys::run(str("JGOOSE_KEY_FD=3 exec '", me, "' child 3< ", lines), "", 20000, o);
    check(trim(o) == str("OPENAI_API_KEY=[sk-from-file] ANTHROPIC_AUTH_TOKEN=[unset] OPENROUTER_API_KEY=[sk-router] JGOOSE_KEY_FD=[unset] sockets=", s0) && find(o, "/nowhere") < 0,
          "a descriptor of your own works the same, and only provider keys are taken from it", o);
    // ... and is closed: a command of that child does not have the file, as a command of a program that keeps it has
    o.clear(); sys::run(str("exec '", me, "' holds3 '", lines, "' 3< ", lines), "", 20000, o);
    check(trim(o) == "open", "a descriptor that is not named stays open and is passed on", o);
    o.clear(); sys::run(str("JGOOSE_KEY_FD=3 exec '", me, "' holds3 '", lines, "' 3< ", lines), "", 20000, o);
    check(trim(o) == "closed", "the named one is closed before anything else runs", o);

    // the start: a key in the environment is gone from what the system shows before main() runs
    o.clear(); sys::run(str("OPENAI_API_KEY=sk-start-mark exec '", me, "' startup"), "", 20000, o);
    check(trim(o) == "found=0", "a key in the environment cannot be read from the process once main() runs", o);

    print(if ok { "ALL PASS" } else { "FAIL" });
    if !ok { exit(1); }
}
