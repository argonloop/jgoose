// Regression tests for native/shim.h: pipe CLOEXEC and backgrounded grandchildren.
import std;
import os;
import src.sys;
fn main() {
    var ok = true;
    // F7: proc A (cat) must see EOF after close_stdin even though proc B was spawned later.
    let a = sys::proc_open("cat", "", 0);
    let b = sys::proc_open("cat", "", 0);
    sys::proc_write(a, "x\n");
    sys::proc_close_stdin(a);
    var out: u8[>..] = [];
    var rc:  i32     = 1;
    var n = 0;
    while rc == 1 && n < 30 { rc = sys::proc_read(a, 100, out); n++; }
    print("cloexec: rc=", rc, " out=", out);
    if rc != 0 { ok = false; }
    sys::proc_close(a);
    sys::proc_close(b);
    // F9 (timed by the caller, must finish in well under 20s): a backgrounded grandchild must not block run() until it exits.
    var o2: u8[>..] = [];
    let code = sys::run("echo hi; (sleep 20 &)", "", 0, o2);
    print("bg: code=", code, " out=", o2);
    if code != 0 { ok = false; }
    // write_swap: temp file + rename, no fsync. Replaces an existing file, keeps its mode, leaves no .tmp.
    var sw: u8[>..] = []; ::env("JGOOSE_HOME", sw);
    if sw.len > 0 {
        let f = str(sw, "/swap_test.txt");
        let r1 = sys::write_swap(f, "one\n") != 0;
        var got: u8[>..] = []; ::read_file(f, got);
        let r2 = got == "one\n";
        let r3 = sys::write_swap(f, "two, longer\n") != 0;
        got.clear(); ::read_file(f, got);
        let r4 = got == "two, longer\n";
        var names: u8[>..] = []; ::list_dir(sw, names);
        let r5 = find(names, ".tmp") < 0;
        print("write_swap: ", if r1 && r2 && r3 && r4 && r5 { "ok" } else { "FAIL" });
        if !(r1 && r2 && r3 && r4 && r5) { ok = false; }
        ::delete_file(f);
    }
    print(if ok { "ALL PASS" } else { "FAIL" });
    if !ok { exit(1); }
}
