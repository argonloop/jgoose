// Agent features: instructions, permission gate, !/# prefixes, multiedit, webfetch.
// Build: goose build tests/agent_features_test.goose && printf '2\n3\n' | ./tests/agent_features_test
// test-stdin: 2\n3\n
import std;
import os;
import src.types;
import src.sys;
import src.tools;
import src.agent;
import src.agent_memory;

var fails = 0;
fn check(name: const u8[:], pass: bool, detail: const u8[:]) {
    if !pass { fails++; }
    print(if pass { "PASS " } else { "FAIL " }, name, "  ", if detail.len > 300 { detail[..300] } else { detail[..] });
}

fn main() {
    var cfg = jc::Config { provider: [], model: [], api_key: [], base_url: [], max_tokens: 0, cwd: [], home: [], session_id: [], auto_approve: false, mode: jc::MODE_NORMAL, verbose: false };
    var cwd: u8[>..] = []; sys::getcwd(cwd);
    var dir: u8[>..] = []; dir.append(cwd); dir.append("/tests/tmp_agent");
    var o:   u8[>..] = [];
    sys::run(str("rm -rf ", dir, " && mkdir -p ", dir, "/sub/home && cd ", dir, " && git init -q && printf 'root agents rule\\n' > AGENTS.md && printf 'sub claude rule\\n' > sub/CLAUDE.md && printf 'global memory note\\n' > sub/home/JGOOSE.md"), "", 10000, o);
    cfg.cwd.append(dir); cfg.cwd.append("/sub");
    cfg.home.append(dir); cfg.home.append("/sub/home");

    // 1. instructions
    var sp: u8[>..] = []; agent::system_prompt(cfg, sp);
    check("instructions: cwd CLAUDE.md", find(sp, "sub claude rule") >= 0 && find(sp, "# Instructions from ") >= 0, "");
    check("instructions: git root AGENTS.md", find(sp, "root agents rule") >= 0, "");
    check("instructions: global JGOOSE.md", find(sp, "global memory note") >= 0, "");
    check("env: date/OS/branch", find(sp, "Date: 20") >= 0 && find(sp, "OS: ") >= 0 && find(sp, "Git branch: ") >= 0, "");

    // 2. gate
    var out: u8[>..] = []; var denied = false;
    var ok = agent::exec_tool(cfg, "ls", "{}", out, denied);
    check("read-only ls never asks", ok && !denied, out);
    cfg.mode = jc::MODE_PLAN;
    out.clear(); ok = agent::exec_tool(cfg, "write", "{\"file_path\":\"p.txt\",\"content\":\"x\"}", out, denied);
    check("plan mode refuses write", !ok && !denied && find(out, "plan mode") >= 0 && !::file_exists(str(cfg.cwd, "/p.txt")), out);
    out.clear(); ok = agent::exec_tool(cfg, "bash", "{\"command\":\"echo hi\"}", out, denied);
    check("plan mode refuses bash", !ok && find(out, "plan mode") >= 0, out);
    var sp2: u8[>..] = []; agent::system_prompt(cfg, sp2);
    check("plan mode in system prompt", find(sp2, "PLAN MODE") >= 0, "");
    cfg.mode = jc::MODE_AUTO_EDIT;
    out.clear(); ok = agent::exec_tool(cfg, "write", "{\"file_path\":\"a.txt\",\"content\":\"one\\ntwo\\nthree\\n\"}", out, denied);
    check("auto-edit writes without asking", ok && ::file_exists(str(cfg.cwd, "/a.txt")), out);
    cfg.mode = jc::MODE_NORMAL;
    // stdin line 1: "2" = yes, don't ask again for bash
    out.clear(); ok = agent::exec_tool(cfg, "bash", "{\"command\":\"echo asked\"}", out, denied);
    check("normal bash asks, choice 2 allows", ok && find(out, "asked") >= 0, out);
    out.clear(); ok = agent::exec_tool(cfg, "bash", "{\"command\":\"echo again\"}", out, denied);
    check("bash session-allowed, no ask", ok && find(out, "again") >= 0, out);
    // stdin line 2: "3" = no
    out.clear(); ok = agent::exec_tool(cfg, "edit", "{\"file_path\":\"a.txt\",\"old_string\":\"one\",\"new_string\":\"1\"}", out, denied);
    check("normal edit asks, choice 3 denies", !ok && denied && find(out, "user denied") >= 0, out);
    cfg.auto_approve = true; denied = false;

    // 3. prefixes
    var p: u8[>..] = [];
    check("plain line is sent", agent::preprocess(cfg, "hello", p) == 0 && p == "hello", p);
    p.clear();
    check("!cmd handled locally", agent::preprocess(cfg, "!echo shellout", p) == 1 && p.len == 0, "");
    check("!cmd output kept for next turn", find(agent::pending_note, "shellout") >= 0, agent::pending_note);
    var hist: jc::Msg[>..] = [];
    hist.push(jc::Msg { role: jc::USER, blocks: [jc::Block { kind: jc::TEXT, is_error: false, id: [], name: [], text: "q" }] });
    agent::flush_note(hist);
    var nb = 0; var has = false;
    for m in hist { for b in m.blocks { nb++; if find(b.text, "shellout") >= 0 { has = true; } } }
    check("note merged into user message", nb == 2 && has && agent::pending_note.len == 0, "");
    check("#note handled locally", agent::preprocess(cfg, "#always run tests", p) == 1, "");
    var jm: u8[>..] = []; ::read_file(str(cfg.cwd, "/JGOOSE.md"), jm);
    check("#note appended to ./JGOOSE.md", find(jm, "- always run tests") >= 0, jm);

    // 4. multiedit
    out.clear(); ok = tools::exec(cfg, "multiedit", "{\"file_path\":\"a.txt\",\"edits\":[{\"old_string\":\"one\",\"new_string\":\"1\"},{\"old_string\":\"three\",\"new_string\":\"3\"}]}", out);
    var a: u8[>..] = []; ::read_file(str(cfg.cwd, "/a.txt"), a);
    check("multiedit applies all", ok && a == "1\ntwo\n3\n", out);
    out.clear(); ok = tools::exec(cfg, "multiedit", "{\"file_path\":\"a.txt\",\"edits\":[{\"old_string\":\"two\",\"new_string\":\"2\"},{\"old_string\":\"missing\",\"new_string\":\"x\"}]}", out);
    a.clear(); ::read_file(str(cfg.cwd, "/a.txt"), a);
    check("multiedit atomic on failure", !ok && a == "1\ntwo\n3\n" && find(out, "edit 2 failed") >= 0, out);
    var sch: u8[>..] = []; tools::schema_json(sch);
    check("schema has multiedit + webfetch", find(sch, "\"multiedit\"") >= 0 && find(sch, "\"webfetch\"") >= 0, "");

    // 5. webfetch
    out.clear(); ok = tools::exec(cfg, "webfetch", "{\"url\":\"https://example.com\"}", out);
    var tls: u8[>..] = []; sys::tls_info(tls);
    if find(tls, "UNAVAILABLE") >= 0 { // TLS library without ML-KEM (e.g. Ubuntu 24.04's OpenSSL 3.0): the policy must refuse
        check("webfetch refused without ML-KEM", !ok && find(out, "has no ML-KEM key exchange") >= 0, out);
    } else {
        check("webfetch example.com", ok && find(out, "Example Domain") >= 0 && find(out, "<") < 0 && find(out, "{") < 0, out);
    }
    out.clear(); ok = tools::exec(cfg, "webfetch", "{\"url\":\"ftp://x\"}", out);
    check("webfetch rejects non-http", !ok, out);

    // 6. todo strip
    out.clear(); tools::exec(cfg, "todo", "{\"action\":\"add\",\"content\":\"first\"}", out);
    tools::exec(cfg, "todo", "{\"action\":\"add\",\"content\":\"second\",\"status\":\"in_progress\"}", out);
    var tl: u8[>..] = []; tools::todo_lines(tl);
    check("todo_lines", tl == "[ ] first\n[~] second\n", tl);

    // 7. auto-compact backoff: after a failure, maybe_compact skips without calling the provider
    {
        agent::window_override = 100;
        var hist: jc::Msg[>..] = [];
        for t in ["one", "two", "three"] { hist.push(agent::ctext_msg(jc::USER, str(t, " ", "xxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxx"))); }
        var us = jc::Usage { 0, 0 };
        agent::compact_backoff = 2;
        let a1 = agent::maybe_compact(cfg, hist, us);
        let a2 = agent::maybe_compact(cfg, hist, us);
        check("compact backoff skips", !a1 && !a2 && agent::compact_backoff == 0 && hist.len == 3, "");
        check("compact budget from window", agent::transcript_budget(cfg) == 200, "");
        agent::window_override = 0;
    }

    if fails == 0 { print("ALL PASS"); } else { print(fails, " FAILED"); }
    if fails > 0 { exit(1); }
}
