// `jgoose replay SESSION --model M[,M2]`: gives the prompts of a past session to other models, each in its own git
// worktree at the commit the session started from, and compares result, cost and time. Your files are not touched;
// each run's changes are kept as a patch in <home>/replays/.
namespace replay;
import std;
import os;
import src.types;
import src.sys;
import src.session;
import src.meta;
import src.mcp_rpc;
import src.ui;
import src.branch_try;
import src.gitinfo;
import src.inj;
import src.sandbox;

let DIR = ".jgoose-replay";
let MAX_RUNS: i64 = 12;
let PARALLEL: i64 = 4;

struct Run { model: u8[..160], h: i32, step: i64, state: i32, t0: f64, secs: f64, cost: f64, ok: bool, finished: bool, kept: bool, gd: u8[..1024], stat: u8[..200] }   // state 0 waiting 1 running 2 over

// The prompts a person typed: no tool results and none of jgoose's own messages.
fn prompts(history: const jc::Msg[:], out: const u8[:][>..]&, texts: u8[>..]&) -> i64 {
    var n: i64 = 0;
    for m in history {
        guard m.role == jc::USER;
        var t: u8[>..] = []; var tool = false;
        for b in m.blocks { if b.kind == jc::TOOL_RESULT { tool = true; } if b.kind == jc::TEXT { t.append(b.text); } }
        if tool || t.len == 0 || starts_with(t, "[jgoose]") || starts_with(t, "Context was compacted automatically.") { continue; }
        if n > 0 { texts.push(0); }
        texts.append(t); n++;
    }
    return n;
}

fn num(out: u8[>..]&, v: f64, dec: i64, width: i64) { var t: u8[>..] = []; format_flt(t, v, dec); for _i in t.len..width { out.push(' '); } out.append(t); }
fn col(out: u8[>..]&, s: const u8[:], width: i64) { out.append(s); for _i in s.len..width { out.push(' '); } }

fn cmd(cfg: const jc::Config&, argv: const u8[:][:], out: u8[>..]&) -> bool {
    var id: u8[>..] = []; var models: u8[>..] = []; var until: u8[>..] = []; var at: u8[>..] = []; var runs: i64 = 1;
    var i = 0;
    while i < argv.len {
        let a = argv[i];
        if a == "--model" || a == "--runs" || a == "--until" || a == "--at" {
            guard i + 1 < argv.len else { out.append(str("missing value for ", a, "\n")); return false; }
            let v = argv[i + 1];
            if a == "--model" { if models.len > 0 { models.push(','); } models.append(v); }
            else if a == "--until" { until.append(v); }
            else if a == "--at" { at.append(v); }
            else { let n, ok = parse_int(v); guard ok && n >= 1 && n <= 5 else { out.append("--runs needs 1 to 5\n"); return false; } runs = n; }
            i += 2; continue;
        }
        guard id.len == 0 && a.len > 0 && a[0] != '-' else { out.append(str("replay: unexpected argument: ", a, "\n")); return false; }
        id.append(a); i++;
    }
    guard id.len > 0 && models.len > 0 else { out.append("usage: jgoose replay SESSION --model M[,M2] [--runs N] [--until CMD] [--at COMMIT]\n"); return false; }
    var history: jc::Msg[>..] = []; var err: u8[>..] = [];
    guard session::load(cfg, id, history, err) else { out.append(str(err, "\n")); return false; }
    var texts: u8[>..] = []; var none: const u8[:][>..] = [];
    let np = prompts(history, none, texts);
    guard np > 0 else { out.append("this session has no prompts to replay\n"); return false; }
    if starts_with(texts, "Summary of the conversation so far (compacted)") { out.append("this session was compacted, so its first prompts are gone and it cannot be replayed\n"); return false; }
    var m = meta::M {}; let has_meta = meta::load(cfg, id, m);
    let cwd = if has_meta && m.cwd.len > 0 { m.cwd[..] } else { cfg.cwd[..] };
    var top: u8[>..] = [];
    guard ::is_dir(cwd) && brtry::toplevel(cwd, top) else { out.append(str("replay needs a git repository (", cwd, ")\n")); return false; }
    // the commit to start from
    var want: u8[>..] = [];
    if at.len > 0 { want.append(at); } else if m.head.len > 0 { want.append(m.head); }
    else { want.append("HEAD"); out.append("note: this session did not record its starting commit, so the runs start from HEAD (--at COMMIT picks another)\n"); }
    var q:    u8[>..] = []; mcprpc::shell_quote(q, str(want, "^{commit}"));
    var head: u8[>..] = [];
    guard brtry::git(top, str("rev-parse --verify --end-of-options ", q), head) == 0 else { out.append(str("no such commit: ", want, "\n")); return false; }
    let base = trim(head);
    if m.dirty && at.len == 0 { out.append("note: the original started with uncommitted changes, which the runs do not have\n"); }
    if until.len == 0 { until.append(m.until); }

    var list: Run[>..] = [];
    for md in split(models, ',') {
        let t = trim(md); guard t.len > 0;
        guard t.len <= 160 else { out.append("model id too long\n"); return false; }
        for _r in 0..runs { list.push(Run { model: t, h: -1, step: 1, state: 0, t0: 0.0, secs: 0.0, cost: 0.0, ok: false, finished: false, kept: false, gd: [], stat: [] }); }
    }
    guard list.len >= 1 && list.len <= MAX_RUNS else { out.append(str("replay does 1 to ", MAX_RUNS, " runs at a time\n")); return false; }
    var o: u8[>..] = [];
    let d = str(top, "/", DIR);
    guard brtry::scratch(top, DIR) else { out.append(str("another replay is running or was cut off; if not running, remove ", d, " and run `git worktree prune`\n")); return false; }
    let keep = str(cfg.home, "/replays"); ::make_dir(keep);
    var exe: u8[>..] = []; sys::self_exe(exe);
    let ptexts = split(texts, 0);
    var k = 0;
    for p in ptexts { k++; ::write_file(str(d, "/p", k), p); }
    var tag: u8[>..] = []; session::new_id(tag);
    ::write_stderr(str("replaying ", np, " prompt", if np == 1 { "" } else { "s" }, " in ", list.len, " run", if list.len == 1 { "" } else { "s" }, " from ", base[..min(12, base.len)], "\n"));
    var left = list.len;
    let sub = if cwd.len > top.len && starts_with(cwd, top) { cwd[top.len..] } else { "" };
    // Starts prompt j of run n, which goes on in the session of the prompt before it.
    fn start(model: const u8[:], n: i64, j: i64) -> i32 {
        var c: u8[>..] = [];
        c.append("exec "); mcprpc::shell_quote(c, exe);
        c.append(" -p - --json --yes --model "); mcprpc::shell_quote(c, model);
        c.append(if j == 1 { " --session " } else { " --resume " }); c.append(str(tag, "-r", n));
        var sm: u8[>..] = [];
        if !sandbox::chosen && (!::env("JGOOSE_SANDBOX", sm) || sandbox::parse_mode(sm) < 0) { c.append(" --sandbox"); }
        if until.len > 0 && j == np { c.append(" --until "); mcprpc::shell_quote(c, until); }
        c.append(" < "); mcprpc::shell_quote(c, str(d, "/p", j)); c.append(" > "); mcprpc::shell_quote(c, str(d, "/", n, ".", j, ".json"));
        c.append(" 2>> "); mcprpc::shell_quote(c, str(keep, "/", tag, "-", n, ".log"));
        return sys::proc_open_keys(c, str(d, "/", n, sub), 1);
    }
    while left > 0 {
        var busy = 0; for r in list { if r.state == 1 { busy++; } }
        var n = 0;
        for &r in list {
            n++;
            let w = str(d, "/", n);
            if r.state == 0 && busy < PARALLEL {
                busy++;
                o.clear();
                if brtry::git(top, str("worktree add -q --detach ", DIR, "/", n, " ", base), o) != 0 {
                    ::write_stderr(str("run ", n, ": ", trim(o), "\n")); r.state = 2; left--; continue;
                }
                o.clear(); brtry::git(w, "rev-parse --absolute-git-dir", o); meta::put(r.gd, trim(o), 1024);   // before anything runs in there
                r.t0 = ::time(); r.state = 1;
                r.h = start(r.model, n, 1);
                if r.h < 0 { r.state = 2; left--; }
            } else if r.state == 1 {
                var junk: u8[>..] = [];
                if sys::proc_read(r.h, 30, junk) != 1 {
                    let ended_well = sys::proc_exit_code(r.h) == 0;
                    sys::proc_close(r.h);
                    if ended_well && r.step < np {
                        r.step++; r.h = start(r.model, n, r.step);
                        if r.h >= 0 { continue; }
                    }
                    r.state = 2; left--; r.secs = ::time() - r.t0;
                    r.ok = true; var wary = false;
                    for j in 1..np + 1 {
                        var res = brtry::Result { .. };
                        brtry::read_result(str(d, "/", n, ".", j, ".json"), res);
                        r.cost += res.cost; wary = wary || res.untrusted || !res.ok;
                        if !res.ok || res.is_error { r.ok = false; }
                        if j == np { r.finished = res.ok; ::write_file(str(keep, "/", tag, "-", n, ".txt"), res.text); }
                    }
                    gitinfo::forget();   // the run may have changed the config
                    var fl: u8[>..] = []; if wary && !inj::off { brtry::own_filter(r.gd, w, fl); }
                    if fl.len > 0 { ::write_stderr(str("run ", n, " read untrusted content, and git would run a program of this repository on its files (", fl, ")\n")); }
                    o.clear(); var saved = r.gd.len > 0 && fl.len == 0 && brtry::add_all(r.gd, w, o) == 0;
                    o.clear(); if saved { brtry::git_in(r.gd, w, str(gitinfo::DIFF, "--cached --shortstat ", base), o); }
                    var st: u8[>..] = []; ui::oneline(st, trim(o), 160); r.stat.append(st); if r.stat.len == 0 { r.stat.append("no changes"); }
                    var pq: u8[>..] = []; mcprpc::shell_quote(pq, str(keep, "/", tag, "-", n, ".patch"));
                    o.clear(); if !saved || brtry::git_in(r.gd, w, str(gitinfo::DIFF, "--cached --binary ", base, " > ", pq), o) != 0 {
                        r.ok = false; r.kept = true; r.stat.clear(); r.stat.append("patch not saved");
                    }
                    ::write_stderr(str("run ", n, " (", r.model, ") ", if r.ok { "finished" } else { "failed" }, "\n"));
                }
            }
        }
        if left > 0 { ::sleep_ms(20); }
    }
    var k2 = 0;
    for r in list {
        k2++;
        if r.kept { out.append(str("run ", k2, ": its patch could not be saved, so its files are kept in ", d, "/", k2, " (git worktree remove --force it when done)\n")); continue; }
        o.clear(); brtry::git(top, str("worktree remove --force ", DIR, "/", k2), o);
    }
    undo_dir(d); o.clear(); brtry::git(top, "worktree prune", o);

    // report
    let ck = until.len > 0;
    if ck { out.append(str("check: ", until, "\n")); }
    out.append("\n"); col(out, "run", 6); col(out, "model", 38); col(out, if ck { "check" } else { "status" }, 9); out.append("    cost $      time  changes\n");
    if has_meta {
        col(out, "orig", 6); col(out, m.model, 38); col(out, "-", 9);
        num(out, m.cost, 4, 10); num(out, m.secs, 1, 9); out.append("s  (not recorded)\n");
    }
    var best = 0; var n = 0;
    for r in list { n++; if r.ok && (best == 0 || r.cost < list[best - 1].cost) { best = n; } }
    n = 0;
    for r in list {
        n++;
        col(out, str(n), 6); col(out, r.model, 38); col(out, if r.ok { if ck { "passed" } else { "done" } } else { "FAILED" }, 9);
        num(out, r.cost, 4, 10); num(out, r.secs, 1, 9); out.append(str("s  ", r.stat, "\n"));
    }
    if best > 0 && list.len > 1 { out.append(str("\ncheapest that ", if ck { "passed" } else { "finished" }, ": run ", best, " (", list[best - 1].model, ")\n")); }
    if !ck { out.append("\nno check was given, so \"done\" only means the run ended. --until CMD tells good results from bad ones.\n"); }
    if runs == 1 { out.append("one run per model can be luck; --runs 3 gives a steadier picture.\n"); }
    out.append(str("patches, answers and logs: ", keep, "/", tag, "-*\n"));
    return best > 0;
}

fn undo_dir(d: const u8[:]) {
    var names: u8[>..] = []; ::list_dir(d, names);
    var left = false;   // the worktree of a kept run is still in it: the folder stays, with the .gitignore that hides it
    each_split(names, '\n') {
        guard it.len > 0 && it != ".gitignore";
        if ::is_dir(str(d, "/", it)) { left = true; } else { ::delete_file(str(d, "/", it)); }
    };
    if !left { ::delete_file(str(d, "/.gitignore")); ::delete_dir(d); }
}
