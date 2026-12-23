// MCP tools on demand. Descriptions of large MCP servers are not sent with every request: the model gets the core
// tools, a list of the servers and the load_tools tool, and a server's tools join the list once it asks for them.
// A loaded server stays loaded for the conversation and is appended last, in load order: each change to the tool list
// costs one full prompt cache miss, so nothing that was already sent may move.
namespace mcpload;
import std;
import os;
import json;
import src.types;
import src.mcp;
import src.mcp_rpc;

let NAME = "load_tools";
let MIN_BYTES: i64 = 6000;    // smaller sets are sent as they are: an extra step would cost more than it saves
let MAX_NAMES: i64 = 40;      // tool names listed per server

var order:   i64[>..] = [];      // loaded servers, in load order
var changed: bool     = false;   // the tool list must be built again

// JGOOSE_TOOLS=all sends every tool, =lazy always loads on demand.
fn on() -> bool {
    guard mcp::mtools.len > 0 else { return false; }
    var e: u8[>..] = [];
    if ::env("JGOOSE_TOOLS", e) {
        if e == "all" { return false; }
        if e == "lazy" { return true; }
    }
    return mcp::schema_buf.len > MIN_BYTES;
}

fn is_loaded(si: i64) -> bool {
    for o in order { if o == si { return true; } }
    return false;
}

fn add(si: i64) -> bool {
    if is_loaded(si) { return false; }
    order.push(si); changed = true;
    return true;
}

fn list_name(si: i64, out: u8[>..]&) { mcprpc::sanitize(out, mcp::servers[si].name); }

// Loads every connected server with this (sanitized) name. Returns how many tools it has, 0 if there is none.
fn load(name: const u8[:]) -> i64 {
    var n: i64 = 0;
    for i in 0..mcp::servers.len {
        var s: u8[>..] = []; list_name(i, s);
        if s == name && mcp::servers[i].ntools > 0 { add(i); n += mcp::servers[i].ntools; }
    }
    return n;
}

// The server of an MCP tool, -1 if unknown.
fn server_of(tool: const u8[:]) -> i64 {
    for t in mcp::mtools { if t.full == tool { return t.srv; } }
    return -1;
}

fn server_arg(input: const u8[:], out: u8[>..]&) {
    var doc: json::Node[>..] = []; var dec: u8[>..] = [];
    let root, _e = json::parse(input, doc, dec);
    guard root else { return; }
    let s, ok = json::as_string(json::member(root, "server"));
    if ok { out.append(s); }
}

// Restores what a conversation had loaded (--resume, /resume); a new conversation starts with nothing loaded.
fn sync(history: jc::Msg[>..]&) {
    if history.len <= 1 && order.len > 0 { order.clear(); changed = true; }
    for m in history { for b in m.blocks {
        guard b.kind == jc::TOOL_USE;
        if b.name == NAME { var s: u8[>..] = []; server_arg(b.text, s); load(s); }
        else if mcp::owns(b.name) { let si = server_of(b.name); if si >= 0 { add(si); } }
    } }
}

// ",{load_tools}" with the list of servers. The list does not depend on what is loaded, so loading only appends.
fn loader_json(out: u8[>..]&) {
    guard on() else { return; }
    var d: u8[>..] = [];
    d.append("Load the tools of an MCP server. They are not in your tool list until you load them; load a server only when the task needs it, then call its tools directly. Servers:");
    for i in 0..mcp::servers.len {
        guard mcp::servers[i].ntools > 0;
        d.append("\n- "); list_name(i, d); d.append(str(" (", mcp::servers[i].ntools, " tools): "));
        var prefix: u8[>..] = []; prefix.append("mcp__"); list_name(i, prefix); prefix.append("__");
        var n:      i64     = 0;
        for t in mcp::mtools {
            guard t.srv == i;
            n++;
            guard n <= MAX_NAMES;
            if n > 1 { d.append(", "); }
            d.append(if starts_with(t.full, prefix) { t.full[prefix.len..] } else { t.full[..] });
        }
        if n > MAX_NAMES { d.append(", ..."); }
    }
    out.append(",{\"name\":\"load_tools\",\"description\":"); json::format_string(out, d);
    out.append(",\"input_schema\":{\"type\":\"object\",\"properties\":{\"server\":{\"type\":\"string\",\"description\":\"Server name from the list\"}},\"required\":[\"server\"]}}");
}

// The tools of the loaded servers, for the end of the tool list.
fn loaded_json(out: u8[>..]&) {
    guard on() else { return; }
    for si in order { for t in mcp::mtools { if t.srv == si { out.append(mcp::schema_buf[t.from..t.to]); } } }
}

fn exec(input: const u8[:], out: u8[>..]&) -> bool {
    var s: u8[>..] = []; server_arg(input, s);
    if s.len == 0 { out.append("load_tools needs \"server\""); return false; }
    if load(s) == 0 { out.append(str("no connected MCP server named '", s, "'")); return false; }
    out.append(str("loaded ", s, ". You can call these tools now:"));
    for t in mcp::mtools {
        var n: u8[>..] = []; list_name(t.srv, n);
        if n == s { out.push('\n'); out.append(t.full); }
    }
    return true;
}

// A call to a tool the model has not seen the description of: its arguments are a guess, so the server is loaded and
// the model calls again. False when the call can go ahead.
fn must_load(tool: const u8[:], out: u8[>..]&) -> bool {
    guard on() else { return false; }
    let si = server_of(tool);
    if si < 0 || !add(si) { return false; }
    out.append(str(tool, " was not loaded, so nothing was run. It is in your tool list now: check its parameters and call it again."));
    return true;
}
