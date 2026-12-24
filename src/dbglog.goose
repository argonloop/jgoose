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

fn known_part(s: const u8[:]) -> bool {
    let KNOWN = ["v1", "v1beta", "v2", "api", "openai", "anthropic", "chat", "completions", "messages", "models", "responses"];
    for n in KNOWN { if s == n { return true; } }
    return false;
}

// The URL without what may hold a secret: "user:password@", everything from "?" or "#", and every part of the path
// that is not a well-known API route. A gateway can carry a token in its path; such a part is shown as "*".
fn clean_url(url: const u8[:], out: u8[>..]&) {
    var u = url;
    let q = find(u, "?");
    if q >= 0 { u = u[0..q]; }
    let f = find(u, "#");
    if f >= 0 { u = u[0..f]; }
    var rest = u;
    let s = find(u, "://");
    if s >= 0 { out.append(u[0..s + 3]); rest = u[s + 3..]; }
    let slash = find(rest, "/");
    let host = if slash >= 0 { rest[0..slash] } else { rest };
    let at = rfind(host, "@");
    out.append(host[at + 1..]);
    guard slash >= 0 else { return; }
    let path = rest[slash + 1..];
    each_split(path, '/') {
        out.push('/');
        if known_part(it) { out.append(it); } else if it.len > 0 { out.push('*'); }
    };
}

fn line(text: const u8[:]) {
    guard on() else { return; }
    var l: u8[>..] = [];
    l.append(str(::time() as i64, " ", text, "\n"));
    sys::append_private(path, l);
}
