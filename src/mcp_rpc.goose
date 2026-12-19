// MCP helpers: JSON span extraction, shell quoting, name sanitizing, SSE parsing. OWNER: mcp-subagents lane.
namespace mcprpc;
import std;
import json;

// Appends `s` single-quoted for /bin/sh.
fn shell_quote(out: u8[>..]&, s: const u8[:]) {
    out.push('\'');
    for c in s {
        if c == '\'' { out.append("'\\''"); } else { out.push(c); }
    }
    out.push('\'');
}

// Appends s with every byte outside [a-zA-Z0-9_-] replaced by '_'.
fn sanitize(out: u8[>..]&, s: const u8[:]) {
    for c in s {
        let ok = (c >= 'a' && c <= 'z') || (c >= 'A' && c <= 'Z') || (c >= '0' && c <= '9') || c == '_' || c == '-';
        out.push(if ok { c } else { '_' });
    }
}

// Appends the raw JSON text of top-level member `key` of object `text`. False if absent or malformed.
fn raw_member(text: const u8[:], key: const u8[:], out: u8[>..]&) -> bool {
    var r = json::reader(text);
    var found = false;
    var a: i64 = 0;
    var b: i64 = 0;
    if json::peek(r) != '{' { return false; }
    json::each_member(r) { k =>
        if !found && k == key {
            a = r.pos; json::skip(r); b = r.pos; found = true;
        } else { json::skip(r); }
    };
    if !found || b <= a || b > text.len { return false; }
    out.append(trim(text[a..b]));
    return true;
}

// The "id" of a JSON-RPC message as an integer, -1 if absent / not an integer.
fn msg_id(text: const u8[:]) -> i64 {
    var raw: u8[>..] = [];
    if !raw_member(text, "id", raw) { return -1; }
    var doc: json::Node[>..] = []; var dec: u8[>..] = [];
    let root, err = json::parse(raw, doc, dec);
    guard root else { return -1; }
    let v, ok = json::as_i64(root);
    if !ok { return -1; }
    return v;
}

// From an SSE body, appends the data payload of the first event whose JSON id equals `id`
// (or, if id < 0, the first data payload). False if none.
fn sse_pick(body: const u8[:], id: i64, out: u8[>..]&) -> bool {
    var data: u8[>..] = [];
    var found = false;
    var lines: u8[>..] = []; lines.append(body); lines.push('\n'); lines.push('\n');
    each_split(lines, '\n') { line0 =>
        if !found {
            let line = if line0.len > 0 && line0[line0.len - 1] == '\r' { line0[..line0.len - 1] } else { line0[..] };
            if line.len == 0 {
                if data.len > 0 {
                    if id < 0 || msg_id(data) == id { out.append(data); found = true; }
                    data.clear();
                }
            } else if starts_with(line, "data:") {
                if data.len > 0 { data.push('\n'); }
                data.append(trim(line[5..]));
            }
        }
    };
    return found;
}
