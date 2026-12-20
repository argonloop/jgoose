// System clipboard: OSC 52 (works over SSH and in most terminals) plus the native tool
// (pbcopy, wl-copy, xclip or xsel) when one is installed.
namespace clip;
import std;
import os;
import base64;
import src.sys;

// Copies text. True when at least the native tool succeeded or OSC 52 was sent to a terminal.
fn copy(text: const u8[:]) -> bool {
    var osc = false;
    if sys::isatty(1) != 0 && text.len <= 100000 {
        var b: u8[>..] = [];
        b.append("\x1b]52;c;"); base64::encode(b, text); b.append("\x07");
        sys::term_write(b);
        osc = true;
    }
    let cmd = str("command -v pbcopy >/dev/null && exec pbcopy; command -v wl-copy >/dev/null && exec wl-copy; ",
                  "command -v xclip >/dev/null && exec xclip -selection clipboard; command -v xsel >/dev/null && exec xsel -b -i; exit 127");
    let h = sys::proc_open(cmd, "", 1);
    guard h >= 0 else { return osc; }
    sys::proc_write(h, text); sys::proc_close_stdin(h);
    var sink: u8[>..] = [];
    let t0 = ::time();
    while sys::proc_read(h, 50, sink) == 1 && ::time() - t0 < 3.0 {}
    let code = sys::proc_exit_code(h);
    sys::proc_close(h);
    return code == 0 || osc;
}
