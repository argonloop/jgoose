// MCP client + subagent tests. Run from repo root: ./tests/mcp_test
import std;
import os;
import json;
import src.types;
import src.sys;
import src.mcp;
import src.mcp_rpc;
import src.subagent;
import src.tools;

var fails = 0;
fn check(name: const u8[:], ok: bool, got: const u8[:]) {
    if ok { print("ok   ", name); } else { print("FAIL ", name, ": ", got); fails++; }
}
fn main() {
    // Global config bypasses project trust, so keep the test home under a private root.
    var tmp: u8[>..] = [];
    if sys::run("mktemp -d /tmp/jgoose-mcp-test.XXXXXXXX", "", 5000, tmp) != 0 {
        print("FAIL could not create private MCP test workspace: ", tmp); exit(1);
    }
    let dir = trim(tmp);
    let jd = str(dir, "/.jgoose");
    let home = str(dir, "/home");
    if !::make_dir(jd) || !::make_dir(home) {
        print("FAIL could not initialize MCP test directories"); exit(1);
    }
    var cwd:  u8[>..] = []; sys::getcwd(cwd);
    var conf: u8[>..] = [];
    conf.append("{\"mcpServers\":{\"fx\":{\"command\":\"python3\",\"args\":[\"");
    conf.append(cwd); conf.append("/tests/fixtures/mcp_server.py\"],\"env\":{\"FOO\":\"it's\"}},");
    conf.append("\"bad\":{\"command\":\"/nonexistent/server\"},");
    conf.append("\"web\":{\"url\":\"http://127.0.0.1:18765/mcp\",\"headers\":{\"X-Test\":\"1\"}}}}");
    if !::write_file(str(jd, "/mcp.json"), conf) {
        print("FAIL could not write MCP test config"); exit(1);
    }
    let hs = sys::proc_open(str("exec python3 ", cwd, "/tests/fixtures/mcp_http_server.py 18765"), "", 0);
    // wait until the HTTP fixture accepts connections (slow CI runners need more than a fixed sleep)
    var wo: u8[>..] = [];
    sys::run("for i in $(seq 150); do curl -s -o /dev/null http://127.0.0.1:18765/ && exit 0; sleep 0.1; done; exit 1", "", 20000, wo);
    var cfg = jc::Config { provider: [], model: [], api_key: [], base_url: [], max_tokens: 1000, cwd: [], home: [], session_id: [], auto_approve: true, mode: 0, verbose: false };
    cfg.cwd.append(dir); cfg.home.append(home); cfg.provider.append("anthropic"); cfg.model.append("m1");
    mcp::start(cfg);
    var un0:  u8[>..] = []; mcp::untrusted_notice(cfg, un0);
    var sch0: u8[>..] = []; mcp::schema_json(sch0);
    check("untrusted project config starts nothing", sch0.len == 0 && find(un0, "/mcp trust") >= 0, un0);
    var tr: u8[>..] = [];
    check("trust starts the servers", mcp::trust_project(cfg, tr), tr);
    un0.clear(); mcp::untrusted_notice(cfg, un0);
    check("no notice once trusted", un0.len == 0, un0);
    // a data directory that is the project's .jgoose does not make its mcp.json the user's own
    var cin = jc::Config { provider: [], model: [], api_key: [], base_url: [], max_tokens: 1000, cwd: [], home: [], session_id: [], auto_approve: true, mode: 0, verbose: false };
    cin.cwd.append(dir); cin.home.append(jd);
    var pfl: u8[>..] = []; mcp::project_files(cin, pfl);
    check("a data directory in the project keeps its mcp.json a project file", pfl == str(dir, "/.mcp.json\n", jd, "/mcp.json\n"), pfl);
    var sch: u8[>..] = []; mcp::schema_json(sch);
    check("schema echo", find(sch, ",{\"name\":\"mcp__fx__echo\",\"description\":\"Echo text back\",\"input_schema\":{\"type\": \"object\"") == 0, sch);
    check("schema add (page 2)", find(sch, "\"name\":\"mcp__fx__add\"") > 0, sch);
    check("owns", mcp::owns("mcp__fx__add") && !mcp::owns("bash"), "");
    var o1: u8[>..] = []; let r1 = mcp::exec(cfg, "mcp__fx__echo", "{\"text\":\"hi\"}", o1);
    check("call echo", r1 && o1 == "echo: hi\n[image: image/png]", o1);
    var o2: u8[>..] = []; let r2 = mcp::exec(cfg, "mcp__fx__add", "{\"a\":2,\"b\":3}", o2);
    check("call add", r2 && o2 == "5", o2);
    var o3: u8[>..] = []; let r3 = mcp::exec(cfg, "mcp__fx__add", "{}", o3);
    check("isError -> false", !r3 && o3 == "missing a", o3);
    var o4: u8[>..] = []; let r4 = mcp::exec(cfg, "mcp__fx__nope", "{}", o4);
    check("unknown tool", !r4, o4);
    var st: u8[>..] = []; mcp::status(st);
    check("status", find(st, "fx (stdio): connected, 2 tools") >= 0 && find(st, "bad (stdio): failed") >= 0, st);
    print(st);
    var o5: u8[>..] = []; let r5 = mcp::exec(cfg, "mcp__web__shout_it", "{\"t\":\"hey\"}", o5);
    check("http SSE call + session id", r5 && o5 == "HEY", o5);
    check("http status", find(st, "web (http): connected, 1 tools") >= 0, st);
    // a server that died is started again on the next call
    var ws: u8[>..] = [];
    var d1: u8[>..] = []; let q1 = mcp::exec(cfg, "mcp__fx__echo", "{\"text\":\"DIE-AFTER\"}", d1);
    check("server answers, then exits", q1 && d1 == "bye", d1);
    sys::run("sleep 0.3", "", 5000, ws);
    var d2: u8[>..] = []; let q2 = mcp::exec(cfg, "mcp__fx__echo", "{\"text\":\"again\"}", d2);
    check("dead server is restarted for the next call", q2 && d2 == "echo: again\n[image: image/png]", d2);
    var d3: u8[>..] = []; let q3 = mcp::exec(cfg, "mcp__fx__echo", "{\"text\":\"DIE-NOW\"}", d3);
    check("a call the server died in is an error, not repeated", !q3 && find(d3, "server exited") >= 0 && find(d3, "not repeated") >= 0, d3);
    sys::run("sleep 0.3", "", 5000, ws);
    var d4: u8[>..] = []; let q4 = mcp::exec(cfg, "mcp__fx__add", "{\"a\":4,\"b\":5}", d4);
    check("and the call after that works", q4 && d4 == "9", d4);
    var st2: u8[>..] = []; mcp::status(st2);
    check("restarted server keeps its tools once", find(st2, "fx (stdio): connected, 2 tools") >= 0, st2);
    var sch2: u8[>..] = []; mcp::schema_json(sch2);
    check("schema unchanged by restarts", sch2 == sch, sch2);
    mcp::stop();
    // header handling: config on stdin, quoted, injection-safe
    var cc: u8[>..] = [];
    mcprpc::curl_config(cc, "http://h/x", "Authorization: Bearer s\"e\\c\nX-A: 1\n\n", "sid1", "{\"a\":\"q\\\"\"}", 60);
    check("cfg bearer quoted", find(cc, "header = \"Authorization: Bearer s\\\"e\\\\c\"\n") >= 0, cc);
    check("cfg extra header", find(cc, "header = \"X-A: 1\"\n") >= 0 && find(cc, "header = \"\"") < 0, cc);
    check("cfg session", find(cc, "header = \"Mcp-Session-Id: sid1\"\n") >= 0, cc);
    check("cfg body+url", find(cc, "data-binary = \"{\\\"a\\\":\\\"q\\\\\\\"\\\"}\"\n") >= 0 && ends_with(cc, "url = \"http://h/x\"\n"), cc);
    var hh: u8[>..] = []; var bb: u8[>..] = [];
    let stc = mcprpc::split_response("HTTP/1.1 100 Continue\r\n\r\nHTTP/1.1 202 Accepted\r\nMcp-Session-Id: z\r\n\r\n{\"x\":1}", hh, bb);
    check("split status/body", stc == 202 && bb == "{\"x\":1}" && find(hh, "Mcp-Session-Id: z") >= 0, bb);
    sys::proc_kill(hs); sys::proc_close(hs);

    // subagents: a stub child that prints the headless JSON shape
    var stub: u8[>..] = []; stub.append(dir); stub.append("/stub.sh");
    ::write_file(stub, "#!/bin/sh\n# args: -p <prompt> --json [--yes] [--allow L] --model <m> --mode M\nfor a in \"$@\"; do [ \"$p\" = --model ] && m=$a; p=$a; done\nsleep 1\ncase \"$2\" in *FAILME*) echo '{\"result\":\"boom\",\"session\":\"s\",\"model\":\"m\",\"usage\":{\"input_tokens\":1,\"output_tokens\":1},\"cost_usd\":0.0,\"is_error\":true}';; *) echo \"{\\\"result\\\":\\\"did: $(echo \"$2\" | head -1) model=$m\\\",\\\"session\\\":\\\"s\\\",\\\"model\\\":\\\"m\\\",\\\"usage\\\":{\\\"input_tokens\\\":10,\\\"output_tokens\\\":5},\\\"cost_usd\\\":0.0125,\\\"is_error\\\":false}\";; esac\n");
    var so: u8[>..] = []; sys::run(str("chmod +x ", stub), "", 5000, so);
    subagent::exe_override.append(stub);
    var ss: u8[>..] = []; subagent::schema_json(ss);
    check("subagent schema", starts_with(ss, ",{\"name\":\"subagent\""), ss);
    var all: u8[>..] = []; tools::schema_json(all);
    all.resize(all.len - 1, 0); all.append(sch); all.append(ss); all.push(']');
    var sdoc: json::Node[>..] = []; var sdec: u8[>..] = [];
    let sroot, serr = json::parse(all, sdoc, sdec);
    check("tools+mcp+subagent schema parses", sroot != null, serr);
    let t0 = ::time();
    var so2: u8[>..] = [];
    let ok = subagent::exec(cfg, "{\"tasks\":[{\"description\":\"alpha\",\"prompt\":\"do A\"},{\"description\":\"beta\",\"prompt\":\"FAILME it's\"}]}", so2);
    let dt = ::time() - t0;
    print(so2);
    check("subagent ok", ok, "");
    check("subagent parallel", dt < 1.9, str(dt));
    check("subagent alpha", find(so2, "alpha") >= 0 && find(so2, "did: do A") >= 0 && find(so2, "model=m1@anthropic") >= 0 && find(so2, "$0.0125") >= 0, so2);
    check("subagent beta error", find(so2, "beta") >= 0 && find(so2, "error") >= 0 && find(so2, "boom") >= 0, so2);
    var so3: u8[>..] = [];
    check("subagent bad input", !subagent::exec(cfg, "{\"tasks\":[]}", so3), so3);
    // queue: 5 one-second tasks, 2 at a time -> 3 waves
    subagent::par_override = 2;
    var q: u8[>..] = []; q.append("{\"tasks\":[");
    for i in 0..5 { if i > 0 { q.push(','); } q.append(str("{\"description\":\"q", i, "\",\"prompt\":\"do ", i, "\"}")); }
    q.append("]}");
    let tq = ::time();
    var so4: u8[>..] = [];
    let okq = subagent::exec(cfg, q, so4);
    let dq = ::time() - tq;
    check("subagent queue ok", okq && find(so4, "## Subagent 5: q4") >= 0 && find(so4, "did: do 4") >= 0, so4);
    check("subagent queue limits parallelism", dq >= 2.9 && dq < 4.8, str(dq));
    subagent::par_override = 0;
    var big: u8[>..] = []; big.append("{\"tasks\":[");
    for i in 0..65 { if i > 0 { big.push(','); } big.append("{\"prompt\":\"x\"}"); }
    big.append("]}");
    var so5: u8[>..] = [];
    check("subagent rejects 65 tasks", !subagent::exec(cfg, big, so5) && find(so5, "1-64") >= 0, so5);
    check("subagent max_parallel default", subagent::max_parallel() == 12 || ::env("JGOOSE_MAX_PARALLEL", so5), "");
    var cleanup: u8[>..] = [];
    check("remove private workspace", sys::run(str("rm -rf ", dir), "", 5000, cleanup) == 0, cleanup);
    print(if fails == 0 { "ALL PASS" } else { "FAIL" });
    if fails > 0 { exit(1); }
}
