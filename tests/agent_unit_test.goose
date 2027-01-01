// test-stdin: 1\n2\n3\n
// Unit tests for agent.goose (permission gate, preprocess), agent_compact.goose, agent_memory.goose,
// undo.goose, hooks.goose, subagent.goose. Offline: compaction talks to tests/fixtures/fake_anthropic_summary.py on 127.0.0.1.
import std;
import os;
import json;
import src.types;
import src.sys;
import src.agent;
import src.agent_compact;
import src.agent_memory;
import src.tools_path;
import src.undo;
import src.hooks;
import src.subagent;
import src.cmd_trust;
import src.proof;

var fails = 0;
fn check(ok: bool, what: const u8[:]) { ::write_stdout("\n"); if !ok { print("FAIL ", what); fails++; } else { print("ok   ", what); } }
fn sh(cmd: const u8[:]) { var o: u8[>..] = []; sys::run(cmd, "", 10000, o); }

fn msg(role: u8, text: const u8[:]) -> jc::Msg {
    var bs: jc::Block[>..] = [];
    bs.push(jc::Block { kind: jc::TEXT, is_error: false, id: "", name: "", text: text });
    return jc::Msg { role: role, blocks: copy(bs) };
}
fn roles(h: const jc::Msg[>..]&) -> u8[>..] {
    var o: u8[>..] = [];
    for m in h { o.push(if m.role == jc::USER { 'u' } else { 'a' }); }
    return o;
}
fn texts(h: const jc::Msg[>..]&) -> u8[>..] {
    var o: u8[>..] = [];
    for m in h { for b in m.blocks { o.append(b.text); o.push('|'); } }
    return o;
}

fn ab(tr: u8[>..]&, role: u8, kind: u8, err: bool, name: const u8[:], text: const u8[:]) {
    let b = jc::Block { kind: kind, is_error: err, id: "", name: name, text: text };
    agent::append_block(tr, role, b, 5);
}

fn main() {
    // Global hooks can run on the first allowed tool call.
    var tmp: u8[>..] = [];
    if sys::run("mktemp -d /tmp/jgoose-agentunit-test.XXXXXXXX", "", 5000, tmp) != 0 {
        print("FAIL could not create private agent test workspace: ", tmp); exit(1);
    }
    let D = trim(tmp);
    if !::make_dir(str(D, "/w")) || !::make_dir(str(D, "/w/.jgoose")) || !::make_dir(str(D, "/home")) {
        print("FAIL could not initialize agent test directories"); exit(1);
    }
    var cfg = jc::Config { provider: "anthropic", model: "fake", api_key: "k", base_url: "http://127.0.0.1:18791", max_tokens: 100, cwd: [], home: [], session_id: "s1", auto_approve: false, mode: jc::MODE_NORMAL, verbose: false };
    cfg.cwd.append(str(D, "/w")); cfg.home.append(str(D, "/home"));

    // ================= agent: permission gate =================
    check(agent::mutating("bash") && agent::mutating("write") && agent::mutating("edit") && agent::mutating("multiedit")
          && agent::mutating("subagent") && agent::mutating("mcp__srv__t"), "mutating tools");
    check(!agent::mutating("read") && !agent::mutating("grep") && !agent::mutating("todo") && !agent::mutating("mcp_x"), "non-mutating tools");
    check(agent::is_edit("write") && agent::is_edit("edit") && agent::is_edit("multiedit") && !agent::is_edit("bash") && !agent::is_edit("subagent"), "is_edit");
    agent::reset_allowed();
    check(!agent::is_allowed("bash"), "is_allowed empty");
    agent::allow("bash"); agent::allow("bash"); agent::allow("edit");
    var al: u8[>..] = []; agent::allowed_list(al);
    check(al == "bash\nedit\n" && agent::is_allowed("bash") && !agent::is_allowed("bas"), "allow dedups, exact match");
    check(subagent::grants == "bash,edit,", "allow syncs subagent grants");
    agent::reset_allowed(); al.clear(); agent::allowed_list(al);
    check(al == "" && subagent::grants == "" && !agent::is_allowed("bash"), "reset_allowed");

    var o: u8[>..] = [];
    check(agent::gate(cfg, "read", "{}", o) == agent::GATE_RUN && o == "", "gate read runs");
    var pc = copy(cfg); pc.mode = jc::MODE_PLAN;
    check(agent::gate(pc, "write", "{}", o) == agent::GATE_REFUSE && find(o, "plan mode") >= 0, "gate plan refuses");
    o.clear(); pc.auto_approve = true;
    check(agent::gate(pc, "bash", "{}", o) == agent::GATE_REFUSE, "gate plan beats auto_approve");
    o.clear(); var ac = copy(cfg); ac.auto_approve = true;
    check(agent::gate(ac, "bash", "{}", o) == agent::GATE_RUN, "gate auto_approve");
    var ec = copy(cfg); ec.mode = jc::MODE_AUTO_EDIT; ec.headless = true;
    check(agent::gate(ec, "edit", "{}", o) == agent::GATE_RUN, "gate auto-edit allows edit");
    check(agent::gate(ec, "bash", "{}", o) == agent::GATE_REFUSE && find(o, "non-interactive") >= 0, "gate headless refuses bash");
    o.clear();
    // interactive: stdin answers 1 (yes), 2 (always), 3 (no)
    check(agent::gate(cfg, "bash", "{\"command\":\"ls\"}", o) == agent::GATE_RUN && !agent::is_allowed("bash"), "gate yes once");
    check(agent::gate(cfg, "write", "{}", o) == agent::GATE_RUN && agent::is_allowed("write"), "gate yes always");
    check(agent::gate(cfg, "write", "{}", o) == agent::GATE_RUN, "gate remembered allow, no prompt");
    var denied = false;
    check(!agent::exec_tool(cfg, "edit", "{}", o, denied) && denied && find(o, "user denied") >= 0, "exec_tool deny sets denied");
    o.clear(); denied = false;
    check(!agent::exec_tool(pc, "bash", "{\"command\":\"echo hi\"}", o, denied) && !denied && find(o, "plan mode") >= 0, "exec_tool plan refuse");
    o.clear();
    check(agent::exec_tool(cfg, "write", "{\"file_path\":\"g.txt\",\"content\":\"G\"}", o, denied) && ::file_exists(str(D, "/w/g.txt")), "exec_tool allowed write runs");
    agent::reset_allowed();

    // ================= agent: preprocess / flush_note / system_prompt =================
    var p: u8[>..] = [];
    check(agent::preprocess(cfg, "hello", p) == 0 && p == "hello", "preprocess passes prompt");
    p.clear();
    check(agent::preprocess(cfg, "## heading", p) == 0 && p == "## heading", "preprocess ## is a prompt");
    p.clear();
    check(agent::preprocess(cfg, "#  remember this ", p) == 1 && p == "", "preprocess #note handled");
    var jm: u8[>..] = []; ::read_file(str(D, "/w/JGOOSE.md"), jm);
    check(jm == "# JGOOSE.md\n\nProject notes for jgoose.\n- remember this\n", "preprocess #note file");
    agent::preprocess(cfg, "#second", p);
    jm.clear(); ::read_file(str(D, "/w/JGOOSE.md"), jm);
    check(ends_with(jm, "- remember this\n- second\n"), "preprocess #note appends");
    check(agent::preprocess(cfg, "!echo out; exit 3", p) == 1 && p == "", "preprocess !cmd handled");
    check(agent::pending_note == "<user-shell-command>\n$ echo out; exit 3\nout\n[exit code 3]\n</user-shell-command>\n", "preprocess !cmd note");
    var hist: jc::Msg[>..] = [];
    hist.push(msg(jc::ASSISTANT, "earlier")); hist.push(msg(jc::USER, "now"));
    agent::flush_note(hist);
    check(roles(hist) == "au" && starts_with(texts(hist), "earlier|<user-shell-command>") && ends_with(texts(hist), "</user-shell-command>\n|now|") && agent::pending_note.len == 0, "flush_note prepends to last user msg");
    var h1: jc::Msg[>..] = []; h1.push(msg(jc::USER, "x"));
    agent::flush_note(h1);
    check(texts(h1) == "x|", "flush_note no-op without note");
    var sp: u8[>..] = []; agent::system_prompt(pc, sp);
    check(find(sp, "`fake`") >= 0 && find(sp, "# Plan mode") >= 0 && find(sp, "# Environment") >= 0 && find(sp, str("# Instructions from ", D, "/w/JGOOSE.md")) >= 0, "system_prompt parts");
    sp.clear(); agent::system_prompt(cfg, sp);
    check(find(sp, "# Plan mode") < 0, "system_prompt normal has no plan section");

    // ================= agent_memory =================
    var rt: u8[>..] = [];
    check(amem::run_trim("printf '  hi  \\n'", "", rt) && rt == "hi", "run_trim trims");
    check(!amem::run_trim("exit 1", "", rt), "run_trim fails on nonzero");
    var gp: u8[>..] = []; amem::global_path(cfg, gp);
    check(gp == str(D, "/home/JGOOSE.md"), "global_path from cfg.home");
    var nh = copy(cfg); nh.home.clear(); gp.clear(); amem::global_path(nh, gp);
    var hm: u8[>..] = []; ::env("HOME", hm);
    check(gp == str(hm, "/.jgoose/JGOOSE.md"), "global_path default");
    ::write_file(str(D, "/w/AGENTS.md"), "agents rules\n\n");
    ::write_file(str(D, "/home/JGOOSE.md"), "global mem");
    var ps: u8[>..] = []; amem::paths(cfg, ps);
    check(ps == str(D, "/w/AGENTS.md\n", D, "/w/JGOOSE.md\n", D, "/home/JGOOSE.md\n"), str("paths order: ", ps));
    var big: u8[>..] = []; for i in 0..25000 { big.push('z'); }
    ::write_file(str(D, "/w/CLAUDE.md"), big);
    var ld: u8[>..] = []; amem::load(cfg, ld);
    check(starts_with(ld, str("\n\n# Instructions from ", D, "/w/AGENTS.md\n\nagents rules\n\n# Instructions from ", D, "/w/CLAUDE.md\n\n")), "load headers + trim_end");
    check(find(ld, "\n... (truncated)") >= 0 && find(ld, "global mem") >= 0 && ld.len < 60000 + 2000, "load caps per file");
    ::delete_file(str(D, "/w/CLAUDE.md"));
    // a project file is read where the check found it, and never through a link that appears later
    {
        let W = str(D, "/w");
        var rw: u8[>..] = []; amem::real(W, rw);
        sh(str("mkdir -p ", D, "/out ", W, "/docs && printf OUTSIDE_MARK > ", D, "/out/secret.md && printf inner > ", W, "/docs/inner.md && printf plain > ", W, "/race.md"));
        sh(str("ln -s docs/inner.md ", W, "/in.md && ln -s ", D, "/out/secret.md ", W, "/out.md"));
        var t: u8[>..] = [];
        check(amem::read_in(rw, str(W, "/in.md"), t) == tpath::AT_OK && t == "inner", str("read_in: a link that stays inside is read: ", t));
        t.clear(); amem::pending.clear();
        check(amem::read_in(rw, str(W, "/out.md"), t) == tpath::AT_LINK && t.len == 0 && find(amem::pending, "/w/out.md: ") > 0, "read_in: a link out of the directory is skipped and noted");
        t.clear();
        check(amem::read_in(rw, str(W, "/none.md"), t) == tpath::AT_ABSENT && t.len == 0, "read_in: no such file");
        var rel: u8[>..] = [];
        check(amem::below(rw, str(W, "/in.md"), rel) && rel == "docs/inner.md", str("below: the physical path under the directory: ", rel));
        sh(str("ln -sfn ", D, "/out/secret.md ", W, "/in.md"));   // the link is turned outside after the check
        t.clear(); amem::pending.clear();
        check(amem::read_below(rw, rel, str(W, "/in.md"), t) == tpath::AT_OK && t == "inner" && amem::pending.len == 0, str("the file that was checked is the one read: ", t));
        rel.clear();
        check(amem::below(rw, str(W, "/race.md"), rel) && rel == "race.md", "below: a plain file");
        sh(str("ln -sfn ", D, "/out/secret.md ", W, "/race.md"));   // the checked file itself becomes a link out
        t.clear();
        check(amem::read_below(rw, rel, str(W, "/race.md"), t) == tpath::AT_LINK && t.len == 0 && find(amem::pending, "/w/race.md: ") > 0, str("a link that appears after the check is not followed, and is noted: ", t));
        rel.clear();
        check(!amem::below(rw, str(D, "/out/secret.md"), rel) && rel.len == 0, "below: a path outside the directory");
        sh(str("rm -f ", W, "/in.md ", W, "/out.md ", W, "/race.md")); amem::pending.clear();
    }
    var ei: u8[>..] = []; amem::env_info(cfg, ei);
    check(find(ei, "\nDate: 20") >= 0 && find(ei, "\nOS: ") >= 0 && find(ei, str("Working directory: ", D, "/w")) >= 0 && find(ei, "Git: not a repository") >= 0, "env_info");

    // ================= agent_compact =================
    var cm = agent::ctext_msg(jc::ASSISTANT, "hey");
    var ch: jc::Msg[>..] = []; ch.push(copy(cm));
    check(roles(ch) == "a" && texts(ch) == "hey|", "ctext_msg");
    var hb: jc::Msg[>..] = [];
    hb.push(msg(jc::USER, "abcd"));
    var tb: jc::Block[>..] = [];
    tb.push(jc::Block { kind: jc::TOOL_USE, is_error: false, id: "i", name: "bash", text: "{}" });
    hb.push(jc::Msg { role: jc::ASSISTANT, blocks: copy(tb) });
    check(agent::history_bytes(hb) == 4 + 4 + 2, "history_bytes counts text+name");
    var us = jc::Usage { input_tokens: 0, output_tokens: 0 };
    agent::window_override = 100;
    check(agent::context_percent(cfg, hb, us) == 2, "context_percent from bytes/4");
    us.last_input_tokens = 90;
    check(agent::context_percent(cfg, hb, us) == 90, "context_percent from last_input_tokens");
    check(agent::transcript_budget(cfg) == 200, "transcript_budget = 2*window");
    var tr: u8[>..] = [];
    ab(tr, jc::USER, jc::TEXT, false, "", "hello world");
    ab(tr, jc::ASSISTANT, jc::TEXT, false, "", "ok");
    ab(tr, jc::ASSISTANT, jc::TOOL_USE, false, "ls", "{}");
    ab(tr, jc::USER, jc::TOOL_RESULT, true, "", "bad");
    ab(tr, jc::USER, jc::TOOL_RESULT, false, "", "fine");
    ab(tr, jc::USER, jc::IMAGE, false, "", "IMG");
    check(tr == "USER: hello ...(truncated)\n\nASSISTANT: ok\n\nTOOL CALL ls: {}\n\nTOOL ERROR: bad\n\nTOOL RESULT: fine\n\n", str("append_block: ", tr));

    let log = str(D, "/req.json");
    var cwd0: u8[>..] = []; sys::getcwd(cwd0);
    let srv = sys::proc_open(str("exec python3 ", cwd0, "/tests/fixtures/fake_anthropic_summary.py 18791 ", log), "", 0);
    var wo: u8[>..] = [];   // wait until the fake server accepts connections
    sys::run("for i in $(seq 150); do curl -s -o /dev/null http://127.0.0.1:18791/ && exit 0; sleep 0.1; done; exit 1", "", 20000, wo);
    var e:     u8[>..]      = [];
    var empty: jc::Msg[>..] = [];
    check(!agent::compact(cfg, empty, us, e) && e == "nothing to compact", "compact empty");
    agent::window_override = 100000;
    var hc: jc::Msg[>..] = [];
    hc.push(msg(jc::USER, "old question")); hc.push(msg(jc::ASSISTANT, "old answer")); hc.push(msg(jc::USER, "new question"));
    e.clear(); us.last_input_tokens = 50;
    let okc = agent::compact(cfg, hc, us, e);
    check(okc && roles(hc) == "uau" && find(texts(hc), "SUMMARY-OK|new question|") >= 0 && us.last_input_tokens == 0, str("compact keeps last user turn: ", e, " ", texts(hc)));
    var rq: u8[>..] = []; ::read_file(log, rq);
    check(find(rq, "USER: old question") >= 0 && find(rq, "ASSISTANT: old answer") >= 0 && find(rq, "new question") < 0, "compact transcript excludes kept tail");
    var hf: jc::Msg[>..] = []; hf.push(msg(jc::USER, "FAIL400 a")); hf.push(msg(jc::ASSISTANT, "b"));
    e.clear();
    check(!agent::compact(cfg, hf, us, e) && e.len > 0 && texts(hf) == "FAIL400 a|b|", "compact failure leaves history");
    // over budget: oldest part dropped
    agent::window_override = 20;   // budget 40 bytes
    var ho: jc::Msg[>..] = []; ho.push(msg(jc::USER, "AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA")); ho.push(msg(jc::ASSISTANT, "tail-answer"));
    e.clear(); rq.clear();
    check(agent::compact(cfg, ho, us, e) && roles(ho) == "ua", "compact over budget ok");
    ::read_file(log, rq);
    check(find(rq, "earlier conversation omitted") >= 0 && find(rq, "tail-answer") >= 0, "compact drops oldest transcript");
    // maybe_compact
    agent::window_override = 1000000;
    var hm2: jc::Msg[>..] = []; hm2.push(msg(jc::USER, "q1")); hm2.push(msg(jc::ASSISTANT, "a1")); hm2.push(msg(jc::USER, "q2")); hm2.push(msg(jc::ASSISTANT, "a2"));
    us.last_input_tokens = 0;
    check(!agent::maybe_compact(cfg, hm2, us) && roles(hm2) == "uaua", "maybe_compact below threshold");
    agent::window_override = 1000; us.last_input_tokens = 900;
    check(agent::maybe_compact(cfg, hm2, us) && roles(hm2) == "uauau" && ends_with(texts(hm2), "q2|a2|Context was compacted automatically. Continue the current task from the summary above.|"), str("maybe_compact ends with user: ", texts(hm2)));
    var hm3: jc::Msg[>..] = []; hm3.push(msg(jc::USER, "FAIL400")); hm3.push(msg(jc::ASSISTANT, "a")); hm3.push(msg(jc::USER, "b"));
    us.last_input_tokens = 900;
    check(!agent::maybe_compact(cfg, hm3, us) && agent::compact_backoff == 10, "maybe_compact failure sets backoff");
    check(!agent::maybe_compact(cfg, hm3, us) && agent::compact_backoff == 9, "maybe_compact backoff counts down");
    agent::compact_backoff = 0; agent::window_override = 0;
    sys::proc_kill(srv); sys::proc_close(srv);

    // ================= undo =================
    sh(str("rm -rf ", D, "/home/checkpoints")); undo::cur_n = 0;   // drop the checkpoint made by exec_tool above
    var sd: u8[>..] = []; undo::session_dir(cfg, sd);
    check(sd == str(D, "/home/checkpoints/s1"), "session_dir");
    var dc = copy(cfg); dc.session_id.clear(); sd.clear(); undo::session_dir(dc, sd);
    check(ends_with(sd, "/checkpoints/default"), "session_dir default");
    check(undo::max_n(cfg) == 0, "max_n none");
    var u: u8[>..] = [];
    check(!undo::undo(cfg, u) && starts_with(u, "nothing to undo"), "undo nothing");
    undo::begin_turn(cfg, "  line1\tline2\nmore 0123456789012345678901234567890123456789012345678901234567890  ");
    check(undo::cur_label.len == 60 && starts_with(undo::cur_label, "line1 line2 more") && undo::cur_n == 0, "begin_turn label sanitized+capped");
    let fA = str(D, "/w/ua.txt"); let fB = str(D, "/w/ub.txt");
    ::write_file(fA, "orig");
    var w: u8[>..] = [];
    check(undo::snapshot_ok(cfg, fA, w) && undo::cur_n == 1 && w == "", "snapshot existing");
    check(undo::snapshot_ok(cfg, str(D, "/w/./ua.txt"), w), "snapshot duplicate (normalized) ok");
    check(undo::snapshot_ok(cfg, fB, w), "snapshot new file");
    var man: u8[>..] = []; ::read_file(str(D, "/home/checkpoints/s1/1/manifest"), man);
    check(man == str("0\tE\t", fA, "\n1\tN\t", fB, "\n"), str("manifest: ", man));
    check(!undo::snapshot_ok(cfg, str(D, "/w/t\tab"), w) && find(w, "tab/newline") >= 0, "snapshot refuses tab path");
    var noh = copy(cfg); noh.home.clear();
    check(undo::snapshot_ok(noh, fA, w), "snapshot disabled without home");
    ::write_file(fA, "changed"); ::write_file(fB, "new");
    undo::begin_turn(cfg, "second");
    undo::snapshot(cfg, fA);
    check(undo::max_n(cfg) == 2, "max_n 2 after second turn");
    var ls: u8[>..] = []; undo::list(cfg, ls);
    check(ls == "2. second (1 files)\n1. line1 line2 more 0123456789012345678901234567890123456789012 (2 files)\n", str("list: ", ls));
    ::write_file(fA, "third");
    u.clear();
    check(undo::undo(cfg, u) && starts_with(u, "undid checkpoint 2 \"second\"") && undo::cur_n == 0, "undo newest");
    var fa: u8[>..] = []; ::read_file(fA, fa);
    check(fa == "changed", "undo restored turn-2 content");
    u.clear();
    check(undo::undo(cfg, u) && find(u, str("deleted ", fB)) >= 0, "undo older");
    fa.clear(); ::read_file(fA, fa);
    check(fa == "orig" && !::file_exists(fB), "undo restored original, deleted new");
    check(undo::max_n(cfg) == 0, "undo removed checkpoint dirs");
    sh(str("mkdir -p ", D, "/rd && touch ", D, "/rd/a ", D, "/rd/b"));
    undo::remove_dir(str(D, "/rd"));
    check(!::is_dir(str(D, "/rd")), "remove_dir");
    undo::mkdirs(str(D, "/mk/a/b"));
    check(::is_dir(str(D, "/mk/a/b")), "mkdirs");
    var cpd: u8[>..] = []; undo::cp_dir(cfg, 7, cpd);
    check(cpd == str(D, "/home/checkpoints/s1/7"), "cp_dir");

    // ================= hooks =================
    var fl: u8[>..] = []; hooks::files(cfg, fl);
    check(fl == str(D, "/home/hooks.json\n", D, "/w/.jgoose/hooks.json\n"), "hooks files");
    var pf: u8[>..] = []; hooks::project_file(cfg, pf);
    check(pf == str(D, "/w/.jgoose/hooks.json"), "project_file");
    check(hooks::matches("", "bash") && hooks::matches("*", "x") && hooks::matches(".*", "x") && hooks::matches(" edit | bash ", "bash") && !hooks::matches("bash", "Bash") && !hooks::matches("bas", "bash"), "matches");
    var pl: u8[>..] = []; hooks::payload("PreToolUse", "bash", " {\"command\":\"ls\"} ", "", false, pl);
    check(pl == "{\"hook_event_name\":\"PreToolUse\",\"tool_name\":\"bash\",\"tool_input\":{\"command\":\"ls\"}}", str("payload json input: ", pl));
    pl.clear(); hooks::payload("PostToolUse", "x", "not json", "res\n", true, pl);
    check(pl == "{\"hook_event_name\":\"PostToolUse\",\"tool_name\":\"x\",\"tool_input\":\"not json\",\"tool_output\":\"res\\n\"}", str("payload raw input: ", pl));
    pl.clear(); hooks::payload("E", "t", "", "", false, pl);
    check(find(pl, "\"tool_input\":{}") >= 0, "payload empty input");
    var ro: u8[>..] = [];
    check(hooks::run_hook(cfg, "cat; exit 2", "IN", ro) == 2 && ro == "IN", "run_hook stdin + exit code");
    ro.clear();
    check(hooks::run_hook(cfg, "pwd", "", ro) == 0 && ends_with(trim(ro), "/w"), "run_hook cwd");
    ::write_file(str(D, "/home/hooks.json"), "{\"hooks\":{\"PreToolUse\":[{\"matcher\":\"bash\",\"hooks\":[{\"type\":\"command\",\"command\":\"echo blocked-by-test; exit 2\"}]},{\"matcher\":\"read\",\"hooks\":[{\"type\":\"command\",\"command\":\"exit 0\"}]}],\"PostToolUse\":[{\"matcher\":\"*\",\"hooks\":[{\"type\":\"command\",\"command\":\"echo post; exit 2\"},{\"type\":\"command\",\"command\":\"true\"}]}]}}");
    var cmds: u8[>..] = [];
    hooks::each_command(cfg, "PreToolUse", "bash") { c => cmds.append(c); cmds.push(';'); };
    check(cmds == "echo blocked-by-test; exit 2;", "each_command filters by matcher");
    var rs: u8[>..] = [];
    check(!hooks::pre_tool(cfg, "bash", "{}", rs) && rs == "blocked by PreToolUse hook (echo blocked-by-test; exit 2): blocked-by-test", str("pre_tool blocks: ", rs));
    rs.clear();
    check(hooks::pre_tool(cfg, "read", "{}", rs) && rs == "", "pre_tool allows");
    var dn = false; rs.clear();
    check(!agent::exec_tool(pc, "bash", "{\"command\":\"true\"}", rs, dn) && !dn && find(rs, "plan mode") >= 0 && find(rs, "hook") < 0, str("plan mode refuses a call before its hooks: ", rs));
    rs.clear(); hooks::post_tool(pc, "bash", "{}", rs, true);
    check(find(rs, "[PostToolUse hook feedback] post") >= 0, "a call that ran gets its PostToolUse hook, also when plan mode came on meanwhile");
    var po: u8[>..] = []; po.append("result");
    hooks::post_tool(cfg, "read", "{}", po, true);
    check(po == "result\n[PostToolUse hook feedback] post", str("post_tool appends: ", po));
    // project hooks need trust
    ::write_file(str(D, "/w/.jgoose/hooks.json"), "{\"hooks\":{\"PreToolUse\":[{\"matcher\":\"ls\",\"hooks\":[{\"command\":\"exit 2\"}]}]}}");
    check(!hooks::project_trusted(cfg), "project untrusted");
    var un: u8[>..] = []; hooks::untrusted_notice(cfg, un);
    check(find(un, "are not trusted") >= 0, "untrusted_notice");
    rs.clear();
    check(hooks::pre_tool(cfg, "ls", "{}", rs), "untrusted project hook does not run");
    var st: u8[>..] = []; hooks::status(cfg, st);
    check(find(st, str(D, "/home/hooks.json:\n  PreToolUse [bash] echo blocked-by-test; exit 2\n")) >= 0 && find(st, "PostToolUse [*] true") >= 0 && find(st, "(UNTRUSTED") >= 0 && find(st, "  PreToolUse [ls] exit 2") >= 0, str("status: ", st));
    var tline: u8[>..] = []; hooks::trust_line(cfg, "abc", tline);
    check(tline == str("616263\t", D, "/w"), "trust_line holds the whole content");
    var tm: u8[>..] = [];
    check(hooks::trust_project(cfg, tm) && starts_with(tm, "trusted project hooks"), "trust_project");
    tm.clear();
    check(hooks::trust_project(cfg, tm) && starts_with(tm, "already trusted"), "trust_project idempotent");
    un.clear(); hooks::untrusted_notice(cfg, un);
    check(hooks::project_trusted(cfg) && un == "", "trusted now");
    rs.clear();
    check(!hooks::pre_tool(cfg, "ls", "{}", rs), "trusted project hook runs");
    ::write_file(str(D, "/w/.jgoose/hooks.json"), "{\"hooks\":{}}");
    check(!hooks::project_trusted(cfg), "changed project file untrusted again");
    ::delete_file(str(D, "/w/.jgoose/hooks.json"));
    tm.clear();
    check(!hooks::trust_project(cfg, tm) && starts_with(tm, "no project hooks file"), "trust_project missing file");
    // one store, two purposes: what /hooks trust records is no MCP trust line, and the other way round
    let X = "{\"mcpServers\":{\"a\":{\"command\":\"true\"}}}";
    let PF = str(D, "/w/.jgoose/hooks.json");
    ::write_file(PF, X);
    tm.clear();
    check(hooks::trust_project(cfg, tm) && hooks::project_trusted(cfg) && !hooks::text_trusted(cfg, str("mcp.json\n", X)) && !hooks::text_trusted(cfg, X), str("hook trust is recorded under its own tag: ", tm));
    ::write_file(PF, str("mcp.json\n", X));
    var tw: bool = hooks::trust_text(cfg, str("mcp.json\n", X));
    check(tw && !hooks::project_trusted(cfg), "an MCP trust line does not trust a hooks file");
    tm.clear();
    check(!hooks::trust_project(cfg, tm) && find(tm, "is not a hooks configuration: json: ") >= 0 && !hooks::project_trusted(cfg), str("trust_project refuses what is not JSON: ", tm));
    ::write_file(PF, "[]");
    tm.clear();
    check(!hooks::trust_project(cfg, tm) && find(tm, "not an object") >= 0 && !hooks::project_trusted(cfg), str("trust_project refuses what is not an object: ", tm));
    ::write_file(PF, "{\"hooks\":{} }");
    tw = hooks::trust_text(cfg, "{\"hooks\":{} }");
    check(tw && !hooks::project_trusted(cfg), "an untagged line from an older version no longer trusts project hooks");
    // whose file: decided on resolved paths. The home directory as project: its .jgoose is the default data directory,
    // so the one file is the user's own under every spelling, and listed once. (No other data directory may lie in
    // the project: jgoose does not start with one, see trust_test.sh.)
    ::write_file(PF, "{\"hooks\":{\"PreToolUse\":[{\"matcher\":\"ls\",\"hooks\":[{\"command\":\"exit 2\"}]}]}}");
    sh(str("mkdir ", D, "/w/x && ln -s ", D, "/w ", D, "/wl"));
    for sp in ["/w/.jgoose", "/w/x/../.jgoose/", "/wl/.jgoose"] {
        let spelling = str(D, sp);
        var ci = jc::Config { provider: "anthropic", model: "fake", api_key: "k", base_url: "", max_tokens: 100, cwd: [], home: [], session_id: "s1", auto_approve: false, mode: jc::MODE_NORMAL, verbose: false };
        ci.cwd.append(str(D, "/w")); ci.home.append(spelling);
        var f2: u8[>..] = []; hooks::files(ci, f2);
        var u2: u8[>..] = []; hooks::untrusted_notice(ci, u2);
        var r1: u8[>..] = [];
        check(f2 == str(spelling, "/hooks.json\n") && u2 == "" && !hooks::is_project(ci, PF) && hooks::overlap(ci, "mcp.json") == hooks::OWN && !hooks::pre_tool(ci, "ls", "{}", r1), str("the home directory as project: ~/.jgoose is the user's own: ", f2));
    }
    // a link in the project to the user's own file is still the user's own, and listed once
    ::delete_file(PF);
    ::write_file(str(D, "/home/hooks.json"), "{\"hooks\":{\"PreToolUse\":[{\"matcher\":\"ls\",\"hooks\":[{\"command\":\"exit 2\"}]}]}}");
    sh(str("ln -s ", D, "/home/hooks.json ", PF));
    fl.clear(); hooks::files(cfg, fl);
    un.clear(); hooks::untrusted_notice(cfg, un);
    rs.clear();
    check(fl == str(D, "/home/hooks.json\n") && un == "" && hooks::overlap(cfg, "hooks.json") == hooks::OWN && !hooks::pre_tool(cfg, "ls", "{}", rs), str("a project link to the user's own hooks file: ", fl));
    ::delete_file(PF);
    check(hooks::overlap(cfg, "hooks.json") == hooks::APART && hooks::overlap(cfg, "mcp.json") == hooks::APART, "two files apart");
    ::write_file(str(D, "/home/hooks.json"), "{bad");
    st.clear(); hooks::status(cfg, st);
    check(find(st, "invalid JSON") >= 0, "status invalid json");
    ::delete_file(str(D, "/home/hooks.json"));
    st.clear(); hooks::status(cfg, st);
    check(starts_with(st, "no hooks configured"), "status none");

    // ================= proof: a check held back by plan mode =================
    proof::check.append("true");
    proof::begin(cfg, "first"); proof::carry(cfg); proof::begin(cfg, "second");
    check(proof::carried(cfg) && proof::task == "first\n\nsecond", str("a held-back check goes on in the next turn: ", proof::task));
    var pv: u8[>..] = []; var pw: u8[>..] = [];
    check(proof::run(cfg, pv, pw) == 0 && proof::carried(cfg), "it stays owed until its receipt is written");
    var nowhere = copy(cfg); nowhere.home.clear(); nowhere.home.append(str(D, "/stub-file/home")); ::write_file(str(D, "/stub-file"), "x");
    check(proof::write_receipt(nowhere, proof::task, pv, 0.0).len > 0 && proof::carried(cfg), "and when the receipt could not be saved");
    check(proof::write_receipt(cfg, proof::task, pv, 0.0).len == 0 && !proof::carried(cfg), "a saved receipt settles it");
    proof::carry(cfg);
    cmdtr::run(cfg, "until", "false");
    check(!proof::carried(cfg), "/until with another command drops it");
    proof::begin(cfg, "third"); check(proof::task == "third", "the next turn starts afresh");
    proof::check.clear();

    // ================= subagent =================
    var pd: u8[..200000] = [];
    subagent::put(pd, "abc");
    check(pd == "abc", "put appends");
    var sj:   u8[>..]         = []; subagent::schema_json(sj);
    var sdoc: json::Node[>..] = []; var sdec: u8[>..] = [];
    let sroot, _se = json::parse(sj[1..], sdoc, sdec);
    let sname, _hn = json::as_string(json::member(sroot, "name"));
    check(sj[0] == ',' && sname == "subagent", "schema_json parses");
    var so: u8[>..] = [];
    check(!subagent::exec(cfg, "{bad", so) && starts_with(so, "invalid input"), "exec invalid json");
    {
        var r: u8[>..] = []; var c = 5.0;
        check(subagent::outcome("noise\n{\"result\":\"done\",\"is_error\":false,\"cost_usd\":0.25}\n", r, c) && r == "done" && c == 0.25, "outcome: result and cost");
        r.clear(); c = 5.0;
        check(!subagent::outcome("{\"result\":\"no\",\"is_error\":true,\"cost_usd\":0}", r, c) && c == 0.0, "outcome: a failed child that reported a cost of 0 spent 0");
        r.clear(); c = 5.0;
        check(!subagent::outcome("killed", r, c) && c < 0.0, "outcome: no result line, no known cost");
    }
    so.clear();
    check(!subagent::exec(cfg, "{}", so) && so == "missing 'tasks'", "exec missing tasks");
    so.clear();
    var many: u8[>..] = []; many.append("{\"tasks\":["); for i in 0..65 { if i > 0 { many.push(','); } many.push('1'); } many.append("]}");
    check(!subagent::exec(cfg, many, so) && find(so, "1-64") >= 0, "exec too many tasks");
    so.clear();
    check(!subagent::exec(cfg, "{\"tasks\":[{\"description\":\"d\"}]}", so) && so == "every task needs a 'prompt'", "exec task without prompt");
    var longm: u8[>..] = []; for i in 0..150 { longm.push('m'); }
    so.clear();
    check(!subagent::exec(cfg, str("{\"tasks\":[{\"prompt\":\"p\"}],\"model\":\"", longm, "\"}"), so) && so == "model id too long", "exec long model");
    let stub = str(D, "/stub.sh");
    ::write_file(stub, str("#!/bin/sh\nprintf '%s\\n' \"$@\" > ", D, "/args.txt\ncat > ", D, "/stdin.txt\necho noise\necho '{\"result\":\"R1\",\"cost_usd\":0.5,\"is_error\":false}'\n"));
    sh(str("chmod +x ", stub));
    subagent::exe_override.append(stub);
    agent::allow("bash"); agent::allow("subagent"); agent::allow("edit");
    var ycfg = copy(cfg); ycfg.auto_approve = true; ycfg.mode = jc::MODE_AUTO_EDIT;
    so.clear();
    check(subagent::exec(ycfg, "{\"tasks\":[{\"prompt\":\"do it\"}],\"model\":\"m1\"}", so), str("exec stub ok: ", so));
    check(starts_with(so, "## Subagent 1: do it\nstatus: ok  cost: $0.5\nR1\n\ntotal cost: $0.5"), str("exec output: ", so));
    var args: u8[>..] = []; ::read_file(str(D, "/args.txt"), args);
    check(find(args, "-p\n-\n--json\n--yes\n--allow\nbash,edit\n--model\nm1@") == 0 && ends_with(args, "\n--mode\nauto-edit\n"), str("exec child args: ", args));
    // the task is the model's text: it is never an argument after -p, where its @paths would be read as files
    var task: u8[>..] = []; ::read_file(str(D, "/stdin.txt"), task);
    check(find(task, "do it\n\nYou are a subagent") == 0 && ends_with(task, "what you did and found.") && find(args, "do it") < 0, str("exec child task on stdin: ", task));
    ::write_file(stub, "#!/bin/sh\necho crash >&2\nexit 4\n");
    so.clear();
    check(!subagent::exec(cfg, "{\"tasks\":[{\"description\":\"bad one\",\"prompt\":\"x\"}]}", so) && find(so, "status: error") >= 0 && find(so, "(no JSON result, exit code 4)") >= 0, str("exec child failure: ", so));
    agent::reset_allowed();

    sh(str("rm -rf ", D));
    print(if fails == 0 { "ALL PASS" } else { "SOME FAILED" });
    if fails > 0 { exit(1); }
}
