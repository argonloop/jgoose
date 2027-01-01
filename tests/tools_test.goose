// Exercises every tool in src/tools.goose. Build: goose build tests/tools_test.goose
import std;
import os;
import src.types;
import src.sys;
import src.tools;

var fails = 0;

fn run(cfg: const jc::Config&, name: const u8[:], input: const u8[:], want_ok: bool, want: const u8[:]) {
    var out: u8[>..] = [];
    let ok = tools::exec(cfg, name, input, out);
    let pass = ok == want_ok && find(out, want) >= 0;
    if !pass { fails++; }
    print(if pass { "PASS " } else { "FAIL " }, name, " ", input);
    print("  -> ok=", ok, " | ", if out.len > 400 { out[..400] } else { out[..] });
}

fn main() {
    var cfg = jc::Config { provider: [], model: [], api_key: [], base_url: [], max_tokens: 0, cwd: [], home: [], session_id: [], auto_approve: true, mode: jc::MODE_NORMAL, verbose: false };
    var cwd: u8[>..] = []; sys::getcwd(cwd);
    var dir: u8[>..] = []; dir.append(cwd); dir.append("/tests/tmp_tools");
    var rm:  u8[>..] = []; sys::run(str("rm -rf ", dir, " && mkdir -p ", dir), "", 5000, rm);
    cfg.cwd.append(dir);

    var schema: u8[>..] = []; tools::schema_json(schema);
    let sp = find(schema, "\"name\":\"todo\"") >= 0 && schema[0] == '[';
    if !sp { fails++; }
    print(if sp { "PASS " } else { "FAIL " }, "schema_json (", schema.len, " bytes)");

    run(cfg, "bash", """{"command":"echo hello; pwd"}""", true, "tmp_tools");
    run(cfg, "bash", """{"command":"exit 3"}""", true, "[exit code 3]");
    run(cfg, "bash", """{"command":"sleep 2","timeout_ms":200}""", false, "timed out");
    run(cfg, "bash", """{"command":"yes | head -c 100000"}""", true, "output truncated");
    run(cfg, "bash", """{"command":"echo FIRSTLINE; yes | head -c 100000; echo LASTLINE"}""", true, "FIRSTLINE");
    run(cfg, "bash", """{"command":"echo FIRSTLINE; yes | head -c 100000; echo LASTLINE"}""", true, "LASTLINE");
    run(cfg, "bash", """{"command":"yes | head -c 100000"}""", true, "70000 bytes left out");
    run(cfg, "bash", """{"command":"yes 0123456789abcdef | head -c 40000000"}""", true, "39970000 bytes left out");
    run(cfg, "write", """{"file_path":"a/b/c.txt","content":"one\ntwo\nthree\ntwo\n"}""", true, "created 18 bytes");
    run(cfg, "read", """{"file_path":"a/b/c.txt"}""", true, "     3\tthree");
    run(cfg, "read", """{"file_path":"a/b/c.txt","start_line":2,"limit":1}""", true, "     2\ttwo");
    run(cfg, "read", """{"file_path":"nope.txt"}""", false, "cannot read");
    // limits are named: the rest of a long file, and a file too large to search whole
    sys::run(str("mkdir -p ", dir, "/a/lim && cd ", dir, "/a/lim && seq 1 2500 > long.txt && { head -c 4500000 /dev/zero | tr '\\0' 'a'; echo; echo NEEDLE_AT_END; } > big.txt && echo NEEDLE_SMALL > small.txt"), "", 20000, rm);
    run(cfg, "read", """{"file_path":"a/lim/long.txt"}""", true, "[lines 1-2000 of 2500 shown; read on with start_line 2001]");
    run(cfg, "read", """{"file_path":"a/lim/long.txt","start_line":2001}""", true, "  2500\t2500");
    run(cfg, "read", """{"file_path":"a/lim/long.txt","start_line":10,"limit":5}""", true, "[lines 10-14 of 2500 shown; read on with start_line 15]");
    run(cfg, "grep", """{"query":"NEEDLE_AT_END","path":"a/lim/big.txt"}""", true, "[only the first 4 MB of 1 large file was searched: ");
    run(cfg, "grep", """{"query":"NEEDLE_SMALL","path":"a/lim/small.txt"}""", true, "small.txt:1:NEEDLE_SMALL");
    run(cfg, "edit", """{"file_path":"a/b/c.txt","old_string":"two","new_string":"2"}""", false, "occurs 2 times");
    run(cfg, "edit", """{"file_path":"a/b/c.txt","old_string":"three","new_string":"3"}""", true, "replaced 1");
    run(cfg, "edit", """{"file_path":"a/b/c.txt","old_string":"two","new_string":"2","replace_all":true}""", true, "replaced 2");
    run(cfg, "edit", """{"file_path":"a/b/c.txt","old_string":"zzz","new_string":"y"}""", false, "not found");
    run(cfg, "read", """{"file_path":"a/b/c.txt"}""", true, "     2\t2");
    run(cfg, "write", """{"file_path":"src/main.rs","content":"fn main() {\n    println!(\"hi\");\n}\n"}""", true, "created");
    run(cfg, "write", """{"file_path":"node_modules/x.rs","content":"fn main() {}\n"}""", true, "created");
    run(cfg, "grep", """{"query":"main"}""", true, "src/main.rs:1:fn main() {");
    run(cfg, "grep", """{"query":"print\\w+!","regex":true}""", true, "src/main.rs:2:");
    run(cfg, "grep", """{"query":"two","glob":"*.rs"}""", true, "no matches");
    run(cfg, "grep", """{"query":"(","regex":true}""", false, "regex");
    run(cfg, "glob", """{"pattern":"*.rs"}""", true, "src/main.rs");
    run(cfg, "glob", """{"pattern":"**/*.txt"}""", true, "a/b/c.txt");
    run(cfg, "glob", """{"pattern":"a/*/c.?xt"}""", true, "a/b/c.txt");
    run(cfg, "ls", """{}""", true, "a/\nnode_modules/\nsrc/");
    run(cfg, "ls", """{"path":"a/b"}""", true, "c.txt");
    run(cfg, "todo", """{"action":"add","content":"write tests"}""", true, "[ ] 1. write tests");
    run(cfg, "todo", """{"action":"add","content":"ship"}""", true, "[ ] 2. ship");
    run(cfg, "todo", """{"action":"update","id":1,"status":"completed"}""", true, "[x] 1. write tests");
    run(cfg, "todo", """{"action":"update","id":9,"status":"completed"}""", false, "no todo");
    run(cfg, "todo", """{"action":"list"}""", true, "[ ] 2. ship");
    // F2 confinement
    sys::run(str("mkdir -p ", dir, "/../tmp_tools_out && ln -sf ", dir, "/../tmp_tools_out ", dir, "/esc && ln -sf /nonexistent/zz ", dir, "/dang"), "", 5000, rm);
    run(cfg, "write", """{"file_path":"../tmp_tools_evil.txt","content":"x"}""", false, "outside the working directory");
    run(cfg, "write", """{"file_path":"/tmp/jgoose_evil.txt","content":"x"}""", false, "outside the working directory");
    run(cfg, "write", """{"file_path":"~/jgoose_evil.txt","content":"x"}""", false, "outside the working directory");
    run(cfg, "write", """{"file_path":"esc/evil.txt","content":"x"}""", false, "outside the working directory");
    run(cfg, "write", """{"file_path":"dang","content":"x"}""", false, "refused");
    run(cfg, "write", """{"file_path":"a/../a/./ok.txt","content":"x"}""", true, "created 1 bytes");
    run(cfg, "write", """{"file_path":".jgoose/hooks.json","content":"{}"}""", false, "jgoose configuration");
    run(cfg, "read", """{"file_path":"../tmp_tools_out/../tmp_tools/a/ok.txt"}""", true, "     1\tx");
    let esc_ok = !::file_exists(str(dir, "/../tmp_tools_evil.txt")) && !::file_exists(str(dir, "/../tmp_tools_out/evil.txt"));
    if !esc_ok { fails++; }
    print(if esc_ok { "PASS " } else { "FAIL " }, "no files escaped cwd");
    // F11 atomic write keeps mode
    sys::run(str("printf 'echo hi\n' > ", dir, "/x.sh && chmod 755 ", dir, "/x.sh"), "", 5000, rm);
    // x.sh is executable: the tool changes it only with the yes of the gate for this call (tests/tools_program_test.goose)
    var prog: u8[>..] = [];
    tools::program(cfg, "edit", """{"file_path":"x.sh","old_string":"hi","new_string":"yo"}""", false, prog); tools::approve_program(); tools::admit();
    run(cfg, "edit", """{"file_path":"x.sh","old_string":"hi","new_string":"yo"}""", true, "replaced 1");
    var mo: u8[>..] = []; sys::run(str("ls -l ", dir, "/x.sh; ls ", dir), "", 5000, mo);
    let mode_ok = starts_with(mo, "-rwxr-xr-x") && find(mo, ".tmp") < 0;
    if !mode_ok { fails++; }
    print(if mode_ok { "PASS " } else { "FAIL " }, "atomic edit keeps mode, no temp left: ", mo);
    // CRLF
    ::write_file(str(dir, "/w.txt"), "one\r\ntwo\r\nthree\r\n");
    run(cfg, "edit", """{"file_path":"w.txt","old_string":"one\ntwo","new_string":"ONE\nTWO"}""", true, "replaced 1");
    run(cfg, "multiedit", """{"file_path":"w.txt","edits":[{"old_string":"TWO\nthree","new_string":"2\n3"}]}""", true, "applied 1");
    var cr: u8[>..] = []; ::read_file(str(dir, "/w.txt"), cr);
    let cr_ok = cr == "ONE\r\n2\r\n3\r\n";
    if !cr_ok { fails++; }
    print(if cr_ok { "PASS " } else { "FAIL " }, "CRLF edits keep CRLF");
    sys::run(str("rm -rf ", dir, "/../tmp_tools_out"), "", 5000, rm);

    run(cfg, "nope", """{}""", false, "unknown tool");
    run(cfg, "read", """not json""", false, "invalid tool input");

    sys::run(str("rm -rf ", dir), "", 5000, rm);
    if fails == 0 { print("ALL PASS"); } else { print("FAILURES: ", fails); }
    if fails > 0 { exit(1); }
}
