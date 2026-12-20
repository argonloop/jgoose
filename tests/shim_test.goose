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
    print(if ok { "ALL PASS" } else { "FAIL" });
    if !ok { exit(1); }
}
