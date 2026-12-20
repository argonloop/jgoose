import std;
import os;
import src.types;
import src.config;
import src.session;
import src.ui;

fn check(ok: bool, what: const u8[:]) { if !ok { print("FAIL ", what); exit(1); } print("ok   ", what); }

fn main() {
    // args
    var cfg = config::new_config(); var args = config::new_args(); var err: u8[>..] = [];
    var argv: (const u8[:])[>..] = [];
    argv.push("jgoose"); argv.push("--provider"); argv.push("openrouter"); argv.push("--model"); argv.push("x/y");
    argv.push("--yes"); argv.push("--resume"); argv.push("abc"); argv.push("fix"); argv.push("the bug");
    check(config::load_from(cfg, args, argv, err), "load_from ok");
    check(cfg.provider == "openai", "openrouter maps to openai");
    check(cfg.base_url == "https://openrouter.ai/api/v1", "openrouter base_url");
    check(cfg.model == "x/y", "--model");
    check(cfg.auto_approve, "--yes");
    check(args.resume == "abc", "--resume");
    check(args.prompt == "fix the bug", "prompt joined");
    var c2 = config::new_config(); var a2 = config::new_args(); var e2: u8[>..] = [];
    var bad: (const u8[:])[>..] = []; bad.push("jgoose"); bad.push("--bogus");
    check(!config::load_from(c2, a2, bad, e2), "unknown flag rejected");

    // session round trip
    var id: u8[>..] = []; session::new_id(id);
    print("id   ", id);
    check(id.len == 20, "id shape");
    cfg.session_id.clear(); cfg.session_id.append(id);
    var h:  jc::Msg[>..]   = [];
    var b1: jc::Block[>..] = [];
    b1.push(jc::Block { kind: jc::TEXT, is_error: false, id: [], name: [], text: "hello \"quoted\"\nline2 \\ tab\t" });
    h.push(jc::Msg { role: jc::USER, blocks: copy(b1) });
    var b2: jc::Block[>..] = [];
    b2.push(jc::Block { kind: jc::THINKING, is_error: false, id: [], name: [], text: "hmm" });
    b2.push(jc::Block { kind: jc::TOOL_USE, is_error: false, id: "tu_1", name: "bash", text: "{\"command\":\"ls -la\"}" });
    h.push(jc::Msg { role: jc::ASSISTANT, blocks: copy(b2) });
    var b3: jc::Block[>..] = [];
    b3.push(jc::Block { kind: jc::TOOL_RESULT, is_error: true, id: "tu_1", name: "bash", text: "boom" });
    h.push(jc::Msg { role: jc::USER, blocks: copy(b3) });
    check(session::save(cfg, h), "save");
    var back: jc::Msg[>..] = []; var le: u8[>..] = [];
    check(session::load(cfg, id, back, le), "load");
    var e1: u8[>..] = []; var e3: u8[>..] = [];
    session::encode(h, e1); session::encode(back, e3);
    check(e1 == e3 && back.len == 3, "round trip identical");
    var l: u8[>..] = []; session::list(cfg, l);
    print("list:"); ::write_stdout(l);
    check(l.len > 0, "list nonempty");
    var miss: jc::Msg[>..] = []; var me: u8[>..] = [];
    check(!session::load(cfg, "nope", miss, me), "missing session errors");
    for bad in ["../x", "a/b", "/etc/passwd", "..", "~root", ".hidden"] {
        var e2: u8[>..] = [];
        check(!session::load(cfg, bad, miss, e2) && starts_with(e2, "invalid session id"), str("rejects id ", bad));
    }

    ui::tool_start("bash", "{\"command\":\"ls -la\\nwc\"}");
    ui::tool_end("bash", "a\nb\nc\nd\ne\n", false);
    ui::error("an error line");
    print("ALL PASS");
}
