// /until, /guard, /rules, /receipt, /jobs and the subcommands receipt, bg, jobs, replay, fleet.
namespace cmdtr;
import std;
import os;
import src.types;
import src.sys;
import src.ui;
import src.config;
import src.inj;
import src.rules;
import src.proof;
import src.jobs;
import src.replay;
import src.fleet;
import src.bench;
import src.tune;
import src.compile;

// -1 when argv is none of ours.
fn cli() -> i32 {
    let a = ::args();
    guard a.len >= 2 else { return -1; }
    let w = a[1];
    guard w == "receipt" || w == "bg" || w == "jobs" || w == "replay" || w == "fleet" || w == "bench" || w == "improve" || w == "tune" || w == "compile" || w == "__job" else {
        // a background run holds its job's lock; commands it starts must not
        var f: u8[>..] = [];
        if ::env("JGOOSE_LOCK_FD", f) && f.len > 0 { let n, ok = parse_int(f); if ok && n > 2 { sys::fd_cloexec(n as i32); } sys::setenv("JGOOSE_LOCK_FD", ""); }
        return -1;
    }
    var cfg = config::new_config(); config::home_only(cfg); inj::init();
    var rest: const u8[:][>..] = [];
    var i = 2; while i < a.len { rest.push(a[i]); i++; }
    if w == "__job" { return if rest.len == 1 { jobs::runner(cfg, rest[0]) } else { 2 }; }
    var out: u8[>..] = [];
    if w == "compile" {
        guard compile::ours(cfg, rest) else { return -1; }
        let code = compile::cli(cfg, rest, out); ::write_stdout(out); ::flush_stdout(); return code;
    }
    if w == "tune" { let code = tune::cli(cfg, rest, out); ::write_stdout(out); ::flush_stdout(); return code; }
    if w == "bench" || w == "improve" { let code = bench::cli(cfg, w, rest, out); ::write_stdout(out); ::flush_stdout(); return code; }
    let ok = if w == "receipt" { proof::cmd(cfg, rest, out) } else if w == "bg" { jobs::start(cfg, rest, out) }
             else if w == "jobs" { jobs::cmd(cfg, rest, out) } else if w == "replay" { replay::cmd(cfg, rest, out) } else { fleet::cmd(cfg, rest, out) };
    ::write_stdout(out); ::flush_stdout();
    return if ok { 0 } else { 1 };
}

// Splits at spaces. A word in quotes keeps its spaces, for paths.
fn words(s: const u8[:], out: const u8[:][>..]&) {
    var i = 0;
    while i < s.len {
        if s[i] == ' ' { i++; continue; }
        let q = s[i] == '"' || s[i] == '\'';
        let end: u8 = if q { s[i] } else { ' ' };
        if q { i++; }
        var e = i; while e < s.len && s[e] != end { e++; }
        out.push(s[i..e]); i = e + 1;
    }
}
fn run(cfg: jc::Config&, cmd: const u8[:], arg: const u8[:]) -> i32 {
    var out: u8[>..] = []; var ok = true;
    if cmd == "until" {
        if arg == "off" { proof::check.clear(); proof::carry_for.clear(); out.append("check off"); }
        else if arg.len > 2048 { ok = false; out.append("the command is too long"); }
        else if arg.len > 0 { proof::check.clear(); proof::carry_for.clear(); proof::check.append(arg); out.append(str("from now on a turn is done only when this passes: ", arg, "\n(up to ", proof::max_tries, " attempts, /until off stops it)")); }
        else { out.append(if proof::check.len > 0 { str("check: ", proof::check) } else { str("no check set (/until <command>)") }); }
    } else if cmd == "guard" {
        if arg == "off" { inj::off = true; sys::setenv("JGOOSE_GUARD", "off"); inj::harden(cfg); }
        else if arg == "on" { inj::off = false; inj::trusted = false; sys::setenv("JGOOSE_GUARD", ""); inj::harden(cfg); }
        else if arg == "trust" { inj::trusted = true; inj::harden(cfg); }
        else if arg.len > 0 { ok = false; out.append("usage: /guard [on|off|trust]"); }
        if ok { inj::status(cfg, out); }
    } else if cmd == "rules" {
        if arg.len == 0 { rules::list(cfg, out); }
        else {
            let w, r, _f = split_once(arg, ' '); let n, isn = parse_int(trim(r));
            ok = w == "remove" && isn && rules::remove(cfg, n);
            out.append(if ok { "removed" } else { "usage: /rules | /rules remove <n>" });
        }
    } else {
        var rest: const u8[:][>..] = [];
        words(arg, rest);
        ok = if cmd == "receipt" { proof::cmd(cfg, rest, out) } else { jobs::cmd(cfg, rest, out) };
    }
    while out.len > 0 && out[out.len - 1] == '\n' { out.pop(); }
    if ok { ui::info(out); } else { ui::error(out); }
    return 0;
}

fn help(name: const u8[:], out: u8[>..]&) -> bool {
    if name == "until" { out.append("/until <command>\nA turn is finished only when the command exits 0. If it fails, its output goes back to the model, up to 10 times.\nA passed check writes a receipt (see /receipt). /until off stops it."); return true; }
    if name == "guard" { out.append("/guard            show the state\n/guard trust      trust this session although it read untrusted content\n/guard on|off     turn the injection guard on or off\nAfter jgoose read a web page, search results, an MCP answer or a file outside the project, --yes and \"don't ask again\"\nno longer cover shell commands (unless the sandbox contains them: no network, and no write to what git would run later), MCP tools, new sites and outside reads."); return true; }
    if name == "rules" { out.append("/rules            commands that always run in this project\n/rules remove <n> delete one\nA command you approve 5 times in a row can be saved from its question. A rule is that exact command in this directory."); return true; }
    if name == "receipt" { out.append("/receipt                list receipts\n/receipt <file>         show one\n/receipt verify <file>  check its signature and the audit log behind it"); return true; }
    if name == "jobs" { out.append("/jobs                       background runs (start one with: jgoose bg -p TASK --yes)\n/jobs show|log|stop|resume|remove <id>\n/jobs resume                continue every interrupted run"); return true; }
    return false;
}
