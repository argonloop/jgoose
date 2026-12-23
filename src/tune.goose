// `jgoose tune`: other wordings of the system prompt and tool descriptions for one project, kept only if measured better.
// Tasks come from this project's past sessions that had a check (--until), or from --tasks DIR. Every second task is held
// back: the model that proposes wordings never sees those, and a wording that only helps the tasks it was made for fails there.
namespace tune;
import std;
import os;
import json;
import src.types;
import src.sys;
import src.bench;
import src.branch_try;
import src.meta;
import src.session;
import src.replay;
import src.tuned;
import src.tools;
import src.agent;
import src.oneshot;
import src.router;
import src.inj;

let MIN_TASKS: i64 = 4;
let MAX_TASKS: i64 = 16;
let USAGE = "usage:\n  jgoose tune [--budget USD] [--variants N] [--repeat N] [--model M] [--tasks DIR] [--goal TEXT] [--build PATH]\n  jgoose tune --list    the tasks it would use; runs no model\n  jgoose tune show      the wording in use for this project\n  jgoose tune off       go back to the standard wording\n";

let ASK = "You improve the instructions of jgoose, a coding agent in a terminal, for one project. You get its standard instructions, its tools, some of the project's tasks and how often each passed. Propose one wording that should make it pass more tasks, or pass the same tasks with fewer and shorter model requests.\n\nReply with one ```json block and nothing after it:\n{\"system\": \"lines added after the standard instructions\", \"tools\": {\"<tool name>\": \"description that replaces the standard one\"}}\n\nBoth keys may be left out. system has at most 2000 bytes, a description at most 600. Every added word is paid for in every request, so shorter is better. Write what holds for this project in general, never the answer to one task. Do not tell the agent to skip tests, checks or permission questions.";

// Removes a folder this command made (bench's own clean-up).
fn drop(dir: const u8[:]) { let o = bench::Opts {}; var said: u8[>..] = []; bench::tidy(o, dir, dir, said); }

fn sh(cmd: const u8[:]) -> bool { var o: u8[>..] = []; return sys::run(cmd, "", 60000, o) == 0; }

// Turns past sessions of this project into tasks in dir, newest first. note says what was left out and why.
fn session_tasks(cfg: const jc::Config&, dir: const u8[:], note: u8[>..]&) -> i64 {
    var here: u8[>..] = [];
    guard brtry::toplevel(cfg.cwd, here) else { note.append("this is not a git repository, so its sessions have no starting commit\n"); return 0; }
    var names: u8[>..]          = []; ::list_dir(str(cfg.home, "/sessions"), names);
    var ids:   const u8[:][>..] = [];
    each_split(names, '\n') {
        guard ends_with(it, ".meta") && !starts_with(it, "bench-") && !starts_with(it, "improve-");
        ids.push(it[..it.len - 5]);
    };
    var n: i64 = 0; var other = 0; var easy = 0; var seen: u8[>..] = [];
    var i: i64 = ids.len;
    while i > 0 && n < MAX_TASKS {
        i--;
        let id = ids[i];
        var m = meta::M {};
        guard meta::load(cfg, id, m) else { continue; }
        var top: u8[>..] = [];
        guard m.cwd.len > 0 && brtry::toplevel(m.cwd, top) && top == here else { continue; }
        // without a check nobody knows if it was solved; a dirty start cannot be rebuilt; a check in a subfolder would run elsewhere
        guard m.until.len > 0 && m.head.len >= 40 && !m.dirty && m.cwd[..] == here else { other++; continue; }
        var h: jc::Msg[>..] = []; var err: u8[>..] = [];
        guard session::load(cfg, id, h, err) else { other++; continue; }
        var texts: u8[>..] = []; var none: const u8[:][>..] = [];
        guard replay::prompts(h, none, texts) == 1 else { other++; continue; }   // the check belongs to the last prompt, a task has the first
        let key = str(m.head, " ", m.until, " ", texts);
        var dup = false; each_split(seen, 1) { if it == key { dup = true; } };
        guard !dup else { continue; }
        seen.append(key); seen.push(1);
        let name = str("s", n + 10); let td = str(dir, "/", name);
        var said: u8[>..] = []; var files: u8[>..] = [];
        guard bench::make(cfg, id, name, dir, said) == 0 else { other++; continue; }
        ::list_dir(str(td, "/repo"), files);
        ::write_file(str(td, "/check.sh"), str("#!/bin/sh\n", m.until, "\n"));
        let have = trim(files).len > 0;
        var solved = false;
        if have {   // a check that passes before any work measures nothing
            let w = str(dir, "/.start"); var sc: u8[>..] = [];
            solved = sh(str("cp -R ", bench::q(str(td, "/repo")), " ", bench::q(w))) &&
                     bench::run_check(cfg, str(td, "/check.sh"), w, m.taint.len > 0 && !inj::off, sc) == bench::CHECK_PASS;
            drop(w);
        }
        if !have || solved { if solved { easy++; } else { other++; } drop(td); continue; }
        n++;
    }
    if easy > 0 { note.append(str(easy, " not used: the check already passes at the starting commit\n")); }
    if other > 0 { note.append(str(other, " not used: no --until check, uncommitted changes at the start, more than one prompt, or the starting commit is gone\n")); }
    return n;
}

fn head_of(path: const u8[:], cap: i64, out: u8[>..]&) {
    var t: u8[>..] = []; ::read_file(path, t);
    let s = trim(t); out.append(s[..tools::utf8_cut(s, 0, min(cap, s.len))]);
}

fn request(fit: const u8[:], rows: const bench::Line[:], best: const u8[:], tried: const u8[:], goal: const u8[:], out: u8[>..]&) {
    out.append("# Standard instructions\n"); agent::base_prompt(out);
    out.append("\n\n# Tools\n"); tools::schema_json(out);
    out.append("\n\n# Tasks\n");
    var names: u8[>..] = []; bench::list_tasks(fit, "", names);
    each_split(names, '\n') {
        guard it.len > 0;
        let s = bench::side(rows, it);
        out.append(str("## passed ", s.p, " of ", s.r, " runs\n")); head_of(str(fit, "/", it, "/prompt.txt"), 1500, out);
        out.append("\nIt is done when this passes:\n"); head_of(str(fit, "/", it, "/check.sh"), 500, out); out.append("\n\n");
    };
    if best.len > 0 { out.append(str("# Wording to improve on\n", best, "\n\n")); }
    if tried.len > 0 { out.append(str("# Tried before\n", tried, "\n")); }
    out.append("# Goal\n"); out.append(if goal.len > 0 { goal } else { "Pass more tasks, or the same for less." });
}

fn show(text: const u8[:], out: u8[>..]&) {
    var sy: u8[>..] = []; var ds: tuned::Desc[>..] = []; var e: u8[>..] = [];
    guard tuned::parse(text, sy, ds, e) else { out.append(str("not usable: ", e, "\n")); return; }
    if sy.len > 0 { out.append(str("added to the system prompt:\n", sy, "\n")); }
    for x in ds { out.append(str("description of ", x.name, ":\n", x.text, "\n")); }
}

fn cli(cfg0: const jc::Config&, argv: const u8[:][:], out: u8[>..]&) -> i32 {
    var cfg = copy(cfg0);
    ::make_dir(cfg.home);
    var file: u8[>..] = [];
    guard tuned::path_of(cfg, file) else { out.append("tune needs OpenSSL 3.5\n"); return 1; }
    var cur: u8[>..] = []; let has = ::read_file(file, cur);
    if argv.len == 1 && argv[0] == "show" {
        if has { show(cur, out); out.append(str("file: ", file, "\n")); } else { out.append("this project uses the standard wording\n"); }
        return 0;
    }
    if argv.len == 1 && argv[0] == "off" {
        if !has { out.append("this project uses the standard wording\n"); return 0; }
        guard ::write_file_atomic(str(file, ".old"), cur) && ::delete_file(file) else { out.append(str("cannot remove ", file, "\n")); return 1; }
        out.append(str("back to the standard wording; the tuned one is kept in ", file, ".old\n")); return 0;
    }
    var o = bench::Opts {}; var variants: i64 = 3; var budget = 5.0; var goal: u8[>..] = []; var list_only = false;
    var i = 0;
    while i < argv.len {
        let a = argv[i];
        if a == "--list" { list_only = true; i++; continue; }
        guard i + 1 < argv.len else { out.append(USAGE); return 1; }
        let v = argv[i + 1];
        let n, isn = parse_int(v);
        if a == "--tasks" || a == "--build" {
            let p = if v.len > 0 && v[0] == '/' { str(v) } else { str(cfg.cwd, "/", v) };
            let ok = if a == "--tasks" { bench::put(o.tasks, p) } else { bench::put(o.build, p) };
            guard ok else { out.append(str("path too long: ", p, "\n")); return 1; }
        }
        else if a == "--goal" { goal.clear(); goal.append(v); }
        else if a == "--model" { guard v.len <= 128 else { out.append("model id too long\n"); return 1; } o.model.clear(); o.model.append(v); }
        else if a == "--variants" { guard isn && n >= 1 && n <= 8 else { out.append("--variants needs 1 to 8\n"); return 1; } variants = n; }
        else if a == "--repeat" { guard isn && n >= 1 && n <= 10 else { out.append("--repeat needs 1 to 10\n"); return 1; } o.repeat = n; }
        else if a == "--budget" { let b, ok = ::parse_flt(v); guard ok && b > 0.0 else { out.append("--budget needs a positive amount in USD\n"); return 1; } budget = b; }
        else { out.append(USAGE); return 1; }
        i += 2;
    }
    ::make_dir(str(cfg.home, "/bench")); ::make_dir(str(cfg.home, "/bench/results")); ::make_dir(str(cfg.home, "/tuned"));
    let lock = sys::lock_file(str(cfg.home, "/bench/tune.lock"));
    guard lock >= 0 else { out.append("another tune is running\n"); return 1; }
    sys::fd_cloexec(lock);
    let d = str(cfg.home, "/bench/tune");
    if ::is_dir(d) { drop(d); }   // left by one that was killed
    ::make_dir(d); ::make_dir(str(d, "/all")); ::make_dir(str(d, "/fit")); ::make_dir(str(d, "/held"));
    let rc = work(cfg, o, d, file, cur, variants, budget, goal, list_only, out);
    drop(d);
    sys::fd_close(lock);
    return rc;
}

fn work(cfg: jc::Config&, o: bench::Opts&, d: const u8[:], file: const u8[:], cur: const u8[:], variants: i64, budget: f64, goal: const u8[:], list_only: bool, out: u8[>..]&) -> i32 {
    var note: u8[>..] = [];
    if o.tasks.len == 0 {
        ::write_stderr("tune: looking for tasks in past sessions\n");
        session_tasks(cfg, str(d, "/all"), note); bench::put(o.tasks, str(d, "/all"));
    }
    var names: u8[>..] = []; let n = bench::list_tasks(o.tasks, "", names);
    if list_only {
        out.append(str(n, " task", if n == 1 { "" } else { "s" }, "\n"));
        each_split(names, '\n') {
            guard it.len > 0;
            var p: u8[>..] = []; head_of(str(o.tasks, "/", it, "/prompt.txt"), 100, p);
            for &c in p { if c == '\n' { c = ' '; } }
            out.append(str("- ", p, "\n"));
        };
        out.append(note); return 0;
    }
    guard n >= MIN_TASKS else {
        out.append(str("tune needs at least ", MIN_TASKS, " tasks and found ", n, ". Sessions of this project count when they were started with --until CMD on a clean commit. Or pass a folder of tasks with --tasks.\n", note));
        return 1;
    }
    var k = 0;
    each_split(names, '\n') {
        guard it.len > 0;
        let side = if k % 2 == 0 { "/fit/" } else { "/held/" };
        sh(str("ln -s ", bench::q(str(o.tasks, "/", it)), " ", bench::q(str(d, side, it))));
        k++;
    };
    let nf = (n + 1) / 2; let nh = n / 2;
    var err: u8[>..] = []; let model = str(o.model);
    guard oneshot::configure(cfg, model, err) else { out.append(str(err, "\n")); return 1; }
    let sweeps = nf * (1 + variants) + nh * 2;
    var bt: u8[>..] = []; format_flt(bt, budget, 2);
    ::write_stderr(str("tune: ", n, " tasks (", nh, " held back), up to ", sweeps * o.repeat, " agent runs, at most $", bt, "\n"));
    if n < 10 { out.append(str("note: ", n, " tasks are few; a small gain can be chance\n")); }
    let per = budget * 0.9 / sweeps;   // for all repeats of one task; the rest pays the proposals
    let tag = str(cfg.session_id);
    var usage = jc::Usage { 0, 0 };
    router::budget_usd = budget * 0.1;

    // 1. as it is now
    let now = str(d, "/now.json");
    if cur.len > 0 { ::write_file(now, cur); }
    let base = if cur.len > 0 { str(now) } else { str("off") };
    var ra: u8[>..] = [];
    guard measure(cfg, o, str(d, "/fit"), base, str(tag, "-before"), per * nf, ra, out) else { return 1; }
    var rows: bench::Line[>..] = []; bench::read_lines(ra, rows);
    // 2. proposals, each measured against the best so far
    var best:  u8[>..] = []; var best_text: u8[>..] = []; best_text.append(cur);
    var rbest: u8[>..] = []; rbest.append(ra);
    var tried: u8[>..] = [];
    for v in 1..variants + 1 {
        var ask:   u8[>..] = []; request(str(d, "/fit"), rows, best_text, tried, goal, ask);
        var reply: u8[>..] = []; err.clear();
        if !oneshot::ask(cfg, ASK, ask, reply, usage, err) { out.append(str("wording ", v, ": ", err, "\n")); break; }
        var js: u8[>..] = []; oneshot::json_of(reply, js);
        var sy: u8[>..] = []; var ds: tuned::Desc[>..] = []; err.clear();
        if !tuned::parse(js, sy, ds, err) { out.append(str("wording ", v, ": not usable, ", err, "\n")); tried.append(str("- refused: ", err, "\n")); continue; }
        let vf = str(d, "/v", v, ".json"); ::write_file(vf, js);
        var rv: u8[>..] = [];
        guard measure(cfg, o, str(d, "/fit"), vf, str(tag, "-v", v), per * nf, rv, out) else { return 1; }
        var rep: u8[>..] = []; let verdict = bench::compare(rbest, rv, rep);
        let word = if verdict == 0 { "no result" } else { bench::VERDICTS[verdict as i64] };
        out.append(str("wording ", v, ": ", word, "\n"));
        tried.append(str("- ", word, ": ", js, "\n"));
        if verdict == bench::BETTER {
            best.clear(); best.append(vf); best_text.clear(); best_text.append(js); rbest.clear(); rbest.append(rv);
        }
    }
    if best.len == 0 { out.append("no wording was better; nothing changed\n"); costs(usage, out); return 1; }
    // 3. the tasks no wording was made for, then all of them together
    var ha: u8[>..] = []; var hb: u8[>..] = [];
    guard measure(cfg, o, str(d, "/held"), base, str(tag, "-held-before"), per * nh, ha, out) &&
          measure(cfg, o, str(d, "/held"), best, str(tag, "-held-after"), per * nh, hb, out) else { return 1; }
    var hrep: u8[>..] = []; let held = bench::compare(ha, hb, hrep);
    let fa = str(d, "/a.jsonl"); let fb = str(d, "/b.jsonl");
    join(ra, ha, fa); join(rbest, hb, fb);
    let all = bench::compare(fa, fb, out);
    out.append(str("held-back tasks alone: ", if held == 0 { "no result" } else { bench::VERDICTS[held as i64] }, "\n"));
    if all != bench::BETTER || (held != bench::BETTER && held != bench::SAME) {
        out.append("\nnot kept: it has to be better over all tasks and no worse on the held-back ones\n"); costs(usage, out); return 1;
    }
    if cur.len > 0 { ::write_file_atomic(str(file, ".old"), cur); }
    guard ::write_file_atomic(file, best_text) else { out.append(str("cannot write ", file, "\n")); return 1; }
    out.append("\nkept for this project:\n"); show(best_text, out);
    out.append("`jgoose tune off` goes back to the standard wording\n"); costs(usage, out);
    return 0;
}

fn costs(u: const jc::Usage&, out: u8[>..]&) { out.append("cost of the proposals: "); bench::money(out, u.cost_usd); out.push('\n'); }

fn join(a: const u8[:], b: const u8[:], to: const u8[:]) {
    var x: u8[>..] = []; var y: u8[>..] = [];
    ::read_file(a, x); ::read_file(b, y); ::write_file(to, str(x, y));
}

fn measure(cfg: const jc::Config&, o: const bench::Opts&, tasks: const u8[:], wording: const u8[:], name: const u8[:], budget: f64, res: u8[>..]&, out: u8[>..]&) -> bool {
    var b = copy(o); var rep: u8[>..] = [];
    guard bench::put(b.tasks, tasks) && bench::put(b.tuned, wording) && bench::put(b.out, str(cfg.home, "/bench/results/tune-", name, ".jsonl")) else { out.append("path too long\n"); return false; }
    b.label.clear(); b.label.append("tune"); b.budget = budget;
    if bench::run_all(cfg, b, rep, res) { return true; }
    out.append(rep); return false;
}
