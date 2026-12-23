// Agent tools: undo checkpoints, hooks, websearch, auto-compact trigger.
// Build: goose build tests/agent_tools_test.goose && ./tests/agent_tools_test
import std;
import os;
import src.types;
import src.sys;
import src.tools;
import src.agent;
import src.agent_compact;
import src.undo;
import src.hooks;
import json;

var fails = 0;
fn check(name: const u8[:], pass: bool, detail: const u8[:]) {
    if !pass { fails++; }
    print(if pass { "PASS " } else { "FAIL " }, name, "  ", if detail.len > 400 { detail[..400] } else { detail[..] });
}

fn msg(role: u8, text: const u8[:]) -> jc::Msg {
    var bs: jc::Block[>..] = [];
    bs.push(jc::Block { kind: jc::TEXT, is_error: false, id: "", name: "", text: text });
    return jc::Msg { role: role, blocks: copy(bs) };
}

fn main() {
    var cfg = jc::Config { provider: [], model: [], api_key: [], base_url: [], max_tokens: 0, cwd: [], home: [], session_id: "t1", auto_approve: true, mode: jc::MODE_NORMAL, verbose: false };
    var cwd: u8[>..] = []; sys::getcwd(cwd);
    var dir: u8[>..] = []; dir.append(cwd); dir.append("/tests/tmp_agent_tools");
    var o:   u8[>..] = [];
    sys::run(str("rm -rf ", dir, " && mkdir -p ", dir, "/home ", dir, "/w/.jgoose && printf 'alpha\\nbeta\\n' > ", dir, "/w/a.txt"), "", 10000, o);
    cfg.cwd.append(dir); cfg.cwd.append("/w");
    cfg.home.append(dir); cfg.home.append("/home");
    var out: u8[>..] = []; var denied = false;

    // O1 undo
    undo::begin_turn(cfg, "change a.txt and create b.txt please");
    var ok = agent::exec_tool(cfg, "edit", "{\"file_path\":\"a.txt\",\"old_string\":\"alpha\",\"new_string\":\"ALPHA\"}", out, denied);
    out.clear(); ok = ok && agent::exec_tool(cfg, "write", "{\"file_path\":\"b.txt\",\"content\":\"new\"}", out, denied);
    out.clear(); ok = ok && agent::exec_tool(cfg, "edit", "{\"file_path\":\"a.txt\",\"old_string\":\"beta\",\"new_string\":\"BETA\"}", out, denied);
    var a: u8[>..] = []; ::read_file(str(cfg.cwd, "/a.txt"), a);
    check("undo: edits applied", ok && a == "ALPHA\nBETA\n" && ::file_exists(str(cfg.cwd, "/b.txt")), a);
    var l: u8[>..] = []; undo::list(cfg, l);
    check("undo: list shows checkpoint", find(l, "1. change a.txt and create b.txt please (2 files)") >= 0, l);
    var u: u8[>..] = [];
    let did = undo::undo(cfg, u);
    a.clear(); ::read_file(str(cfg.cwd, "/a.txt"), a);
    check("undo: restores edited file", did && a == "alpha\nbeta\n", u);
    check("undo: deletes created file", !::file_exists(str(cfg.cwd, "/b.txt")), u);
    check("undo: mentions bash not tracked", find(u, "bash") >= 0, u);
    u.clear();
    check("undo: nothing left", !undo::undo(cfg, u), u);
    // unreadable existing file is not recorded as absent
    undo::begin_turn(cfg, "unreadable");
    ::write_file(str(cfg.cwd, "/locked.txt"), "secret");
    sys::run(str("chmod 000 ", cfg.cwd, "/locked.txt"), "", 5000, o);
    var w: u8[>..] = [];
    let sn = undo::snapshot_ok(cfg, str(cfg.cwd, "/./locked.txt"), w);
    u.clear(); undo::undo(cfg, u);
    sys::run(str("chmod 644 ", cfg.cwd, "/locked.txt"), "", 5000, o);
    var uid: u8[>..] = []; sys::run("id -u", "", 5000, uid);
    if trim(uid) == "0" { print("skip undo: unreadable file (root can read mode-000 files)"); }
    else { check("undo: unreadable file skipped, not deleted", !sn && find(w, "cannot read") >= 0 && ::file_exists(str(cfg.cwd, "/locked.txt")), w); }
    // missing backup does not truncate
    undo::begin_turn(cfg, "missing backup");
    ::write_file(str(cfg.cwd, "/m.txt"), "keep");
    undo::snapshot(cfg, str(cfg.cwd, "/m.txt"));
    undo::snapshot(cfg, str(cfg.cwd, "//m.txt"));
    var l2: u8[>..] = []; undo::list(cfg, l2);
    check("undo: path keyed normalized", find(l2, "missing backup (1 files)") >= 0, l2);
    sys::run(str("rm -f ", cfg.home, "/checkpoints/t1/*/f0"), "", 5000, o);
    ::write_file(str(cfg.cwd, "/m.txt"), "changed");
    u.clear(); undo::undo(cfg, u);
    var mm: u8[>..] = []; ::read_file(str(cfg.cwd, "/m.txt"), mm);
    check("undo: missing backup skipped", mm == "changed" && find(u, "backup missing") >= 0, u);
    // a restore that fails keeps the checkpoint, the only copy of the original
    ::make_dir(str(cfg.cwd, "/ro"));
    ::write_file(str(cfg.cwd, "/ro/r.txt"), "original");
    undo::begin_turn(cfg, "read-only folder");
    undo::snapshot(cfg, str(cfg.cwd, "/ro/r.txt"));
    sys::run(str("printf changed > ", cfg.cwd, "/ro/r.txt && chmod 555 ", cfg.cwd, "/ro && chmod 444 ", cfg.cwd, "/ro/r.txt"), "", 5000, o);
    u.clear(); undo::undo(cfg, u);
    var l3: u8[>..] = []; undo::list(cfg, l3);
    if trim(uid) == "0" { print("skip undo: failed restore (root can write to a read-only folder)"); }
    else { check("undo: failed restore keeps the checkpoint", find(u, "FAILED to restore") >= 0 && find(u, "was kept") >= 0 && find(l3, "read-only folder (1 files)") >= 0, str(u, " | ", l3)); }
    sys::run(str("chmod 755 ", cfg.cwd, "/ro && chmod 644 ", cfg.cwd, "/ro/r.txt"), "", 5000, o);
    u.clear(); undo::undo(cfg, u);
    var rr: u8[>..] = []; ::read_file(str(cfg.cwd, "/ro/r.txt"), rr);
    l3.clear(); undo::list(cfg, l3);
    check("undo: a second /undo restores it and removes the checkpoint", rr == "original" && find(l3, "read-only folder") < 0, str(u, " | ", l3));

    // O9 hooks
    ::write_file(str(dir, "/block.sh"), "#!/bin/sh\nin=$(cat)\ncase \"$in\" in *rm*) echo \"no rm allowed\" >&2; exit 2;; esac\nexit 0\n");
    ::write_file(str(dir, "/post.sh"), "#!/bin/sh\ncat > /dev/null\necho 'post hook was here'\n");
    sys::run(str("chmod +x ", dir, "/block.sh ", dir, "/post.sh"), "", 5000, o);
    ::write_file(str(cfg.home, "/hooks.json"), str("{\"hooks\":{\"PreToolUse\":[{\"matcher\":\"bash|edit\",\"hooks\":[{\"type\":\"command\",\"command\":\"", dir, "/block.sh\"}]}]}}"));
    ::write_file(str(cfg.cwd, "/.jgoose/hooks.json"), str("{\"hooks\":{\"PostToolUse\":[{\"matcher\":\"bash\",\"hooks\":[{\"type\":\"command\",\"command\":\"", dir, "/post.sh\"}]}]}}"));
    out.clear(); ok = agent::exec_tool(cfg, "bash", "{\"command\":\"rm a.txt\"}", out, denied);
    check("hooks: PreToolUse exit 2 blocks bash", !ok && find(out, "no rm allowed") >= 0 && ::file_exists(str(cfg.cwd, "/a.txt")), out);
    var nt: u8[>..] = []; hooks::untrusted_notice(cfg, nt);
    check("hooks: untrusted notice", find(nt, "not trusted") >= 0, nt);
    out.clear(); ok = agent::exec_tool(cfg, "bash", "{\"command\":\"echo hello\"}", out, denied);
    check("hooks: untrusted project hook skipped", ok && find(out, "post hook was here") < 0, out);
    var tr: u8[>..] = [];
    check("hooks: trust_project", hooks::trust_project(cfg, tr), tr);
    nt.clear(); hooks::untrusted_notice(cfg, nt);
    check("hooks: notice gone after trust", nt.len == 0, nt);
    out.clear(); ok = agent::exec_tool(cfg, "bash", "{\"command\":\"echo hello\"}", out, denied);
    check("hooks: PostToolUse appends text", ok && find(out, "hello") >= 0 && find(out, "post hook was here") >= 0, out);
    // hooks that fail: reported, and a required one blocks
    ::write_file(str(cfg.home, "/hooks.json"), str("{\"hooks\":{\"PreToolUse\":[{\"matcher\":\"bash\",\"hooks\":[{\"type\":\"command\",\"command\":\"", dir, "/missing.sh\"}]}]}}"));
    var hr: u8[>..] = [];
    check("hooks: a missing hook lets the call through, with a warning", hooks::pre_tool(cfg, "bash", "{\"command\":\"true\"}", hr) && find(hooks::warn, "PreToolUse hook failed") >= 0 && find(hooks::warn, "missing.sh") >= 0, hooks::warn);
    hooks::warn.clear();
    ::write_file(str(cfg.home, "/hooks.json"), str("{\"hooks\":{\"PreToolUse\":[{\"matcher\":\"bash\",\"hooks\":[{\"type\":\"command\",\"required\":true,\"command\":\"", dir, "/missing.sh\"}]}]}}"));
    hr.clear();
    check("hooks: a missing required hook blocks the call", !hooks::pre_tool(cfg, "bash", "{\"command\":\"true\"}", hr) && find(hr, "required PreToolUse hook failed") >= 0, hr);
    // a hook that never reads its input cannot hold the call longer than the timeout
    ::write_file(str(dir, "/deaf.sh"), "#!/bin/sh\nsleep 20\n");
    sys::run(str("chmod +x ", dir, "/deaf.sh"), "", 5000, o);
    ::write_file(str(cfg.home, "/hooks.json"), str("{\"hooks\":{\"PreToolUse\":[{\"matcher\":\"write\",\"hooks\":[{\"type\":\"command\",\"required\":true,\"command\":\"", dir, "/deaf.sh\"}]}]}}"));
    var big: u8[>..] = []; big.append("{\"file_path\":\"x\",\"content\":\"");
    for i in 0..300000 { big.push('a'); }
    big.append("\"}");
    hooks::timeout_ms = 1500; hr.clear();
    let t0 = ::clock();
    let let_through = hooks::pre_tool(cfg, "write", big, hr);
    let took = ::clock() - t0;
    hooks::timeout_ms = 60000;
    check("hooks: a hook that does not read a large input times out on time", !let_through && find(hr, "timed out") >= 0 && took < 5.0, str(hr, " took ", took));
    ::write_file(str(cfg.home, "/hooks.json"), str("{\"hooks\":{\"PreToolUse\":[{\"matcher\":\"bash|edit\",\"hooks\":[{\"type\":\"command\",\"command\":\"", dir, "/block.sh\"}]}]}}"));
    out.clear(); ok = agent::exec_tool(cfg, "ls", "{}", out, denied);
    check("hooks: non-matching tool untouched", ok && find(out, "post hook") < 0, out);
    ::append_file(str(cfg.cwd, "/.jgoose/hooks.json"), " ");
    out.clear(); ok = agent::exec_tool(cfg, "bash", "{\"command\":\"echo hi\"}", out, denied);
    check("hooks: changed project file needs re-trust", ok && find(out, "post hook was here") < 0, out);
    tr.clear(); hooks::trust_project(cfg, tr);
    check("hooks: matcher * and a|b", hooks::matches("*", "x") && hooks::matches("read|bash", "bash") && !hooks::matches("read|bash", "ba"), "");
    var pl:   u8[>..]         = []; hooks::payload("PreToolUse", "bash", "not json \"q\"", "", false, pl);
    var pdoc: json::Node[>..] = []; var pdec: u8[>..] = [];
    let proot, _pe = json::parse(pl, pdoc, pdec);
    check("hooks: payload valid JSON for invalid input", proot != null, pl);
    out.clear(); ok = tools::exec(cfg, "write", "{\"file_path\":\".jgoose/hooks.json\",\"content\":\"{}\"}", out);
    check("hooks: tools cannot write project hooks", !ok, out);
    var st: u8[>..] = []; hooks::status(cfg, st);
    check("hooks: status lists both", find(st, "PreToolUse [bash|edit]") >= 0 && find(st, "PostToolUse [bash]") >= 0, st);

    // O10 websearch (live network: only with LIVE=1; offline parsing is covered by net_unit_test)
    var live: u8[>..] = []; ::env("LIVE", live);
    if live == "1" {
        out.clear(); ok = tools::exec(cfg, "websearch", "{\"query\":\"goose programming language aardappel\",\"max_results\":5}", out);
        check("websearch: live results", ok && find(out, "1. ") >= 0 && find(out, "http") >= 0, out);
    }
    var sc: u8[>..] = []; tools::schema_json(sc);
    check("schema: websearch listed", find(sc, "\"websearch\"") >= 0 && sc[sc.len - 1] == ']', "");

    // O3 auto-compact trigger (tiny fake window; provider unreachable so compaction fails safely)
    var hist: jc::Msg[>..] = [];
    hist.push(msg(jc::USER, "aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa"));
    hist.push(msg(jc::ASSISTANT, "ok"));
    hist.push(msg(jc::USER, "more"));
    var usage = jc::Usage { input_tokens: 0, output_tokens: 0 };
    check("compact: no window, no trigger", agent::context_percent(cfg, hist, usage) == 0, "");
    agent::window_override = 30;
    let pct = agent::context_percent(cfg, hist, usage);
    check("compact: bytes/4 estimate over 80%", pct > 80, str(pct));
    usage.last_input_tokens = 10;
    check("compact: exact tokens under 80%", agent::context_percent(cfg, hist, usage) == 33 && !agent::maybe_compact(cfg, hist, usage), "");
    usage.last_input_tokens = 29;
    cfg.provider.append("openai"); cfg.base_url.append("http://127.0.0.1:9"); cfg.model.append("x");
    let c = agent::maybe_compact(cfg, hist, usage);
    check("compact: triggers, failure leaves history intact", !c && hist.len == 3, "");

    // by now hooks have run, so jgoose itself ignores SIGPIPE: commands must not inherit that
    out.clear(); ok = agent::exec_tool(cfg, "bash", "{\"command\":\"yes | head -n 1; echo rc=$?\"}", out, denied);
    check("bash: a pipeline that closes early ends quietly", ok && find(out, "Broken pipe") < 0 && find(out, "rc=0") >= 0, out);
    // bytes that are not UTF-8 do not reach the conversation
    out.clear(); ok = agent::exec_tool(cfg, "bash", "{\"command\":\"printf 'a\\\\377b\\\\303(c\\\\342\\\\202'\"}", out, denied);
    var bad = false; for c in out { if c == 0xFF { bad = true; } }
    check("tool results are valid UTF-8", ok && !bad && starts_with(out, "a\xEF\xBF\xBDb\xEF\xBF\xBD(c\xEF\xBF\xBD\xEF\xBF\xBD"), out);
    sys::run(str("rm -rf ", dir), "", 10000, o);
    if fails == 0 { print("ALL PASS"); } else { print(fails, " FAILED"); }
}
