// `jgoose bench run|compare|collect` and `jgoose improve`: the self-improvement loop.
// A task is a folder: prompt.txt (what the model is asked), check.sh (exit 0 = done) and repo/ (the starting files,
// may be missing). Each run copies repo/ into a fresh folder, runs a jgoose build there with --yes in the sandbox, then
// runs check.sh from the task folder (never the copy, so the agent cannot change it) with the copy as its directory.
// Results are one JSON line per run. compare says better, worse, same or unclear. improve asks jgoose for one change to
// its own source in a worktree, builds before and after, benches both and keeps the change on a branch only if better.
namespace bench;
import std;
import os;
import json;
import src.types;
import src.sys;
import src.session;
import src.meta;
import src.mcp_rpc;
import src.ui;
import src.branch_try;
import src.sandbox;
import src.replay;
import src.tools_path;

let WORSE:   i32 = 1;
let BETTER:  i32 = 2;
let SAME:    i32 = 3;
let UNCLEAR: i32 = 4;
let VERDICTS = ["", "worse", "better", "same", "unclear"];

let PARALLEL:    i64 = 4;
let MAX_RUNS:    i64 = 300;
let CHECK_MS:    i64 = 120000;
let RUN_SECS:    f64 = 900.0;      // a run that takes longer is stopped and counts as failed
let COST_MARGIN: f64 = 0.05;       // a median cost change smaller than this is noise
let IMPROVE_DIR = ".jgoose-improve";

// ---- pure parts (unit-tested) ----

// pass_*: tasks passed (most of their runs passed). newly_failing: tasks that passed before and do not now.
fn verdict(pass_a: i64, pass_b: i64, newly_failing: i64, cost_a: f64, cost_b: f64) -> i32 {
    if newly_failing > 0 || pass_b < pass_a { return WORSE; }
    let up = if cost_a > 0.0 { cost_b > cost_a * (1.0 + COST_MARGIN) } else { cost_b > 0.0 };
    if up { return UNCLEAR; }
    if pass_b > pass_a { return BETTER; }
    if cost_a > 0.0 && cost_b < cost_a * (1.0 - COST_MARGIN) { return BETTER; }
    return SAME;
}

fn median(v: const f64[:]) -> f64 {
    guard v.len > 0 else { return 0.0; }
    var s: f64[>..] = [];
    for x in v { s.push(x); }
    sort(s[..]);
    let m = s.len / 2;
    return if s.len % 2 == 1 { s[m] } else { (s[m - 1] + s[m]) / 2.0 };
}

struct Line { task: u8[..64] = "", rep: i64 = 0, passed: bool = false, finished: bool = false, skipped: bool = false, cost: f64 = 0.0, secs: f64 = 0.0 }

fn parse_line(s: const u8[:], r: Line&) -> bool {
    let t = trim(s);
    guard t.len > 1 && t[0] == '{' else { return false; }
    var rd = json::reader(t);
    var sc: u8[>..] = [];
    json::each_member(rd) { k =>
        if k == "task" { sc.clear(); let v = json::read_string(rd, sc); r.task.clear(); r.task.append(v[..min(64, v.len)]); }
        else if k == "rep" { r.rep = json::read_number(rd) as i64; }
        else if k == "passed" { r.passed = json::read_bool(rd); }
        else if k == "finished" { r.finished = json::read_bool(rd); }
        else if k == "skipped" { r.skipped = json::read_bool(rd); }
        else if k == "cost_usd" { r.cost = json::read_number(rd); }
        else if k == "seconds" { r.secs = json::read_number(rd); }
        else { json::skip(rd); }
    };
    return json::finish(rd) && r.task.len > 0;
}

// Lowercase letters, digits and dashes: a task name is a folder name and must never be a path.
fn good_name(s: const u8[:]) -> bool {
    guard s.len > 0 && s.len <= 64 && s[0] != '-' else { return false; }
    for c in s { guard (c >= 'a' && c <= 'z') || (c >= '0' && c <= '9') || c == '-' else { return false; } }
    return true;
}

// ---- helpers ----

fn q(s: const u8[:]) -> u8[>..] { var o: u8[>..] = []; mcprpc::shell_quote(o, s); return o; }
fn money(out: u8[>..]&, v: f64) { out.push('$'); format_flt(out, v, 4); }
fn col(out: u8[>..]&, s: const u8[:], width: i64) { out.append(s); for _i in s.len..width { out.push(' '); } }

// The task folder: --tasks, else bench/tasks of the repository here, else <home>/bench/tasks.
fn default_tasks(cfg: const jc::Config&, out: u8[>..]&) {
    var top: u8[>..] = [];
    if brtry::toplevel(cfg.cwd, top) && ::is_dir(str(top, "/bench/tasks")) { out.append(str(top, "/bench/tasks")); return; }
    out.append(str(cfg.home, "/bench/tasks"));
}

// Task folders (with prompt.txt and check.sh), one name per line.
fn list_tasks(dir: const u8[:], only: const u8[:], out: u8[>..]&) -> i64 {
    var names: u8[>..] = [];
    guard ::list_dir(dir, names) else { return 0; }
    var n: i64 = 0;
    each_split(names, '\n') {
        guard it.len > 0 && good_name(it) && (only.len == 0 || it == only);
        guard ::file_exists(str(dir, "/", it, "/prompt.txt")) && ::file_exists(str(dir, "/", it, "/check.sh"));
        out.append(it); out.push('\n'); n++;
    };
    return n;
}

struct Opts { tasks: u8[..1024] = "", build: u8[..1024] = "", model: u8[..160] = "", repeat: i64 = 3, only: u8[..64] = "",
              out: u8[..1024] = "", budget: f64 = -1.0, label: u8[..64] = "", keep: bool = false }

// Runs a task's check in its working copy. The check runs the model's edited code, so it is contained like the run was.
// bench runs before config::load, so sandbox::mode/chosen are not set here: the same env the child reads decides.
fn run_check(cfg: const jc::Config&, check: const u8[:], w: const u8[:], wary: bool, out: u8[>..]&) -> i32 {
    var sm: u8[>..] = [];
    let env_m = if ::env("JGOOSE_SANDBOX", sm) && sm.len > 0 { sandbox::parse_mode(sm) } else { -1 };
    let m = if env_m >= 0 { env_m } else if sandbox::mode != sandbox::OFF { sandbox::mode } else { sandbox::ON };
    var old_env: u8[>..] = perf_home_sandbox();
    let old = sandbox::mode; let old_strict = sandbox::strict;
    var c2 = copy(cfg); c2.cwd.clear(); c2.cwd.append(w);
    var warn: u8[>..] = [];
    sandbox::strict = old_strict || wary;
    let applied = sandbox::apply(c2, m, warn);
    if wary && (!applied || !sandbox::enforced) {
        // the run may have read untrusted content and the sandbox cannot contain the check: do not run it
        sandbox::strict = old_strict;
        var w3: u8[>..] = []; sandbox::apply(cfg, old, w3);
        if old_env.len == 0 { sys::setenv("JGOOSE_SANDBOX", ""); } else { sys::setenv("JGOOSE_SANDBOX", old_env); }
        out.append("check not run: the run may have read untrusted content and the sandbox cannot contain it\n");
        return 1;
    }
    var o: u8[>..] = [];
    let code = sys::run(str("sh ", q(check)), w, CHECK_MS, o);
    sandbox::strict = old_strict;
    var w2: u8[>..] = [];
    sandbox::apply(cfg, old, w2);
    if old_env.len == 0 { sys::setenv("JGOOSE_SANDBOX", ""); } else { sys::setenv("JGOOSE_SANDBOX", old_env); }
    out.append(o);
    return code;
}

fn perf_home_sandbox() -> u8[>..] { var v: u8[>..] = []; ::env("JGOOSE_SANDBOX", v); return v; }

struct Run { task: u8[..64], rep: i64, h: i32, state: i32, t0: f64, secs: f64, cost: f64, share: f64, passed: bool, finished: bool }   // state 0 waiting 1 running 2 over 3 skipped

// Runs every task o.repeat times. results gets the path of the JSON lines. False when nothing could run.
fn run_all(cfg: const jc::Config&, o: const Opts&, report: u8[>..]&, results: u8[>..]&) -> bool {
    var names: u8[>..] = [];
    let nt = list_tasks(o.tasks, o.only, names);
    guard nt > 0 else {
        let named: u8[>..] = if o.only.len > 0 { str(" named ", o.only) } else { "" };
        report.append(str("no tasks in ", o.tasks, named, " (a task is a folder with prompt.txt and check.sh)\n"));
        return false;
    }
    guard nt * o.repeat <= MAX_RUNS else { report.append(str("too many runs: ", nt * o.repeat, " (at most ", MAX_RUNS, ")\n")); return false; }
    var list: Run[>..] = [];
    each_split(names, '\n') {
        guard it.len > 0;
        for r in 0..o.repeat { list.push(Run { task: it, rep: r + 1, h: -1, state: 0, t0: 0.0, secs: 0.0, cost: 0.0, share: 0.0, passed: false, finished: false }); }
    };
    var tag: u8[>..] = []; session::new_id(tag);
    // outside the jgoose home: jgoose refuses to let an agent write in its own home
    var mk: u8[>..] = [];
    guard sys::run("mktemp -d -t jgoose-bench.XXXXXX", "", 10000, mk) == 0 && ::is_dir(trim(mk)) else { report.append(str("cannot create a temporary folder: ", trim(mk), "\n")); return false; }
    let base = trim(mk);
    var build: u8[>..] = [];
    if o.build.len > 0 {
        if o.build[0] == '/' { build.append(o.build); } else { build.append(cfg.cwd); if cfg.cwd.len == 0 || cfg.cwd[cfg.cwd.len - 1] != '/' { build.push('/'); } build.append(o.build); }
    } else { sys::self_exe(build); }
    // the tasks folder is used from a child's temp cwd too, so make it absolute once
    var tdir: u8[>..] = [];
    if o.tasks.len > 0 && o.tasks[0] == '/' { tdir.append(o.tasks); }
    else if o.tasks.len > 0 { tdir.append(cfg.cwd); if cfg.cwd.len == 0 || cfg.cwd[cfg.cwd.len - 1] != '/' { tdir.push('/'); } tdir.append(o.tasks); }
    else { tdir.append(o.tasks); }
    let tasks = if tdir.len > 0 { tdir[..] } else { o.tasks[..] };
    var sm: u8[>..] = [];
    let sandboxed = !sandbox::chosen && (!::env("JGOOSE_SANDBOX", sm) || sandbox::parse_mode(sm) < 0);
    ::write_stderr(str("bench: ", list.len, " run", if list.len == 1 { "" } else { "s" }, " of ", nt, " task", if nt == 1 { "" } else { "s" }, " with ", build, "\n"));
    var spent = 0.0; var left = list.len; var sc: u8[>..] = [];
    while left > 0 {
        var busy = 0; for r in list { if r.state == 1 { busy++; } }
        var n = 0;
        for &r in list {
            n++;
            let w = str(base, "/", n);
            let td = str(tasks, "/", r.task);
            // the budget is shared: count what running children may still spend, so parallel runs cannot overshoot
            var committed = spent; for q in list { if q.state == 1 { committed += q.share; } }
            if r.state == 0 && o.budget >= 0.0 && committed >= o.budget { r.state = 3; left--; continue; }
            if r.state == 0 && busy < PARALLEL {
                busy++;
                ::make_dir(w);
                sc.clear();
                if ::is_dir(str(td, "/repo")) { sys::run(str("cp -R ", q(str(td, "/repo/.")), " ", q(w)), "", 60000, sc); }
                sc.clear();
                sys::run(str(sys::GIT, " init -q && ", sys::GIT, " add -A && ", sys::GIT, " -c user.name=bench -c user.email=bench@localhost -c commit.gpgsign=false -c core.hooksPath=/dev/null commit -qm start --allow-empty"), w, 60000, sc);
                var c: u8[>..] = [];
                c.append(q(build)); c.append(" -p - --json --yes --session "); c.append(q(str("bench-", tag, "-", n)));
                if sandboxed { c.append(" --sandbox"); }
                if o.model.len > 0 { c.append(" --model "); c.append(q(o.model)); }
                r.share = 0.0;
                if o.budget >= 0.0 {
                    // everything not yet spoken for, split over the runs still to start (this one included)
                    let room = max(0.0, o.budget - committed);
                    var left_now = 0; for q in list { if q.state == 0 || q.state == 1 { left_now++; } }
                    r.share = if left_now > 0 { room / left_now } else { room };
                    if r.share < 0.0001 { r.share = 0.0001; }
                    var b: u8[>..] = []; format_flt(b, r.share, 4); c.append(" --budget "); c.append(b);
                }
                c.append(" < "); c.append(q(str(td, "/prompt.txt")));
                c.append(" > "); c.append(q(str(base, "/", n, ".json"))); c.append(" 2> "); c.append(q(str(base, "/", n, ".log")));
                r.t0 = ::time(); r.state = 1;
                r.h = sys::proc_open(c, w, 1);
                if r.h < 0 { r.state = 2; left--; }
            } else if r.state == 1 {
                var junk: u8[>..] = [];
                let late = ::time() - r.t0 > RUN_SECS;
                if late {
                    // SIGTERM first so the child stops its bash/MCP process groups, then SIGKILL
                    sys::proc_term(r.h);
                    var quiet: u8[>..] = [];
                    var k = 0; while k < 20 && sys::proc_read(r.h, 50, quiet) == 1 { k++; quiet.clear(); }
                    sys::proc_kill(r.h);
                }
                if late || sys::proc_read(r.h, 30, junk) != 1 {
                    sys::proc_close(r.h); r.state = 2; left--; r.secs = ::time() - r.t0;
                    var res = brtry::Result { ok: false, is_error: false, cost: 0.0, text: [] };
                    brtry::read_result(str(base, "/", n, ".json"), res);
                    r.cost = res.cost; spent += res.cost; r.share = 0.0;
                    r.finished = !late && res.ok && !res.is_error;
                    sc.clear();
                    // the check runs the model's edited code: contain it the same way the run was contained
                    r.passed = !late && run_check(cfg, str(td, "/check.sh"), w, !res.ok || res.untrusted, sc) == 0;
                }
            }
        }
        if left > 0 { ::sleep_ms(20); }
    }
    // results
    if o.out.len > 0 { results.append(o.out); }
    else { ::make_dir(str(cfg.home, "/bench")); ::make_dir(str(cfg.home, "/bench/results")); results.append(str(cfg.home, "/bench/results/", tag, ".jsonl")); }
    var lines: u8[>..] = [];
    var label: u8[>..] = []; label.append(if o.label.len > 0 { o.label[..] } else { build[..] });
    for r in list {
        guard r.state == 2 || r.state == 3;
        lines.append("{"); json::format_key(lines, "task"); json::format_string(lines, r.task);
        lines.push(','); json::format_key(lines, "rep"); json::format_int(lines, r.rep);
        lines.push(','); json::format_key(lines, "build"); json::format_string(lines, label);
        lines.push(','); json::format_key(lines, "model"); json::format_string(lines, if o.model.len > 0 { o.model[..] } else { "default" });
        lines.push(','); json::format_key(lines, "passed"); json::format_bool(lines, r.passed);
        lines.push(','); json::format_key(lines, "finished"); json::format_bool(lines, r.finished);
        if r.state == 3 { lines.push(','); json::format_key(lines, "skipped"); json::format_bool(lines, true); }
        lines.push(','); json::format_key(lines, "cost_usd"); format_flt(lines, r.cost, 6);
        lines.push(','); json::format_key(lines, "seconds"); format_flt(lines, r.secs, 1);
        lines.append("}\n");
    }
    guard ::write_file(results, lines) else {
        report.append(str("cannot write ", results, "\n"));
        if !o.keep { sc.clear(); sys::run(str("rm -rf ", q(base)), "", 120000, sc); }
        else { report.append(str("working folders kept in ", base, "\n")); }
        return false;
    }
    if o.keep { report.append(str("working folders kept in ", base, "\n")); }
    else { sc.clear(); sys::run(str("rm -rf ", q(base)), "", 120000, sc); }
    // table
    report.append("\n"); col(report, "task", 28); report.append("passed  median cost  median time\n");
    var passed_tasks = 0; var all_cost: f64[>..] = []; var total = 0.0; var skipped = 0;
    each_split(names, '\n') {
        guard it.len > 0;
        var k = 0; var runs = 0; var cs: f64[>..] = []; var ts: f64[>..] = [];
        for r in list {
            if r.task[..] == it && r.state == 3 { skipped++; }
            guard r.task[..] == it && r.state == 2;
            runs++; if r.passed { k++; } cs.push(r.cost); ts.push(r.secs); all_cost.push(r.cost); total += r.cost;
        }
        if runs > 0 && k * 2 > runs { passed_tasks++; }
        col(report, it, 28); col(report, str(k, "/", runs), 8);
        var m: u8[>..] = []; money(m, median(cs)); col(report, m, 13); format_flt(report, median(ts), 1); report.append("s\n");
    };
    report.append(str("\ntasks passed: ", passed_tasks, " of ", nt, " (a task passes when most of its runs do)\n"));
    report.append("median cost per run: "); money(report, median(all_cost)); report.append("   total: "); money(report, total); report.append("\n");
    if skipped > 0 { report.append(str(skipped, " run", if skipped == 1 { " was" } else { "s were" }, " skipped: the budget ran out\n")); }
    report.append(str("results: ", results, "\n"));
    return true;
}

struct Agg { task: u8[..64], ra: i64, pa: i64, rb: i64, pb: i64 }

fn read_lines(path: const u8[:], side: i64, aggs: Agg[>..]&, costs: f64[>..]&, rows: i64&) -> bool {
    var t: u8[>..] = [];
    guard ::read_file(path, t) else { return false; }
    each_split(t, '\n') {
        var l = Line {};
        guard parse_line(it, l);
        guard !l.skipped;   // a repeat the budget never ran is not an observation
        rows++;
        if l.finished { costs.push(l.cost); }   // a run with no result has an unknown cost, not a zero one
        var found = false;
        for &a in aggs {
            guard a.task[..] == l.task[..];
            found = true;
            if side == 0 { a.ra++; if l.passed { a.pa++; } } else { a.rb++; if l.passed { a.pb++; } }
        }
        if !found {
            aggs.push(Agg { task: l.task, ra: if side == 0 { 1 } else { 0 }, pa: if side == 0 && l.passed { 1 } else { 0 },
                            rb: if side == 1 { 1 } else { 0 }, pb: if side == 1 && l.passed { 1 } else { 0 } });
        }
    };
    return true;
}

// Compares two result files. Returns the verdict, or 0 when a file cannot be read.
fn compare(a: const u8[:], b: const u8[:], report: u8[>..]&) -> i32 {
    var aggs: Agg[>..] = []; var ca: f64[>..] = []; var cb: f64[>..] = []; var ra: i64 = 0; var rb: i64 = 0;
    guard read_lines(a, 0, aggs, ca, ra) else { report.append(str("cannot read ", a, "\n")); return 0; }
    guard read_lines(b, 1, aggs, cb, rb) else { report.append(str("cannot read ", b, "\n")); return 0; }
    guard ra > 0 else { report.append(str("no results in ", a, "\n")); return 0; }
    guard rb > 0 else { report.append(str("no results in ", b, "\n")); return 0; }
    var pass_a = 0; var pass_b = 0; var newly: u8[>..] = []; var nnew = 0;
    report.append("\n"); col(report, "task", 28); report.append("before  after\n");
    for g in aggs {
        let ok_a = g.ra > 0 && g.pa * 2 > g.ra;
        let ok_b = g.rb > 0 && g.pb * 2 > g.rb;
        if ok_a { pass_a++; }
        if ok_b { pass_b++; }
        if ok_a && !ok_b { nnew++; if newly.len > 0 { newly.append(", "); } newly.append(g.task); if g.rb == 0 { newly.append(" (not run)"); } }
        col(report, g.task, 28); let before: u8[>..] = if g.ra > 0 { str(g.pa, "/", g.ra) } else { "-" }; col(report, before, 8);
        let after: u8[>..] = if g.rb > 0 { str(g.pb, "/", g.rb) } else { "-" }; report.append(after); report.append("\n");
    }
    // a side with an unknown cost (some run has no readable result) must not read as cheaper: no cost rule fires
    let cost_known = ca.len == ra && cb.len == rb;
    let da = median(ca); let db = median(cb);
    let ma = if cost_known { da } else { 0.0 };
    let mb = if cost_known { db } else { 0.0 };
    report.append(str("\ntasks passed: ", pass_a, " -> ", pass_b, "\nmedian cost per run: "));
    if ca.len != ra { report.append("unknown"); } else { money(report, da); }
    report.append(" -> ");
    if cb.len != rb { report.append("unknown"); } else { money(report, db); }
    report.append("\n");
    if nnew > 0 { report.append(str("newly failing: ", newly, "\n")); }
    let v = verdict(pass_a, pass_b, nnew, ma, mb);
    report.append(str("verdict: ", VERDICTS[v as i64], "\n"));
    if v == UNCLEAR { report.append("(results did not get worse, but the cost went up by more than 5%)\n"); }
    return v;
}

// ---- collect: failed sessions that could become tasks ----

fn reason(h: const jc::Msg[:], out: u8[>..]&) {
    var last_empty = false;
    for m in h {
        var text = false;
        for b in m.blocks {
            if b.kind == jc::TOOL_RESULT && find(b.text, "[cancelled by user]") >= 0 { out.clear(); out.append("stopped"); }
            if m.role == jc::USER && b.kind == jc::TEXT && starts_with(b.text, "[jgoose] The check failed") { out.clear(); out.append("check failed"); }
            if m.role == jc::USER && b.kind == jc::TEXT && starts_with(b.text, "[jgoose] Your reply was cut off") { out.clear(); out.append("cut off"); }
            if (b.kind == jc::TEXT && trim(b.text).len > 0) || b.kind == jc::TOOL_USE { text = true; }
        }
        if m.role == jc::ASSISTANT { last_empty = !text; }
    }
    if out.len == 0 && last_empty { out.append("empty reply"); }
}

fn collect(cfg: const jc::Config&, argv: const u8[:][:], out: u8[>..]&) -> i32 {
    var make_id: u8[>..] = []; var make_name: u8[>..] = []; var tasks: u8[>..] = [];
    var i = 0;
    while i < argv.len {
        let a = argv[i];
        if a == "--make" && i + 2 < argv.len { make_id.append(argv[i + 1]); make_name.append(argv[i + 2]); i += 3; continue; }
        if a == "--tasks" && i + 1 < argv.len { tasks.append(argv[i + 1]); i += 2; continue; }
        out.append(str("usage: jgoose bench collect [--make SESSION NAME] [--tasks DIR]\n")); return 1;
    }
    if make_id.len > 0 { return make(cfg, make_id, make_name, tasks, out); }
    var names: u8[>..] = [];
    ::list_dir(str(cfg.home, "/sessions"), names);
    var n = 0; var unread = 0;
    each_split(names, '\n') {
        guard ends_with(it, ".json") && !starts_with(it, "bench-") && !starts_with(it, "improve-");
        let id = it[..it.len - 5];
        var dashes = 0; for c in id { if c == '-' { dashes++; } }
        guard dashes == 2;   // replay runs and other generated sessions have longer ids
        var h: jc::Msg[>..] = []; var err: u8[>..] = [];
        let loaded = session::load(cfg, id, h, err);
        if !loaded { unread++; }
        guard loaded;
        var why: u8[>..] = []; reason(h, why);
        guard why.len > 0;
        var texts: u8[>..] = []; var none: const u8[:][>..] = [];
        guard replay::prompts(h, none, texts) > 0;
        let first = split(texts, 0)[0];
        var m = meta::M {}; meta::load(cfg, id, m);
        if n == 0 { out.append("failed runs you could turn into tasks (jgoose bench collect --make SESSION NAME):\n\n"); }
        n++;
        col(out, id, 22); col(out, why, 14); col(out, m.model, 34);
        var p: u8[>..] = []; ui::oneline(p, first, 60); out.append(p); out.push('\n');
    };
    if n == 0 { out.append("no failed runs found\n"); }
    if unread > 0 { out.append(str("\n", unread, " session", if unread == 1 { " could" } else { "s could" }, " not be read (sealed with keys from another machine, or damaged)\n")); }
    return 0;
}

let CHECK_TEMPLATE = "#!/bin/sh\n# Exit 0 only when the task is done. Runs with the task's working copy as its directory.\necho 'write the check for this task in check.sh' >&2\nexit 1\n";

fn make(cfg: const jc::Config&, id: const u8[:], name: const u8[:], tasks_arg: const u8[:], out: u8[>..]&) -> i32 {
    guard good_name(name) else { out.append(str("bad task name: ", name, " (lowercase letters, digits and dashes)\n")); return 1; }
    var dir: u8[>..] = [];
    if tasks_arg.len > 0 {
        if tasks_arg[0] == '/' { dir.append(tasks_arg); }
        else { dir.append(cfg.cwd); if cfg.cwd.len == 0 || cfg.cwd[cfg.cwd.len - 1] != '/' { dir.push('/'); } dir.append(tasks_arg); }
    } else { ::make_dir(str(cfg.home, "/bench")); dir.append(str(cfg.home, "/bench/tasks")); }
    ::make_dir(dir);
    let dest = str(dir, "/", name);
    guard !::is_dir(dest) && !::file_exists(dest) else { out.append(str(dest, " already exists\n")); return 1; }
    var h: jc::Msg[>..] = []; var err: u8[>..] = [];
    guard session::load(cfg, id, h, err) else { out.append(str(err, "\n")); return 1; }
    var texts: u8[>..] = []; var none: const u8[:][>..] = [];
    let np = replay::prompts(h, none, texts);
    guard np > 0 else { out.append("this session has no prompts\n"); return 1; }
    guard ::make_dir(dest) && ::make_dir(str(dest, "/repo")) else { out.append(str("cannot create ", dest, "\n")); return 1; }
    if !::write_file(str(dest, "/prompt.txt"), split(texts, 0)[0]) || !::write_file(str(dest, "/check.sh"), CHECK_TEMPLATE) {
        var rm: u8[>..] = []; sys::run(str("rm -rf ", q(dest)), "", 60000, rm);
        out.append(str("cannot write the task files in ", dest, "\n")); return 1;
    }
    var m = meta::M {};
    var top:  u8[>..] = [];
    var from: u8[>..] = [];
    if meta::load(cfg, id, m) && m.head.len >= 40 && m.cwd.len > 0 && brtry::toplevel(m.cwd, top) {
        var hex = true; for c in m.head { if !((c >= '0' && c <= '9') || (c >= 'a' && c <= 'f')) { hex = false; } }
        var sc: u8[>..] = [];
        if hex && sys::run(str(sys::GIT, " archive --format=tar ", m.head, " | tar -x -C ", q(str(dest, "/repo"))), top, 120000, sc) == 0 {
            from.append(str(top, " at ", m.head[..12]));
        }
    }
    out.append(str("wrote ", dest, "\n"));
    if np > 1 { out.append(str("only the first of its ", np, " prompts is used\n")); }
    if from.len > 0 { out.append(str("starting files: ", from, ". Keep this task private if that repository is.\n")); }
    else { out.append("starting files: none (the session's starting commit is unknown); copy them into repo/\n"); }
    out.append("next: edit check.sh so it exits 0 only when the task is done. Until then the task always fails.\n");
    return 0;
}

// ---- improve ----

let IMPROVE_PROMPT = "You are improving jgoose, the coding agent whose source is in this folder. Make exactly one small change in src/ that should make it finish tasks more often or more cheaply, for example a clearer line in the system prompt, a better tool description or a better default limit. Do not change tests/, bench/ or .github/, and do not build or run the test suite. Stop when the change is made.\n\n";

fn improve(cfg: const jc::Config&, argv: const u8[:][:], out: u8[>..]&) -> i32 {
    var o = Opts {};
    var build_cmd: u8[>..] = []; build_cmd.append("goose build jgoose.goose");
    var binary:    u8[>..] = []; binary.append("jgoose");
    var goal:      u8[>..] = []; var budget = 5.0;
    var i = 0;
    while i < argv.len {
        let a = argv[i];
        guard i + 1 < argv.len else { out.append(str("missing value for ", a, "\n")); return 1; }
        let v = argv[i + 1];
        if a == "--tasks" { o.tasks.append(v); }
        else if a == "--build-cmd" { build_cmd.clear(); build_cmd.append(v); }
        else if a == "--binary" { binary.clear(); binary.append(v); }
        else if a == "--goal" { goal.append(v); }
        else if a == "--model" { guard v.len <= 160 else { out.append("model id too long\n"); return 1; } o.model.append(v); }
        else if a == "--repeat" { let n, ok = parse_int(v); guard ok && n >= 1 && n <= 10 else { out.append("--repeat needs 1 to 10\n"); return 1; } o.repeat = n; }
        else if a == "--budget" { let b, ok = ::parse_flt(v); guard ok && b > 0.0 else { out.append("--budget needs a positive amount in USD\n"); return 1; } budget = b; }
        else { out.append("usage: jgoose improve [--goal TEXT] [--tasks DIR] [--model M] [--repeat N] [--budget USD] [--build-cmd CMD] [--binary NAME]\n"); return 1; }
        i += 2;
    }
    var top: u8[>..] = [];
    guard brtry::toplevel(cfg.cwd, top) else { out.append("improve runs in a git repository with jgoose's source\n"); return 1; }
    if o.tasks.len == 0 { var t: u8[>..] = []; default_tasks(cfg, t); o.tasks.append(t); }
    var names: u8[>..] = [];
    guard list_tasks(o.tasks, "", names) > 0 else { out.append(str("no tasks in ", o.tasks, "\n")); return 1; }
    let d = str(top, "/", IMPROVE_DIR);
    guard !::is_dir(d) else { out.append(str("another improve is running or was cut off; if not running, remove ", d, " and run `git worktree prune`\n")); return 1; }
    brtry::exclude(top, str(IMPROVE_DIR, "/"));
    ::make_dir(d);
    var sc:   u8[>..] = [];
    var head: u8[>..] = [];
    guard brtry::git(top, "rev-parse --verify HEAD", head) == 0 else { out.append("this repository has no commit yet\n"); undo(top, d); return 1; }
    let base_c = trim(head);
    let wb = str(d, "/base"); let wt = str(d, "/try");
    guard brtry::git(top, str("worktree add -q --detach ", IMPROVE_DIR, "/base ", base_c), sc) == 0 &&
          brtry::git(top, str("worktree add -q --detach ", IMPROVE_DIR, "/try ", base_c), sc) == 0 else {
        out.append(str("git worktree failed: ", trim(sc), "\n")); undo(top, d); return 1;
    }
    var tag: u8[>..] = []; session::new_id(tag);
    // 1. ask for one change
    let pf = str(d, "/prompt.txt");
    ::write_file(pf, str(IMPROVE_PROMPT, if goal.len > 0 { goal[..] } else { "Pick the change yourself." }));
    var exe: u8[>..] = []; sys::self_exe(exe);
    var c:   u8[>..] = [];
    c.append(q(exe)); c.append(" -p - --json --yes --session "); c.append(q(str("improve-", tag)));
    var sm: u8[>..] = [];
    if !sandbox::chosen && (!::env("JGOOSE_SANDBOX", sm) || sandbox::parse_mode(sm) < 0) { c.append(" --sandbox"); }
    if o.model.len > 0 { c.append(" --model "); c.append(q(o.model)); }
    var share = budget * 0.2; if share < 0.0001 { share = 0.0001; }
    var bs: u8[>..] = []; format_flt(bs, share, 4); c.append(" --budget "); c.append(bs);
    c.append(" < "); c.append(q(pf)); c.append(" > "); c.append(q(str(d, "/change.json"))); c.append(" 2> "); c.append(q(str(d, "/change.log")));
    ::write_stderr("improve: asking for one change\n");
    sc.clear(); sys::run(c, wt, 1800000, sc);
    var ch = brtry::Result { ok: false, is_error: false, cost: 0.0, text: [] };
    brtry::read_result(str(d, "/change.json"), ch);
    sc.clear(); brtry::git(wt, "add -A", sc);
    var files: u8[>..] = [];
    brtry::git(wt, str("diff --cached --name-only --no-renames -z ", base_c), files);
    if trim(files).len == 0 { out.append("the agent proposed no change\n"); undo(top, d); return 1; }
    var bad: u8[>..] = [];
    each_split(files, 0) { if starts_with(it, "tests/") || starts_with(it, "bench/") || starts_with(it, ".github/") { if bad.len > 0 { bad.append(", "); } bad.append(it); } };
    if bad.len > 0 { out.append(str("the proposed change changes the benchmark or its tests (", bad, "), so it cannot be measured fairly; dropped\n")); undo(top, d); return 1; }
    out.append(str("proposed change:\n")); each_split(files, 0) { if it.len > 0 { out.append(str("  ", it, "\n")); } };
    // 2. build both
    for k in 0..2 {
        let w = if k == 0 { wb[..] } else { wt[..] };
        ::write_stderr(str("improve: building ", w, "\n"));
        sc.clear();
        if sys::run(build_cmd, w, 1200000, sc) != 0 || !::file_exists(str(w, "/", binary)) {
            out.append(str("build failed in ", w, ":\n")); var t: u8[>..] = []; ui::oneline(t, trim(sc), 400); out.append(str(t, "\n"));
            undo(top, d); return 1;
        }
    }
    // 3. bench both, with the rest of the budget split evenly
    var ra: u8[>..] = []; var rb: u8[>..] = []; var rep: u8[>..] = [];
    var oa = o; oa.build.clear(); oa.build.append(str(wb, "/", binary)); oa.label.clear(); oa.label.append("before"); oa.budget = budget * 0.4;
    var ob = o; ob.build.clear(); ob.build.append(str(wt, "/", binary)); ob.label.clear(); ob.label.append("after"); ob.budget = budget * 0.4;
    ::make_dir(str(cfg.home, "/bench")); ::make_dir(str(cfg.home, "/bench/results"));
    oa.out.append(str(cfg.home, "/bench/results/improve-", tag, "-before.jsonl"));
    ob.out.append(str(cfg.home, "/bench/results/improve-", tag, "-after.jsonl"));
    guard run_all(cfg, oa, rep, ra) && run_all(cfg, ob, rep, rb) else { out.append(rep); undo(top, d); return 1; }
    // 4. compare, keep only a better change
    let v = compare(ra, rb, out);
    var kept = false;
    if v == BETTER {
        var line: u8[>..] = [];
        if goal.len > 0 { ui::oneline(line, goal, 60); } else { line.append("one change proposed by jgoose"); }
        let br = str("improve/", tag);
        sc.clear();
        kept = brtry::git(wt, str("-c core.hooksPath=/dev/null -c commit.gpgsign=false commit -q --no-verify -m ", q(str("improve: ", line))), sc) == 0 &&
               brtry::git(wt, str("branch ", q(br), " HEAD"), sc) == 0;
        if kept { out.append(str("\nkept as branch ", br, ". Look at it with `git show ", br, "`. Nothing was pushed.\n")); }
        else { out.append(str("\nthe change was better but could not be committed: ", trim(sc), "\n")); }
    } else {
        out.append("\nthe change was dropped\n");
    }
    out.append(str("cost of the proposal: ")); money(out, ch.cost); out.append(str("; results: ", ra, " and ", rb, "\n"));
    undo(top, d);
    return if kept { 0 } else { 1 };
}

fn undo(top: const u8[:], d: const u8[:]) {
    var sc: u8[>..] = [];
    brtry::git(top, str("worktree remove --force ", IMPROVE_DIR, "/base"), sc);
    brtry::git(top, str("worktree remove --force ", IMPROVE_DIR, "/try"), sc);
    sys::run(str("rm -rf ", q(d)), "", 60000, sc);
    brtry::git(top, "worktree prune", sc);
}

// ---- entry ----

let USAGE = "usage:\n  jgoose bench run [--tasks DIR] [--only TASK] [--build PATH] [--model M] [--repeat N] [--budget USD] [--out FILE] [--keep]\n  jgoose bench compare BEFORE.jsonl AFTER.jsonl\n  jgoose bench collect [--make SESSION NAME] [--tasks DIR]\n  jgoose improve [--goal TEXT] [--tasks DIR] [--model M] [--repeat N] [--budget USD] [--build-cmd CMD] [--binary NAME]\n";

// Exit code: compare returns 0 better or same, 1 worse, 2 unclear. Everything else 0 on success, 1 on failure.
fn cli(cfg: const jc::Config&, w: const u8[:], argv: const u8[:][:], out: u8[>..]&) -> i32 {
    ::make_dir(cfg.home);   // a fresh JGOOSE_HOME has no folder yet
    if w == "improve" { return improve(cfg, argv, out); }
    guard argv.len > 0 else { out.append(USAGE); return 1; }
    let sub = argv[0];
    let rest = argv[1..];
    if sub == "compare" {
        guard rest.len == 2 else { out.append(USAGE); return 1; }
        let v = compare(rest[0], rest[1], out);
        return if v == BETTER || v == SAME { 0 } else if v == UNCLEAR { 2 } else { 1 };
    }
    if sub == "collect" { return collect(cfg, rest, out); }
    guard sub == "run" else { out.append(USAGE); return 1; }
    var o = Opts {};
    var i = 0;
    while i < rest.len {
        let a = rest[i];
        if a == "--keep" { o.keep = true; i++; continue; }
        guard i + 1 < rest.len else { out.append(str("missing value for ", a, "\n")); return 1; }
        let v = rest[i + 1];
        guard v.len <= 1000 else { out.append(str("value too long for ", a, "\n")); return 1; }
        if a == "--tasks" { o.tasks.append(v); }
        else if a == "--only" { guard good_name(v) else { out.append(str("bad task name: ", v, "\n")); return 1; } o.only.append(v); }
        else if a == "--build" { o.build.append(v); }
        else if a == "--model" { guard v.len <= 160 else { out.append("model id too long\n"); return 1; } o.model.append(v); }
        else if a == "--out" { o.out.append(v); }
        else if a == "--repeat" { let n, ok = parse_int(v); guard ok && n >= 1 && n <= 10 else { out.append("--repeat needs 1 to 10\n"); return 1; } o.repeat = n; }
        else if a == "--budget" { let b, ok = ::parse_flt(v); guard ok && b > 0.0 else { out.append("--budget needs a positive amount in USD\n"); return 1; } o.budget = b; }
        else { out.append(USAGE); return 1; }
        i += 2;
    }
    if o.tasks.len == 0 { var t: u8[>..] = []; default_tasks(cfg, t); o.tasks.append(t); }
    var res: u8[>..] = [];
    return if run_all(cfg, o, out, res) { 0 } else { 1 };
}
