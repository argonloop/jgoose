// Process API + contract stubs compile check.
import std;
import src.types;
import src.sys;
import src.undo;
import src.pricing;
import src.mcp;
import src.subagent;
import src.hooks;
fn main() {
    let h = sys::proc_open("cat", "", 0);
    assert(h >= 0);
    sys::proc_write(h, "hello\nworld\n");
    sys::proc_close_stdin(h);
    var out: u8[>..] = [];
    var rc:  i32     = 1;
    var n = 0;
    while rc == 1 && n < 50 { rc = sys::proc_read(h, 100, out); n++; }
    print("rc=", rc, " code=", sys::proc_exit_code(h), " out=", out);
    sys::proc_close(h);
    var exe: u8[>..] = []; sys::self_exe(exe); print("self=", exe);
    var u = jc::Usage { 1, 2 }; print(u.cost_usd);
    let ok = out == "hello\nworld\n" && rc == 0;
    print(if ok { "ALL PASS" } else { "FAIL" });
    if !ok { exit(1); }
}
