// Unit tests for src/cmd_branch.goose, src/branch_tree.goose, src/branch_try.goose (offline, no git needed).
import std;
import os;
import src.types;
import src.sys;
import src.ui;
import src.config;
import src.session;
import src.cmd_branch;
import src.branch_tree;
import src.branch_try;

var fails = 0;
fn check(ok: bool, what: const u8[:]) { if !ok { print("FAIL ", what); fails++; } else { print("ok   ", what); } }

fn msg(role: u8, text: const u8[:]) -> jc::Msg {
    var bs: jc::Block[>..] = []; bs.push(jc::Block { kind: jc::TEXT, is_error: false, id: "", name: "", text: text });
    return jc::Msg { role: role, blocks: copy(bs) };
}

fn main() {
    // approaches
    var a: const u8[:][>..] = [];
    check(brtry::parse_approaches(" use a map | use a list ", a).len == 0 && a.len == 2, "two approaches");
    var i = 0; for x in a { if i == 0 { check(x == "use a map", "first trimmed"); } else { check(x == "use a list", "second trimmed"); } i++; }
    var b: const u8[:][>..] = []; check(brtry::parse_approaches("only one", b).len > 0, "one approach rejected");
    var c: const u8[:][>..] = []; check(brtry::parse_approaches("a|b|c|d|e", c).len > 0, "five rejected");
    var d: const u8[:][>..] = []; check(brtry::parse_approaches("a| |b", d).len == 0 && d.len == 2, "empty parts skipped");
    var q: u8[>..]          = []; brtry::sq("it's", q); check(q == "'it'\\''s'", "shell quote");

    // sidecar parse
    var p: u8[>..] = []; var at: i64 = 0;
    check(brtree::parse_link("20260101-000000-aaaa\t3\n", p, at) && p == "20260101-000000-aaaa" && at == 3, "parse link");
    var p2: u8[>..] = []; check(!brtree::parse_link("../x\t1", p2, at), "bad parent rejected");
    var p3: u8[>..] = []; check(!brtree::parse_link("abc", p3, at), "no tab rejected");

    // /branch end to end on a temp home
    let home = str("/tmp/jgoose-branch-test-", ::time_ns());
    ::make_dir(home); ::make_dir(str(home, "/sessions"));
    var cfg = config::new_config();
    config::set_provider_defaults(cfg, "anthropic");
    cfg.home.append(home); cfg.cwd.append(home); cfg.session_id.append("20260101-000000-aaaa");
    var h: jc::Msg[>..] = [];
    h.push(msg(jc::USER, "one")); h.push(msg(jc::ASSISTANT, "r1"));
    h.push(msg(jc::USER, "two")); h.push(msg(jc::ASSISTANT, "r2"));
    h.push(msg(jc::USER, "three")); h.push(msg(jc::ASSISTANT, "r3"));
    var u = jc::Usage { 0, 0 };
    var pr: u8[>..] = [];
    check(cmdbr::run(cfg, h, u, "branch", "9", pr) == 0 && h.len == 6, "/branch 9 out of range");
    check(cmdbr::run(cfg, h, u, "branch", "2", pr) == 4, "/branch 2 reloads");
    check(h.len == 4 && cfg.session_id != "20260101-000000-aaaa", "branch keeps 2 exchanges, new id");
    var par: u8[>..] = []; var n: i64 = 0;
    check(brtree::read_link(cfg, cfg.session_id, par, n) && par == "20260101-000000-aaaa" && n == 2, "sidecar written");
    check(::file_exists(str(home, "/sessions/20260101-000000-aaaa.json")), "parent saved");
    var back: jc::Msg[>..] = []; var e: u8[>..] = [];
    check(session::load(cfg, cfg.session_id, back, e) && back.len == 4, "branch saved");
    let first = copy(cfg.session_id);
    ::sleep_ms(5);
    check(cmdbr::run(cfg, h, u, "branch", "", pr) == 4 && h.len == 4, "/branch default latest");
    var t: u8[>..] = []; brtree::tree(cfg, cfg.session_id, t);
    check(starts_with(t, "  20260101-000000-aaaa\n"), "tree root first");
    check(find(t, str("    ", first, "  (forked at message 2)")) >= 0, "tree child");
    check(find(t, str("* ", cfg.session_id)) >= 0, "tree marks current");
    var hb: u8[>..] = []; check(cmdbr::help("try", hb) && cmdbr::help("compare", hb) && !cmdbr::help("nope", hb), "help");
    if fails > 0 { ::exit(1); }
}
