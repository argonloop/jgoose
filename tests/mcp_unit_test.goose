// Unit tests for src/mcp.goose without running servers: config parsing, tool registry, result parsing.
// Run from repo root: ./tests/mcp_unit_test
import std;
import os;
import json;
import src.types;
import src.sys;
import src.mcp;
import src.mcp_load;

var fails = 0;
fn check(ok: bool, what: const u8[:], got: const u8[:]) {
    if ok { print("ok   ", what); } else { print("FAIL ", what, ": ", got); fails++; }
}

fn main() {
    var st0: u8[>..] = []; mcp::status(st0);
    check(st0 == "no MCP servers configured", "status with no servers", st0);
    check(mcp::owns("mcp__a__b") && !mcp::owns("bash") && !mcp::owns("mcp_x"), "owns", "");

    let dir = "/tmp/jgoose-mcp-unit-test";
    var o: u8[>..] = []; sys::run(str("rm -rf ", dir, " && mkdir -p ", dir), "", 5000, o);
    let conf = """
        {"mcpServers":{
        "off":{"command":"x","disabled":true},
        "web":{"url":"http://h/mcp","headers":{"A":"1","B":"two"}},
        "loc":{"command":"my server","args":["--x","it's"],"env":{"K.Y":"v w"}},
        "none":{},
        "loc2":{"command":"first"}
    }}
    """;
    ::write_file(str(dir, "/a.json"), conf);
    ::write_file(str(dir, "/b.json"), """{"mcpServers":{"loc2":{"command":"second"}}}""");
    ::write_file(str(dir, "/bad.json"), "{not json");
    mcp::load_file(str(dir, "/missing.json"));
    check(mcp::servers.len == 0, "missing file adds nothing", "");
    mcp::load_file(str(dir, "/a.json"));
    mcp::load_file(str(dir, "/b.json"));
    mcp::load_file(str(dir, "/bad.json"));
    check(mcp::servers.len == 4, "disabled server skipped, others added", str(mcp::servers.len));
    var names: u8[>..] = [];
    for s in mcp::servers { names.append(s.name); names.push(' '); }
    check(names == "web loc none loc2 ", "server order", names);
    check(mcp::servers[0].http && mcp::servers[0].url == "http://h/mcp" && mcp::servers[0].headers == "A: 1\nB: two\n", "http server url + headers", mcp::servers[0].headers);
    check(mcp::servers[1].cmd == "K_Y='v w' exec 'my server' '--x' 'it'\\''s'", "stdio command line quoted, env key sanitized", mcp::servers[1].cmd);
    check(mcp::servers[2].err == "neither 'command' nor 'url' set", "server with neither command nor url", mcp::servers[2].err);
    check(mcp::servers[3].cmd == "exec 'second'", "later config overrides same name", mcp::servers[3].cmd);

    // tool registry: names, default schema, description fallback, collisions
    mcp::servers[1].ok = true;
    mcp::add_tools(1, """
        {"tools":[
        {"name":"echo","description":"Echo","inputSchema":{"type":"object"}},
        {"name":"no.desc"},
        {"name":"no_desc"},
        {"name":""},
        {"description":"nameless"}
    ]}
    """);
    check(mcp::mtools.len == 2, "dup sanitized name and nameless tools skipped", str(mcp::mtools.len));
    check(mcp::mtools[0].full == "mcp__loc__echo" && mcp::mtools[0].tool == "echo", "full tool name", mcp::mtools[0].full);
    check(mcp::mtools[1].full == "mcp__loc__no_desc" && mcp::mtools[1].tool == "no.desc", "sanitized name keeps original tool", mcp::mtools[1].tool);
    var sch: u8[>..] = []; mcp::schema_json(sch);
    check(sch == ",{\"name\":\"mcp__loc__echo\",\"description\":\"Echo\",\"input_schema\":{\"type\":\"object\"}},{\"name\":\"mcp__loc__no_desc\",\"description\":\"MCP tool no.desc (server loc)\",\"input_schema\":{\"type\":\"object\",\"properties\":{}}}", "schema entries", sch);
    var lt: u8[>..] = []; lt.append("{\"tools\":[{\"name\":\""); for i in 0..70 { lt.push('x'); } lt.append("\"},{\"name\":\""); for i in 0..71 { lt.push('x'); } lt.append("\"}]}");
    mcp::add_tools(1, lt);
    check(mcp::mtools.len == 3 && mcp::mtools[2].full.len == 64, "long names truncated to 64, truncation collision skipped", str(mcp::mtools.len));
    check(mcp::servers[1].ntools == 3, "ntools counts registered tools", str(mcp::servers[1].ntools));
    var schema_all: u8[>..] = []; mcp::schema_json(schema_all);
    var arr:        u8[>..] = []; arr.push('['); arr.append(schema_all[1..]); arr.push(']');
    var r = json::reader(arr); var n = 0;
    json::each_element(r) { json::skip(r); n++; };
    check(json::finish(r) && n == 3, "schema stays valid JSON", schema_all);

    // on-demand loading
    check(!mcpload::on(), "a small tool set is sent whole", str(mcp::schema_buf.len));
    sys::setenv("JGOOSE_TOOLS", "lazy");
    var l0: u8[>..] = []; mcpload::loader_json(l0); var d0: u8[>..] = []; mcpload::loaded_json(d0);
    check(find(l0, "- loc (3 tools): echo, no_desc, ") > 0 && find(l0, "none") < 0 && d0.len == 0, "loader lists connected servers, nothing loaded", l0);
    var m1: u8[>..] = [];
    check(mcpload::must_load("mcp__loc__echo", m1) && !mcpload::must_load("mcp__loc__echo", m1) && find(m1, "nothing was run") > 0, "a call to an unseen tool loads it once", m1);
    var l1: u8[>..] = []; mcpload::loader_json(l1); var d1: u8[>..] = []; mcpload::loaded_json(d1);
    check(l1 == l0 && d1 == schema_all, "loading only appends", d1);
    var lh: jc::Msg[>..] = []; mcpload::sync(lh);
    var d2: u8[>..]      = []; mcpload::loaded_json(d2);
    check(d2.len == 0, "a new conversation starts with nothing loaded", d2);
    var u0: jc::Block[>..] = []; u0.push(jc::Block { kind: jc::TEXT, is_error: false, id: "", name: "", text: "x" }); lh.push(jc::Msg { role: jc::USER, blocks: copy(u0) });
    var a0: jc::Block[>..] = []; a0.push(jc::Block { kind: jc::TOOL_USE, is_error: false, id: "1", name: "load_tools", text: "{\"server\":\"loc\"}" }); lh.push(jc::Msg { role: jc::ASSISTANT, blocks: copy(a0) });
    mcpload::sync(lh); d2.clear(); mcpload::loaded_json(d2);
    check(d2 == schema_all, "a resumed conversation has its servers back", d2);
    var x1: u8[>..] = [];
    check(!mcpload::exec("{\"server\":\"nope\"}", x1) && !mcpload::exec("{}", x1), "unknown or missing server is an error", x1);
    sys::setenv("JGOOSE_TOOLS", "all"); check(!mcpload::on(), "JGOOSE_TOOLS=all turns it off", ""); sys::setenv("JGOOSE_TOOLS", "");

    var st: u8[>..] = []; mcp::status(st);
    check(find(st, "loc (stdio): connected, 3 tools\n  mcp__loc__echo\n  mcp__loc__no_desc") >= 0 && find(st, "none (stdio): failed: neither") >= 0 && find(st, "web (http): failed: ") >= 0, "status lines", st);

    // result parsing
    var out: u8[>..] = []; var err: u8[>..] = [];
    check(mcp::result_of("{\"jsonrpc\":\"2.0\",\"id\":1,\"result\":{\"a\":1}}", out, err) && out == "{\"a\":1}", "result_of result", out);
    out.clear(); err.clear();
    check(!mcp::result_of("{\"id\":1,\"error\":{\"code\":-1,\"message\":\"nope\"}}", out, err) && err == "nope", "result_of error message", err);
    out.clear(); err.clear();
    check(!mcp::result_of("{\"id\":1,\"error\":\"plain\"}", out, err) && err == "\"plain\"", "result_of non-object error", err);
    out.clear(); err.clear();
    check(!mcp::result_of("{\"id\":1}", out, err) && starts_with(err, "malformed response"), "result_of malformed", err);

    // exec on unknown / disconnected tools
    var cfg = jc::Config { provider: [], model: [], api_key: [], base_url: [], max_tokens: 0, cwd: [], home: [], session_id: [], auto_approve: true, mode: 0, verbose: false };
    var eo: u8[>..] = [];
    check(!mcp::exec(cfg, "mcp__zz__q", "{}", eo) && eo == "unknown MCP tool: mcp__zz__q", "exec unknown tool", eo);
    mcp::servers[1].ok = false; set_err(1, "gone");
    eo.clear();
    check(!mcp::exec(cfg, "mcp__loc__echo", "{}", eo) && eo == "MCP server 'loc' is not connected: gone", "exec on disconnected server", eo);
    mcp::stop();
    check(!mcp::servers[1].ok, "stop marks servers down", "");

    // Post-quantum TLS policy for the curl CLI (default JGOOSE_PQ_TLS=require).
    var pq: u8[>..] = [];
    check(sys::tls_curl_config("https://mcp.example.com/mcp", pq) == 0 && find(pq, "curves = \"X25519MLKEM768") >= 0
          && find(pq, "tlsv1.3\n") >= 0 && find(pq, "proto = \"=https\"") >= 0 && find(pq, "X25519:") < 0, "pq: https gets ML-KEM-only curves", pq);
    pq.clear();
    check(sys::tls_curl_config("http://mcp.example.com/mcp", pq) < 0 && find(pq, "refusing unencrypted") >= 0, "pq: remote http refused", pq);
    pq.clear();
    check(sys::tls_curl_config("http://127.0.0.1:18765/mcp", pq) == 0 && pq.len == 0, "pq: loopback http allowed", pq);

    if fails == 0 { print("ALL PASS"); } else { print(fails, " FAILED"); exit(1); }
}

fn set_err(si: i64, e: const u8[:]) { mcp::servers[si].err.clear(); mcp::servers[si].err.append(e); }
