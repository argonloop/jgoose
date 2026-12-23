// Live text from the Claude CLI's stream-json output. Only text for the user is shown here; the finished reply,
// tool requests, usage and errors all come from the last "result" line (provider::claude_reply).
namespace cstream;
import std;
import json;
import src.ui;

var schema = false;          // the answer is the "text" field of a StructuredOutput call, else plain text
var on = false;              // inside a block that holds the answer
var stop = false;            // nothing more to show from this block
var at:      i64     = -1;   // next unread byte of the text value in part; -1 = not found yet
var part:    u8[>..] = [];   // JSON of the StructuredOutput call so far
var shown:   u8[>..] = [];   // text shown for this reply
var closing: u8[>..] = [];   // the result line

fn begin(with_schema: bool) {
    schema = with_schema; on = false; stop = false; at = -1;
    part.clear(); shown.clear(); closing.clear();
}

fn restart() {
    guard shown.len > 0 else { return; }
    shown.clear();
    ui::restart_text("the reply was started again");
}

fn show(s: const u8[:]) {
    guard s.len > 0 else { return; }
    shown.append(s);
    ui::stream_text(s);
}

// Where the value of a leading "text" member starts, -1 if it is not there (yet).
fn text_start(s: const u8[:]) -> i64 {
    var i: i64 = 0;
    for tok in ["{", "\"text\"", ":", "\""] {
        while i < s.len && (s[i] == ' ' || s[i] == '\n' || s[i] == '\r' || s[i] == '\t') { i++; }
        guard starts_with(s[i..], tok) else { return -1; }
        i += tok.len;
    }
    return i;
}

fn high_surrogate(a: u8, b: u8) -> bool {
    return (a == 'd' || a == 'D') && (b == '8' || b == '9' || b == 'a' || b == 'b' || b == 'A' || b == 'B');
}

// Shows the part of the text value that is complete: an escape can be split between two pieces.
fn show_part() {
    guard !stop else { return; }
    if at < 0 { at = text_start(part); }
    guard at >= 0 else { return; }
    var e: i64 = at;
    while e < part.len {
        if part[e] == '"' { stop = true; break; }
        var n: i64 = 1;
        if part[e] == '\\' {
            if e + 1 >= part.len { break; }
            n = 2;
            if part[e + 1] == 'u' {
                n = 6;
                if e + 3 < part.len && high_surrogate(part[e + 2], part[e + 3]) { n = 12; }
            }
        }
        if e + n > part.len { break; }
        e += n;
    }
    guard e > at else { return; }
    var js: u8[>..] = [];
    js.append("{\"t\":\""); js.append(part[at..e]); js.append("\"}");
    at = e;
    var doc: json::Node[>..] = []; var dec: u8[>..] = [];
    let root, _ = json::parse(js, doc, dec);
    let s, ok = json::as_string(json::member(root, "t"));
    if !ok { stop = true; return; }   // the finished reply still has it
    show(s);
}

fn line(l: const u8[:]) {
    guard trim(l).len > 0 else { return; }
    var doc: json::Node[>..] = []; var dec: u8[>..] = [];
    let root, _ = json::parse(l, doc, dec);
    guard root else { return; }
    let t, _t = json::as_string(json::member(root, "type"));
    if t == "result" { closing.clear(); closing.append(l); return; }
    guard t == "stream_event" else { return; }
    let ev = json::member(root, "event");
    let kind, _k = json::as_string(json::member(ev, "type"));
    if kind == "content_block_start" {
        let cb = json::member(ev, "content_block");
        let ct, _c = json::as_string(json::member(cb, "type"));
        let name, _n = json::as_string(json::member(cb, "name"));
        on = if schema { ct == "tool_use" && name == "StructuredOutput" } else { ct == "text" };
        if on { restart(); part.clear(); at = -1; stop = false; }
    } else if kind == "content_block_stop" {
        on = false;
    } else if kind == "content_block_delta" && on {
        let d = json::member(ev, "delta");
        if schema {
            let p, ok = json::as_string(json::member(d, "partial_json"));
            if ok { part.append(p); show_part(); }
        } else {
            let s, ok = json::as_string(json::member(d, "text"));
            if ok { show(s); }
        }
    }
}

// Handles the complete lines in buf and removes them. done: the rest is a line too.
fn feed(buf: u8[>..]&, done: bool) {
    var start: i64 = 0; var i: i64 = 0;
    while i < buf.len {
        if buf[i] == '\n' { line(buf[start..i]); start = i + 1; }
        i++;
    }
    if done && start < buf.len { line(buf[start..]); start = buf.len; }
    guard start > 0 else { return; }
    var rest: u8[>..] = []; rest.append(buf[start..]);
    buf.clear(); buf.append(rest);
}

// The finished text: shows what is missing, or all of it when something else was shown.
fn finish(text: const u8[:]) {
    if !starts_with(text, shown) { restart(); }
    if text.len > shown.len { ui::stream_text(text[shown.len..]); }
    shown.clear();
}
