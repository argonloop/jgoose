// MCP client (stdio + streamable HTTP). OWNER: mcp-subagents lane. Keep signatures stable.
namespace mcp;
import std;
import os;
import json;
import src.types;
import src.sys;
import src.ui;
import src.mcp_rpc;
import src.hooks;

let TIMEOUT_S: f64 = 60.0;

struct Server {
    name:     u8[..64],
    h:        i32,        // stdio process handle, -1 if none
    http:     bool,
    ok:       bool,
    next_id:  i64,
    ntools:   i64,
    url:      u8[..2048],
    headers:  u8[..8192], // "K: v\n" lines (user headers)
    sid:      u8[..256],  // Mcp-Session-Id
    err:      u8[..1024],
    cmd:      u8[..8192], // stdio command line (shell)
    restarts: i64 = 0,    // times a dead stdio server was started again
}
struct Tool { srv: i64, full: u8[..64], tool: u8[..256], from: i64 = 0, to: i64 = 0 }   // from..to: its entry in schema_buf

var servers:    Server[>..<] = [];
var mtools:     Tool[>..<]   = [];
var schema_buf: u8[>..]      = [];
var started = false;
var unsent = false;       // the last rpc failed before its message reached the server, so sending it again is safe
let RESTART_MAX: i64 = 3; // a server that keeps dying is given up on

fn new_server(name: const u8[:]) -> Server {
    var s = Server { name: [], h: -1, http: false, ok: false, next_id: 1, ntools: 0, url: [], headers: [], sid: [], err: [], cmd: [] };
    s.name.append(if name.len > 64 { name[..64] } else { name[..] });
    return s;
}

fn set_fixed(dst: u8[..1024]&, s: const u8[:]) { dst.clear(); dst.append(if s.len > 1024 { s[..1024] } else { s[..] }); }

// ---- config ----
fn load_file(path: const u8[:]) {
    var text: u8[>..] = [];
    if ::read_file(path, text) { load_text(path, text); }
}

// The project's own config files. They come with a cloned repo and name commands to run, so like project hooks they
// are used only after the user trusted their exact content for this directory (/mcp trust).
// Whether .jgoose/mcp.json is the project's or the user's own <home>/mcp.json is hooks::overlap's answer.
fn project_files(cfg: const jc::Config&, out: u8[>..]&) {
    out.append(str(cfg.cwd, "/.mcp.json\n"));
    if hooks::overlap(cfg, "mcp.json") != hooks::OWN { out.append(str(cfg.cwd, "/.jgoose/mcp.json\n")); }
}
// What is trusted: the tag keeps MCP trust and hook trust apart in the shared store (hooks::trust_key is the other one).
fn trust_key(text: const u8[:]) -> u8[>..] { return str("mcp.json\n", text); }

// Appends a notice naming the project config files that are skipped because they are not trusted.
fn untrusted_notice(cfg: const jc::Config&, out: u8[>..]&) {
    var fl: u8[>..] = []; project_files(cfg, fl);
    each_split(fl, '\n') { path =>
        guard path.len > 0;
        var text: u8[>..] = [];
        guard ::read_file(path, text) && !hooks::text_trusted(cfg, trust_key(text));
        if out.len > 0 { out.push('\n'); }
        out.append(str("MCP servers in ", path, " are not trusted and were not started. Review the file, then run /mcp trust to start them (re-trust after any change)."));
    };
}

// /mcp trust: trusts the project config files as they are now and starts their servers.
fn trust_project(cfg: const jc::Config&, out: u8[>..]&) -> bool {
    var fl: u8[>..] = []; project_files(cfg, fl);
    var n = 0; var failed = false; var refused = false;
    let first = servers.len;
    each_split(fl, '\n') { path =>
        guard path.len > 0;
        var text: u8[>..] = [];
        guard ::read_file(path, text);
        n++;
        guard !hooks::text_trusted(cfg, trust_key(text));
        var why: u8[>..] = [];
        // only a file that servers can be read from: what the user approves is then what would start
        if !hooks::is_config(text, why) { refused = true; out.append(str("not trusted: ", path, " is not an MCP configuration: ", why, "\n")); }
        else if !hooks::trust_text(cfg, trust_key(text)) { failed = true; }
        else { load_text(path, text); out.append(str("trusted ", path, "\n")); }
    };
    if failed { out.append("cannot write trust store"); return false; }
    if n == 0 { out.append(str("no project MCP config in ", cfg.cwd, " (.mcp.json or .jgoose/mcp.json)")); return false; }
    if out.len == 0 { out.append("already trusted\n"); }
    if started { for i in first..servers.len { connect(cfg, i); } }
    if refused { return false; }
    status(out);
    return true;
}

fn load_text(path: const u8[:], text: const u8[:]) {
    var doc: json::Node[>..] = []; var dec: u8[>..] = [];
    let root, perr = json::parse(text, doc, dec);
    guard root else { ui::error(str("mcp: ", path, ": ", perr)); return; }
    let ms = json::member(root, "mcpServers");
    guard ms else { return; }
    json::each(ms) { e =>
        var s = new_server(e.key);
        let dis, hd = json::as_bool(json::member(e, "disabled"));
        let url, hu = json::as_string(json::member(e, "url"));
        let cmd, hc = json::as_string(json::member(e, "command"));
        if hd && dis {
        } else if hu && url.len > 0 && url.len < 2048 {
            s.http = true; s.url.append(url);
            let hs = json::member(e, "headers");
            if hs {
                json::each(hs) { h =>
                    let v, hv = json::as_string(h);
                    if hv && s.headers.len + h.key.len + v.len + 4 < 8192 { s.headers.append(h.key); s.headers.append(": "); s.headers.append(v); s.headers.push('\n'); }
                };
            }
            add_server(s);
        } else if hc && cmd.len > 0 {
            var line: u8[>..] = [];
            let env = json::member(e, "env");
            if env {
                json::each(env) { v0 =>
                    let v, hv = json::as_string(v0);
                    if hv { mcprpc::sanitize(line, v0.key); line.push('='); mcprpc::shell_quote(line, v); line.push(' '); }
                };
            }
            line.append("exec ");
            mcprpc::shell_quote(line, cmd);
            let args = json::member(e, "args");
            if args {
                json::each(args) { a =>
                    let v, hv = json::as_string(a);
                    if hv { line.push(' '); mcprpc::shell_quote(line, v); }
                };
            }
            if line.len < 8192 { s.cmd.append(line); add_server(s); }
            else { set_fixed(s.err, "command line too long"); add_server(s); }
        } else {
            set_fixed(s.err, "neither 'command' nor 'url' set");
            add_server(s);
        }
    };
}

// Later config files override servers with the same name.
fn add_server(s: Server) {
    for &o in servers { if o.name == s.name { o = s; return; } }
    servers.push(s);
}

// ---- transport ----
// Sends a JSON-RPC message. If id >= 0 waits for the matching response and appends it to resp.
fn rpc(si: i64, method: const u8[:], params: const u8[:], notify: bool, resp: u8[>..]&, err: u8[>..]&) -> bool {
    var s = servers[si];
    var id:  i64     = -1;
    var msg: u8[>..] = [];
    msg.append("{\"jsonrpc\":\"2.0\",");
    if !notify { id = s.next_id; servers[si].next_id = id + 1; msg.append("\"id\":"); format(msg, id); msg.push(','); }
    msg.append("\"method\":"); json::format_string(msg, method);
    if params.len > 0 { msg.append(",\"params\":"); msg.append(params); }
    msg.push('}');
    unsent = false;
    if s.http { return http_rpc(si, msg, id, resp, err); }
    msg.push('\n');
    if sys::proc_write(s.h, msg) != 0 { unsent = true; err.append("write to server failed (exited?)"); return false; }
    if notify { return true; }
    var buf: u8[>..] = [];
    let t0 = ::time();
    loop {
        // consume complete lines
        loop {
            let nl = find(buf, "\n");
            if nl < 0 { break; }
            var line: u8[>..] = []; line.append(trim(buf[..nl]));
            var rest: u8[>..] = []; rest.append(buf[nl + 1..]);
            buf.clear(); buf.append(rest);
            if line.len == 0 || line[0] != '{' { continue; }
            let mid = mcprpc::msg_id(line);
            var mraw: u8[>..] = [];
            let is_req = mcprpc::raw_member(line, "method", mraw);
            if is_req {
                if mid >= 0 || find(line, "\"id\"") >= 0 {
                    // server -> client request: answer ping, refuse the rest
                    var idraw: u8[>..] = []; mcprpc::raw_member(line, "id", idraw);
                    var r:     u8[>..] = []; r.append("{\"jsonrpc\":\"2.0\",\"id\":"); r.append(idraw);
                    if mraw == "\"ping\"" { r.append(",\"result\":{}}\n"); }
                    else { r.append(",\"error\":{\"code\":-32601,\"message\":\"method not supported\"}}\n"); }
                    sys::proc_write(s.h, r);
                }
                continue;
            }
            if mid == id { resp.append(line); return true; }
        }
        if ui::poll_cancel() { err.append("cancelled"); return false; }
        if ::time() - t0 > TIMEOUT_S { err.append("timed out after 60s waiting for "); err.append(method); return false; }
        let rc = sys::proc_read(s.h, 100, buf);
        if rc != 1 && find(buf, "\n") < 0 {
            err.append("server exited");
            let code = sys::proc_exit_code(s.h);
            err.append(str(" (code ", code, ")"));
            return false;
        }
    }
}

// Streamable HTTP POST via the curl CLI (sys::http cannot return response headers, needed for Mcp-Session-Id).
// Config (headers, tokens, body) goes on curl's stdin via `-K -`: nothing secret on argv, no temp files.
fn http_rpc(si: i64, msg: const u8[:], id: i64, resp: u8[>..]&, err: u8[>..]&) -> bool {
    var s = servers[si];
    var conf: u8[>..] = [];
    mcprpc::curl_config(conf, s.url, s.headers, s.sid, msg, TIMEOUT_S as i64);
    var tls: u8[>..] = [];
    if sys::tls_curl_config(s.url, tls) < 0 { err.append(tls); return false; }
    conf.append(tls);
    let h = sys::proc_open("exec curl -K -", "", 0);
    if h < 0 { err.append("cannot start curl"); return false; }
    sys::proc_write(h, conf); sys::proc_close_stdin(h);
    var raw: u8[>..] = [];
    let t0 = ::time();
    loop {
        let rc = sys::proc_read(h, 100, raw);
        if rc != 1 { break; }
        if ui::poll_cancel() { sys::proc_kill(h); sys::proc_close(h); err.append("cancelled"); return false; }
        if ::time() - t0 > TIMEOUT_S + 5.0 { sys::proc_kill(h); sys::proc_close(h); err.append("timed out after 60s"); return false; }
    }
    let code = sys::proc_exit_code(h); sys::proc_close(h);
    var hdr: u8[>..] = []; var body: u8[>..] = [];
    let status = mcprpc::split_response(raw, hdr, body);
    if code != 0 || status == 0 {
        err.append(str("http request failed (curl exit ", code, "): ")); err.append(trim(if raw.len > 300 { raw[..300] } else { raw[..] }));
        if tls.len > 0 && (code == 4 || code == 35 || code == 59) {
            err.append(" (post-quantum TLS is required: MCP over HTTP needs a curl CLI built with OpenSSL >= 3.5 and a server with ML-KEM; JGOOSE_PQ_TLS=prefer allows classical TLS)");
        }
        return false;
    }
    let status_t = str(status);
    var ctype_sse = false;
    each_split(hdr, '\n') { l0 =>
        let l = trim(l0);
        let c = find(l, ":");
        if c > 0 {
            var k: u8[>..] = []; k.append(l[..c]); to_lower(k);
            let v = trim(l[c + 1..]);
            if k == "mcp-session-id" && v.len < 256 { servers[si].sid.clear(); servers[si].sid.append(v); }
            if k == "content-type" && find(v, "event-stream") >= 0 { ctype_sse = true; }
        }
    };
    let ok_status = status_t == "200" || status_t == "202" || status_t == "204";
    if !ok_status {
        err.append(str("HTTP ", status_t, ": "));
        err.append(if body.len > 300 { body[..300] } else { body[..] });
        return false;
    }
    if id < 0 { return true; }
    let tb = trim(body);
    if ctype_sse || starts_with(tb, "event:") || starts_with(tb, "data:") || starts_with(tb, ":") {
        if mcprpc::sse_pick(body, id, resp) { return true; }
        err.append("no response in event stream"); return false;
    }
    if tb.len > 0 && tb[0] == '[' {
        // batch: pick the matching element
        var r = json::reader(tb); var got = false;
        json::each_element(r) {
            let a = r.pos; json::skip(r);
            if !got && r.pos > a { let el = trim(tb[a..r.pos]); if mcprpc::msg_id(el) == id { resp.append(el); got = true; } }
        };
        if got { return true; }
    }
    resp.append(tb);
    return true;
}

// Response -> result raw json, or false with the error message.
fn result_of(resp: const u8[:], out: u8[>..]&, err: u8[>..]&) -> bool {
    var e: u8[>..] = [];
    if mcprpc::raw_member(resp, "error", e) {
        var doc: json::Node[>..] = []; var dec: u8[>..] = [];
        let root, pe = json::parse(e, doc, dec);
        let m, hm = json::as_string(json::member(root, "message"));
        err.append(if hm { m } else { e[..] });
        return false;
    }
    if !mcprpc::raw_member(resp, "result", out) { err.append("malformed response: "); err.append(if resp.len > 300 { resp[..300] } else { resp[..] }); return false; }
    return true;
}

fn call(si: i64, method: const u8[:], params: const u8[:], out: u8[>..]&, err: u8[>..]&) -> bool {
    var resp: u8[>..] = [];
    if !rpc(si, method, params, false, resp, err) { return false; }
    return result_of(resp, out, err);
}

fn fail(si: i64, what: const u8[:], err: const u8[:]) {
    var m: u8[>..] = []; m.append(what); m.append(": "); m.append(err);
    set_fixed(servers[si].err, m);
    servers[si].ok = false;
    if servers[si].h >= 0 { sys::proc_kill(servers[si].h); sys::proc_close(servers[si].h); servers[si].h = -1; }
}

fn connect(cfg: const jc::Config&, si: i64) {
    if servers[si].err.len > 0 { return; }
    if !servers[si].http {
        let h = sys::proc_open(servers[si].cmd, cfg.cwd, 0);   // with the variables of its own "env" block, not jgoose's provider keys
        if h < 0 { fail(si, "start", "could not spawn process"); return; }
        servers[si].h = h;
    }
    var res: u8[>..] = []; var err: u8[>..] = [];
    if !call(si, "initialize", """{"protocolVersion":"2025-06-18","capabilities":{},"clientInfo":{"name":"jgoose","version":"0.3"}}""", res, err) {
        fail(si, "initialize", err); return;
    }
    var nr: u8[>..] = [];
    if !rpc(si, "notifications/initialized", "", true, nr, err) { fail(si, "initialized", err); return; }
    servers[si].ok = true;
    // tools/list with pagination
    var cursor: u8[>..] = [];
    var pages = 0;
    loop {
        var params: u8[>..] = [];
        if cursor.len > 0 { params.append("{\"cursor\":"); params.append(cursor); params.push('}'); } else { params.append("{}"); }
        var lr: u8[>..] = []; var le: u8[>..] = [];
        if !call(si, "tools/list", params, lr, le) { fail(si, "tools/list", le); return; }
        add_tools(si, lr);
        cursor.clear();
        var nc: u8[>..] = [];
        if !mcprpc::raw_member(lr, "nextCursor", nc) || nc == "null" || nc == "\"\"" { break; }
        cursor.append(nc);
        pages++;
        if pages > 50 { break; }
    }
}

// Starts a stdio server again after it died. Its tools are already listed, so this only repeats the handshake.
fn reopen(cfg: const jc::Config&, si: i64) -> bool {
    if servers[si].h >= 0 { sys::proc_kill(servers[si].h); sys::proc_close(servers[si].h); servers[si].h = -1; }
    servers[si].restarts = servers[si].restarts + 1;
    let h = sys::proc_open(servers[si].cmd, cfg.cwd, 0);
    if h < 0 { fail(si, "restart", "could not spawn process"); return false; }
    servers[si].h = h;
    var res: u8[>..] = []; var err: u8[>..] = [];
    if !call(si, "initialize", """{"protocolVersion":"2025-06-18","capabilities":{},"clientInfo":{"name":"jgoose","version":"0.3"}}""", res, err) {
        fail(si, "restart", err); return false;
    }
    var nr: u8[>..] = [];
    if !rpc(si, "notifications/initialized", "", true, nr, err) { fail(si, "restart", err); return false; }
    return true;
}

fn add_tools(si: i64, result: const u8[:]) {
    var arr: u8[>..] = [];
    if !mcprpc::raw_member(result, "tools", arr) { return; }
    var r = json::reader(arr);
    json::each_element(r) {
        let a = r.pos; json::skip(r);
        let item = trim(arr[a..r.pos]);
        var nraw: u8[>..] = []; var draw: u8[>..] = []; var sraw: u8[>..] = [];
        mcprpc::raw_member(item, "name", nraw);
        mcprpc::raw_member(item, "description", draw);
        if !mcprpc::raw_member(item, "inputSchema", sraw) { sraw.append("{\"type\":\"object\",\"properties\":{}}"); }
        var doc: json::Node[>..] = []; var dec: u8[>..] = [];
        let nroot, pe = json::parse(nraw, doc, dec);
        let name, hn = json::as_string(nroot);
        if hn && name.len > 0 && name.len <= 256 {
            var full: u8[>..] = []; full.append("mcp__"); mcprpc::sanitize(full, servers[si].name); full.append("__"); mcprpc::sanitize(full, name);
            if full.len > 64 { full.resize(64, 0); }
            // Provider APIs reject duplicate tool names: keep the first tool whose sanitized/truncated name collides.
            var dup = false;
            for t0 in mtools { if t0.full == full { dup = true; } }
            if !dup {
                var t = Tool { srv: si, full: [], tool: [] };
                t.full.append(full); t.tool.append(name);
                servers[si].ntools = servers[si].ntools + 1;
                t.from = schema_buf.len;
                schema_buf.append(",{\"name\":"); json::format_string(schema_buf, full);
                schema_buf.append(",\"description\":");
                if draw.len > 0 && draw[0] == '"' { schema_buf.append(draw); } else { json::format_string(schema_buf, str("MCP tool ", name, " (server ", servers[si].name, ")")); }
                schema_buf.append(",\"input_schema\":"); schema_buf.append(sraw); schema_buf.push('}');
                t.to = schema_buf.len;
                mtools.push(t);
            }
        }
    };
}

// ---- public API ----

// Reads mcp.json files and starts/initializes servers. Safe to call once at startup; errors go to ui::error.
fn start(cfg: const jc::Config&) {
    if started { return; }
    started = true;
    load_file(str(cfg.home, "/mcp.json"));   // the user's own
    var fl: u8[>..] = []; project_files(cfg, fl);
    each_split(fl, '\n') { path =>
        guard path.len > 0;
        var text: u8[>..] = [];
        guard ::read_file(path, text) && hooks::text_trusted(cfg, trust_key(text));
        load_text(path, text);
    };
    for i in 0..servers.len {
        connect(cfg, i);
        if !servers[i].ok { ui::error(str("mcp: server '", servers[i].name, "' failed: ", servers[i].err)); }
    }
}
// Appends ",{tool}" entries (Anthropic tool shape, names "mcp__<server>__<tool>") for every connected tool.
// Appends nothing when there are none. The caller already wrote the leading tools.
fn schema_json(out: u8[>..]&) { out.append(schema_buf); }
// True if `name` is the name of an MCP tool by its form. Whether there is such a tool is has().
fn owns(name: const u8[:]) -> bool { return starts_with(name, "mcp__"); }
// Where in mtools the tool is that a server listed under this name, or -1.
fn tool_at(name: const u8[:]) -> i64 {
    var ti: i64 = -1;
    for i in 0..mtools.len { if mtools[i].full == name { ti = i; } }
    return ti;
}
// True if a server that was started lists a tool of this name. The model can write any name that begins like one.
fn has(name: const u8[:]) -> bool { return tool_at(name) >= 0; }
// Calls the tool; appends its text output. False on error.
fn exec(cfg: const jc::Config&, name: const u8[:], input: const u8[:], out: u8[>..]&) -> bool {
    let ti = tool_at(name);
    if ti < 0 { out.append("unknown MCP tool: "); out.append(name); return false; }
    let si = mtools[ti].srv;
    if !servers[si].ok { out.append(str("MCP server '", servers[si].name, "' is not connected: ", servers[si].err)); return false; }
    var params: u8[>..] = [];
    params.append("{\"name\":"); json::format_string(params, mtools[ti].tool);
    params.append(",\"arguments\":"); params.append(if trim(input).len == 0 { "{}" } else { trim(input) }); params.push('}');
    var res: u8[>..] = []; var err: u8[>..] = [];
    var sent = call(si, "tools/call", params, res, err);
    if !sent && unsent && !servers[si].http && servers[si].restarts < RESTART_MAX {
        // The server died since its last call. Nothing of this call reached it, so start it again and send the call once more.
        if !reopen(cfg, si) { out.append(str("MCP server '", servers[si].name, "' exited and could not be started again: ", servers[si].err)); return false; }
        res.clear(); err.clear();
        sent = call(si, "tools/call", params, res, err);
    }
    if !sent {
        out.append(err);
        // The call may have run before the server died, so it is not sent a second time.
        if starts_with(err, "server exited") { out.append("; the call was not repeated, the server is started again on the next call"); }
        return false;
    }
    var doc: json::Node[>..] = []; var dec: u8[>..] = [];
    let root, pe = json::parse(res, doc, dec);
    guard root else { out.append(res); return true; }
    let is_err, he = json::as_bool(json::member(root, "isError"));
    let start = out.len;
    let content = json::member(root, "content");
    if content {
        json::each(content) { c =>
            if out.len > start { out.push('\n'); }
            let ty, ht = json::as_string(json::member(c, "type"));
            let tx, hx = json::as_string(json::member(c, "text"));
            if ty == "text" && hx { out.append(tx); }
            else if ty == "image" || ty == "audio" {
                let mt, hm = json::as_string(json::member(c, "mimeType"));
                out.append(str("[", ty, ": ", if hm { mt } else { "unknown" }, "]"));
            } else if ty == "resource" {
                let rs = json::member(c, "resource");
                let uri, hu = json::as_string(json::member(rs, "uri"));
                let rt, hr = json::as_string(json::member(rs, "text"));
                out.append(str("[resource: ", if hu { uri } else { "?" }, "]"));
                if hr { out.push('\n'); out.append(rt); }
            } else if ty == "resource_link" {
                let uri, hu = json::as_string(json::member(c, "uri"));
                out.append(str("[resource link: ", if hu { uri } else { "?" }, "]"));
            } else { out.append(str("[", ty, " content]")); }
        };
    }
    if out.len == start {
        var sc: u8[>..] = [];
        if mcprpc::raw_member(res, "structuredContent", sc) { out.append(sc); } else { out.append("(no output)"); }
    }
    return !(he && is_err);
}
// Human-readable server/tool status for /mcp.
fn status(out: u8[>..]&) {
    if servers.len == 0 { out.append("no MCP servers configured"); return; }
    for i in 0..servers.len {
        if i > 0 { out.push('\n'); }
        out.append(servers[i].name); out.append(if servers[i].http { " (http): " } else { " (stdio): " });
        if servers[i].ok {
            out.append(str("connected, ", servers[i].ntools, " tools"));
            for t in mtools { if t.srv == i { out.append("\n  "); out.append(t.full); } }
        } else {
            out.append("failed: "); out.append(servers[i].err);
        }
    }
}
// Stops all servers (at exit).
fn stop() {
    for i in 0..servers.len {
        if servers[i].h >= 0 { sys::proc_close_stdin(servers[i].h); sys::proc_kill(servers[i].h); sys::proc_close(servers[i].h); servers[i].h = -1; }
        servers[i].ok = false;
    }
}
