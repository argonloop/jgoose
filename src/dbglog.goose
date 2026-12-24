// Request log for bug reports: with JGOOSE_DEBUG_LOG=<file>, one line per model request and one for how it ended.
// It holds the address, sizes, the status and the time taken. Never headers, keys, prompts or answers.
namespace dbglog;
import std;
import os;
import src.sys;

var path: u8[>..] = [];
var asked = false;

fn on() -> bool {
    if !asked { asked = true; ::env("JGOOSE_DEBUG_LOG", path); }
    return path.len > 0;
}

// The URL without what may hold a secret: "user:password@" and everything from "?".
fn clean_url(url: const u8[:], out: u8[>..]&) {
    var u = url;
    let q = find(u, "?");
    if q >= 0 { u = u[0..q]; }
    let s = find(u, "://");
    if s >= 0 {
        let rest = u[s + 3..];
        let slash = find(rest, "/");
        let host = if slash >= 0 { rest[0..slash] } else { rest };
        let at = rfind(host, "@");
        if at >= 0 { out.append(u[0..s + 3]); out.append(rest[at + 1..]); return; }
    }
    out.append(u);
}

fn line(text: const u8[:]) {
    guard on() else { return; }
    var l: u8[>..] = [];
    l.append(str(::time() as i64, " ", text, "\n"));
    sys::append_private(path, l);
}
