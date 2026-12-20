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

// Appends s as a double-quoted curl config string (escapes \ " and control chars).
fn curl_quote(out: u8[>..]&, s: const u8[:]) {
    out.push('"');
    for c in s {
        if c == '\\' { out.append("\\\\"); }
        else if c == '"' { out.append("\\\""); }
        else if c == '\n' { out.append("\\n"); }
        else if c == '\r' { out.append("\\r"); }
        else if c == '\t' { out.append("\\t"); }
        else if c < 32 { out.push(' '); }
        else { out.push(c); }
    }
    out.push('"');
}

// Builds a curl config (fed via `curl -K -` on stdin) so headers, tokens and the body never appear on argv.
// headers: "K: v\n" lines. Header lines containing CR/LF are impossible after splitting; empty ones are skipped.
fn curl_config(out: u8[>..]&, url: const u8[:], headers: const u8[:], sid: const u8[:], body: const u8[:], timeout_s: i64) {
    out.append("silent\nshow-error\nrequest = \"POST\"\ndump-header = \"-\"\n");
    out.append("max-time = "); format(out, timeout_s); out.push('\n');
    out.append("header = \"Content-Type: application/json\"\n");
    out.append("header = \"Accept: application/json, text/event-stream\"\n");
    out.append("header = \"MCP-Protocol-Version: 2025-06-18\"\n");
    if sid.len > 0 { out.append("header = "); curl_quote(out, str("Mcp-Session-Id: ", sid)); out.push('\n'); }
    each_split(headers, '\n') { h => let t = trim(h); if t.len > 0 { out.append("header = "); curl_quote(out, t); out.push('\n'); } };
    out.append("data-binary = "); curl_quote(out, body); out.push('\n');
    out.append("url = "); curl_quote(out, url); out.push('\n');
}

// Splits `curl -D -` output into the final header block and body. Returns the HTTP status (0 if none).
fn split_response(raw: const u8[:], hdr: u8[>..]&, body: u8[>..]&) -> i64 {
    var pos:    i64 = 0;
    var status: i64 = 0;
    loop {
        let rest = raw[pos..];
        if !starts_with(rest, "HTTP/") { break; }
        var end = find(rest, "\r\n\r\n"); var sep: i64 = 4;
        if end < 0 { end = find(rest, "\n\n"); sep = 2; }
        if end < 0 { end = rest.len; sep = 0; }
        hdr.clear(); hdr.append(rest[..end]);
        let sp = find(rest, " ");
        status = 0;
        if sp > 0 { var i = sp + 1; while i < end && rest[i] >= '0' && rest[i] <= '9' { status = status * 10 + (rest[i] - '0'); i++; } }
        pos += end + sep;
    }
    body.append(raw[pos..]);
    return status;
}
