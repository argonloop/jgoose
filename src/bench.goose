// `jgoose bench run|compare|collect` and `jgoose improve`: the self-improvement loop.
// A task is a folder: prompt.txt (what the model is asked), check.sh (exit 0 = done) and repo/ (the starting files,
// may be missing). Each run copies repo/ into a fresh folder, runs a jgoose build there with --yes in the sandbox, then
// runs check.sh from the task folder (never the copy, so the agent cannot change it) with the copy as its directory.
// Results are one JSON line per run. compare says better, worse, same or unclear. improve asks jgoose for one change to
// its own source in a worktree, builds before and after, benches both and keeps the change on a branch only if better.
// One rule runs through all of it: what nobody observed is never scored. A repeat the budget skipped, a check that was
// not run, a task one file does not have and a cost no result reported are unknown, and a verdict has to hold whichever
// way they went.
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
import src.gitinfo;
import src.sandbox;
import src.inj;
import src.replay;
import src.tools_path;
import src.pqcrypto;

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
// Goes in front of a run's command, so the run ends when bench does, however bench ends (Ctrl+C, killed, crashed).
// A run has its own process group, so the terminal's Ctrl+C never reaches it, and bench waiting on its runs dies of it
// at once. The run's stdin is a pipe only bench holds: it reads end-of-file when bench is gone, and the watcher then
// asks the run's group to stop. The command is exec'd, so the run itself stays the process bench waits for.
// The watcher drops the API keys from its environment: the run's commands could read them there.
let TIED = "exec 3<&0; env -u ANTHROPIC_API_KEY -u OPENAI_API_KEY -u OPENROUTER_API_KEY -u ANTHROPIC_AUTH_TOKEN sh -c 'read -r x; kill -TERM 0' <&3 >/dev/null 2>&1 & exec ";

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

// A task's runs: p passed, r were judged, u have no known outcome (skipped, or the check was not run).
// sure: it passes whatever the unknown ones did. may: it passes if all of them passed.
fn sure(p: i64, r: i64, u: i64) -> bool { return p * 2 > r + u; }
fn may(p: i64, r: i64, u: i64) -> bool { return (p + u) * 2 > r + u; }

// worst and best are the verdicts with every unknown outcome read against the change, then for it. Whatever the
// unknown runs did lies between the two, so only a verdict both give holds.
fn settle(worst: i32, best: i32) -> i32 { return if worst == best { worst } else { UNCLEAR }; }

fn median(v: const f64[:]) -> f64 {
    guard v.len > 0 else { return 0.0; }
    var s: f64[>..] = [];
    for x in v { s.push(x); }
    sort(s[..]);
    let m = s.len / 2;
    return if s.len % 2 == 1 { s[m] } else { (s[m - 1] + s[m]) / 2.0 };
}

// The cost of one task: the median of its runs. costs holds the costs that are known, runs counts the runs that ran.
// Below 0 = unknown: a run that left no result has no known cost, and a task that never ran has none at all.
fn task_cost(costs: const f64[:], runs: i64) -> f64 { return if runs > 0 && costs.len == runs { median(costs) } else { -1.0 }; }

// skipped: the budget ran out before this repeat. unchecked: it ran, but its check could not be run safely.
// known: the run left a result, so its cost is known. A row written before the field existed says it by finished:
// a run that finished left a result.
struct Line { task: u8[..64] = "", rep: i64 = 0, passed: bool = false, finished: bool = false, skipped: bool = false, unchecked: bool = false, known: bool = false, cost: f64 = 0.0, secs: f64 = 0.0 }

fn parse_line(s: const u8[:], r: Line&) -> bool {
    let t = trim(s);
    guard t.len > 1 && t[0] == '{' else { return false; }
    var rd = json::reader(t);
    var sc: u8[>..] = []; var said = false;
    json::each_member(rd) { k =>
        if k == "task" { sc.clear(); let v = json::read_string(rd, sc); r.task.clear(); r.task.append(v[..min(64, v.len)]); }
        else if k == "rep" { r.rep = json::read_number(rd) as i64; }
        else if k == "passed" { r.passed = json::read_bool(rd); }
        else if k == "finished" { r.finished = json::read_bool(rd); }
        else if k == "skipped" { r.skipped = json::read_bool(rd); }
        else if k == "unchecked" { r.unchecked = json::read_bool(rd); }
        else if k == "cost_known" { r.known = json::read_bool(rd); said = true; }
        else if k == "cost_usd" { r.cost = json::read_number(rd); }
        else if k == "seconds" { r.secs = json::read_number(rd); }
        else { json::skip(rd); }
    };
    if !said { r.known = r.finished; }
    return json::finish(rd) && r.task.len > 0;
}

// One file's runs of one task: ran of them ran, r were judged, p of those passed, u have no known outcome.
// cost: the median cost of a run, below 0 = unknown.
struct Side { ran: i64 = 0, r: i64 = 0, p: i64 = 0, u: i64 = 0, cost: f64 = -1.0 }

fn side(rows: const Line[:], task: const u8[:]) -> Side {
    var s = Side {}; var costs: f64[>..] = [];
    for l in rows {
        guard l.task[..] == task;
        if l.skipped { s.u++; }
        else {
            s.ran++;
            if l.known { costs.push(l.cost); }
            if l.unchecked { s.u++; } else { s.r++; if l.passed { s.p++; } }
        }
    }
    s.cost = task_cost(costs, s.ran);
    return s;
}

struct Agg { task: u8[..64], a: Side, b: Side }

// Totals of a comparison. lo counts the tasks that pass whatever the unknown runs did, hi those that pass if all of them
// passed. lost: tasks that passed before and do not now. cost: one run of every task that ran in both files, at its
// median cost. Below 0 = unknown. partial: a task ran in one file only. What it costs in the other is not known, so the
// two totals do not say which side is cheaper.
struct Tally { a_lo: i64 = 0, a_hi: i64 = 0, b_lo: i64 = 0, b_hi: i64 = 0, lost_lo: i64 = 0, lost_hi: i64 = 0, cost_a: f64 = 0.0, cost_b: f64 = 0.0, partial: bool = false }

fn tally(aggs: const Agg[:]) -> Tally {
    var t = Tally {}; var both = 0;
    for g in aggs {
        // a file without the task says nothing about it: that is one run with no known outcome
        let ua = if g.a.r + g.a.u == 0 { 1 } else { g.a.u };
        let ub = if g.b.r + g.b.u == 0 { 1 } else { g.b.u };
        let a_sure = sure(g.a.p, g.a.r, ua); let a_may = may(g.a.p, g.a.r, ua);
        let b_sure = sure(g.b.p, g.b.r, ub); let b_may = may(g.b.p, g.b.r, ub);
        if a_sure { t.a_lo++; }
        if a_may { t.a_hi++; }
        if b_sure { t.b_lo++; }
        if b_may { t.b_hi++; }
        if a_sure && !b_may { t.lost_lo++; }
        if a_may && !b_sure { t.lost_hi++; }
        if (g.a.ran > 0) != (g.b.ran > 0) { t.partial = true; }
        guard g.a.ran > 0 && g.b.ran > 0;
        both++;
        if g.a.cost < 0.0 { t.cost_a = -1.0; } else if t.cost_a >= 0.0 { t.cost_a += g.a.cost; }
        if g.b.cost < 0.0 { t.cost_b = -1.0; } else if t.cost_b >= 0.0 { t.cost_b += g.b.cost; }
    }
    if both == 0 { t.cost_a = -1.0; t.cost_b = -1.0; }
    return t;
}

// The verdict with every unknown read against the change, then with every unknown read for it. An unknown cost read
// against the change rose from nothing, and read for it fell to nothing.
fn readings(t: const Tally&) -> i32, i32 {
    let known = !t.partial && t.cost_a >= 0.0 && t.cost_b >= 0.0;
    let worst = verdict(t.a_hi, t.b_lo, t.lost_hi, if known { t.cost_a } else { 0.0 }, if known { t.cost_b } else { 1.0 });
    let best = verdict(t.a_lo, t.b_hi, t.lost_lo, if known { t.cost_a } else { 1.0 }, if known { t.cost_b } else { 0.0 });
    return worst, best;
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
fn span(out: u8[>..]&, lo: i64, hi: i64) { out.append(if lo == hi { str(lo) } else { str(lo, " to ", hi) }); }
// Sets a path field of Opts. False when it does not fit.
fn put(dst: u8[..1024]&, s: const u8[:]) -> bool { guard s.len <= 1024 else { return false; } dst.clear(); dst.append(s); return true; }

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
              out: u8[..1024] = "", budget: f64 = -1.0, label: u8[..64] = "", keep: bool = false, tuned: u8[..1024] = "" }

let CHECK_PASS:    i32 = 0;
let CHECK_FAIL:    i32 = 1;
let CHECK_NOT_RUN: i32 = 2;   // it could not be contained
let CHECK_STOPPED: i32 = 3;   // Ctrl+C

// Runs a task's check in its working copy. The check runs the model's edited code, so it is contained like the run was.
// bench runs before config::load, so sandbox::mode/chosen are not set here: the same env the child reads decides.
// wary: the run may have read untrusted content (unknown when it left no result). Then the check runs only where the
// sandbox keeps it off the network and away from other programs, the rule /try has (brtry::run_checks). /try asks
// the user otherwise; nobody is watching a benchmark, so the check is not run and the run counts as not judged.
fn run_check(cfg: const jc::Config&, check: const u8[:], w: const u8[:], wary: bool, out: u8[>..]&) -> i32 {
    var sm: u8[>..] = [];
    let env_m = if ::env("JGOOSE_SANDBOX", sm) && sm.len > 0 { sandbox::parse_mode(sm) } else { -1 };
    let m = if env_m >= 0 { env_m } else if sandbox::mode != sandbox::OFF { sandbox::mode } else { sandbox::ON };
    let old = sandbox::mode; let old_strict = sandbox::strict;
    var c2 = copy(cfg); c2.cwd.clear(); c2.cwd.append(w);
    var warn: u8[>..] = [];
    sandbox::strict = old_strict || wary;
    var file: u8[>..] = [];
    if !sys::realpath(check, file) { file.clear(); file.append(check); }
    sandbox::script.clear(); sandbox::script.append(file);
    sandbox::apply(c2, m, warn);
    sandbox::script.clear();
    var state = CHECK_NOT_RUN;
    if !wary || inj::contained(c2) {
        var o: u8[>..] = [];
        let code = sys::run(str("sh ", q(file)), w, CHECK_MS, o);
        state = if sys::run_cancelled() != 0 { CHECK_STOPPED } else if code == 0 { CHECK_PASS } else { CHECK_FAIL };
        out.append(o);
    } else {
        out.append("check not run: the run may have read untrusted content and the sandbox cannot contain the check\n");
    }
    // back to how this process was: apply() also exports the mode, and an empty value unsets it
    sandbox::strict = old_strict;
    var w2: u8[>..] = [];
    sandbox::apply(cfg, old, w2);
    sys::setenv("JGOOSE_SANDBOX", sm);
    return state;
}

// state 0 waiting 1 running 2 over 3 skipped. unchecked: it ran, but its check was not run. known: it left a result,
// so its cost is known.
struct Run { task: u8[..64], rep: i64, h: i32, state: i32, t0: f64, secs: f64, cost: f64, share: f64, passed: bool, finished: bool, unchecked: bool, known: bool }

// Stops a run: SIGTERM first so the child stops its own commands and MCP servers, then SIGKILL.
fn stop_run(h: i32) {
    sys::proc_term(h);
    var quiet: u8[>..] = [];
    var k = 0; while k < 20 && sys::proc_read(h, 50, quiet) == 1 { k++; quiet.clear(); }
    sys::proc_kill(h);
}

// What a run reports (its answer, its cost, whether it read untrusted content) is kept in the jgoose home: the one place
// neither an agent's tools nor its sandboxed commands may write. Next to its working copy a run could replace its own
// report. <home>/bench/runs/NAME holds the reports, and NAME.owner beside it names the bench that made them (its pid)
// and the temporary folder with its working copies. A bench that is killed cannot tidy up, so the next one does.

// Removes what benches that are gone left behind. A folder without an owner file was kept on purpose and stays.
fn reap(runs: const u8[:]) {
    var names: u8[>..] = [];
    guard ::list_dir(runs, names) else { return; }
    each_split(names, '\n') {
        guard ends_with(it, ".owner") && good_name(it[..it.len - 6]);
        let of = str(runs, "/", it);
        var t: u8[>..] = [];
        guard ::read_file(of, t);
        var pid: i64 = 0; var base: u8[>..] = []; var k = 0;
        each_split(t, '\n') {
            if k == 0 { let n, ok = parse_int(it); if ok { pid = n; } } else if k == 1 { base.append(it); }
            k++;
        };
        guard pid > 1;
        // exactly 1 is the shell saying no such process. Anything else (it runs, or nobody could ask) leaves it alone.
        var sc: u8[>..] = [];
        guard sys::run(str("kill -0 ", pid), "", 10000, sc) == 1;
        // only a folder bench made itself: mktemp's jgoose-bench.XXXXXX
        var cut = 0; for j in 0..base.len { if base[j] == '/' { cut = j + 1; } }
        if starts_with(base[cut..], "jgoose-bench.") && ::is_dir(base) { sys::run(str("rm -rf ", q(base)), "", 120000, sc); }
        sys::run(str("rm -rf ", q(str(runs, "/", it[..it.len - 6]))), "", 120000, sc);
        ::delete_file(of);
    };
}

// Makes <home>/bench/runs/name, private to you. base is the bench's temporary folder, "" when it has none. kept: the
// folders are to stay whatever happens, so no owner is written.
fn reports(home: const u8[:], name: const u8[:], base: const u8[:], kept: bool) -> bool {
    let runs = str(home, "/bench/runs");
    ::make_dir(str(home, "/bench")); ::make_dir(runs);
    reap(runs);
    let rdir = str(runs, "/", name); let of = str(rdir, ".owner");
    guard !::is_dir(rdir) && !::file_exists(of) else { return false; }
    // the owner first: a bench killed right here leaves an owner the next one clears, never a folder nobody owns
    guard kept || ::write_file_atomic(of, str(sys::getpid(), "\n", base, "\n")) else { return false; }
    guard pq::native_mkdir_private(rdir, 0) == 0 else { ::delete_file(of); return false; }
    return true;
}

// Removes what a bench leaves while it runs, or says where it is kept.
fn tidy(o: const Opts&, base: const u8[:], rdir: const u8[:], report: u8[>..]&) {
    if o.keep { report.append(str("working folders kept in ", base, "\nwhat the runs reported kept in ", rdir, "\n")); return; }
    var sc: u8[>..] = [];
    sys::run(str("rm -rf ", q(base), " ", q(rdir)), "", 120000, sc);
    ::delete_file(str(rdir, ".owner"));
}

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
        for r in 0..o.repeat { list.push(Run { task: it, rep: r + 1, h: -1, state: 0, t0: 0.0, secs: 0.0, cost: 0.0, share: 0.0, passed: false, finished: false, unchecked: false, known: false }); }
    };
    var tag: u8[>..] = []; session::new_id(tag);
    if o.out.len > 0 { results.append(o.out); }
    else { ::make_dir(str(cfg.home, "/bench")); ::make_dir(str(cfg.home, "/bench/results")); results.append(str(cfg.home, "/bench/results/", tag, ".jsonl")); }
    // before anything is spent: the results must have somewhere to go. Appending nothing keeps what an older file holds,
    // and a file the probe made is removed, so a bench that is stopped or killed leaves no empty results behind
    let had_results = ::file_exists(results);
    guard ::append_file(results, "") else { report.append(str("cannot write ", results, "\n")); return false; }
    if !had_results { ::delete_file(results); }
    // outside the jgoose home: jgoose refuses to let an agent write in its own home
    var mk: u8[>..] = [];
    guard sys::run("mktemp -d -t jgoose-bench.XXXXXX", "", 10000, mk) == 0 && ::is_dir(trim(mk)) else {
        report.append(str("cannot create a temporary folder: ", trim(mk), "\n")); return false;
    }
    let base = trim(mk);
    let rdir = str(cfg.home, "/bench/runs/", tag);
    guard reports(cfg.home, tag, base, o.keep) else {
        var gone: u8[>..] = []; sys::run(str("rm -rf ", q(base)), "", 120000, gone);
        report.append(str("cannot create ", rdir, "\n")); return false;
    }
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
    var spent = 0.0; var left = list.len; var sc: u8[>..] = []; var stopped = false; var unstarted = false;
    while left > 0 && !stopped {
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
                let g = gitinfo::cmd(w);
                sys::run(str(g, "init -q && ", gitinfo::add_all(g), " && ", g, "-c user.name=bench -c user.email=bench@localhost -c commit.gpgsign=false commit -qm start --allow-empty"), w, 60000, sc);
                if sys::run_cancelled() != 0 { stopped = true; break; }
                var c: u8[>..] = [];
                c.append(TIED);
                if o.tuned.len > 0 { c.append(str("env JGOOSE_TUNED=", q(o.tuned), " ")); }   // the wording `jgoose tune` measures
                c.append(q(build)); c.append(" -p - --json --yes --session "); c.append(q(str("bench-", tag, "-", n)));
                if sandboxed { c.append(" --sandbox"); }
                if o.model.len > 0 { c.append(" --model "); c.append(q(o.model)); }
                r.share = 0.0;
                if o.budget >= 0.0 {
                    // everything not yet spoken for, split over the runs still to start (this one included). The
                    // running ones are not counted again: their shares are in committed.
                    let room = max(0.0, o.budget - committed);
                    var left_now = 0; for q in list { if q.state == 0 { left_now++; } }
                    r.share = if left_now > 0 { room / left_now } else { room };
                    if r.share < 0.0001 { r.share = 0.0001; }
                    var b: u8[>..] = []; format_flt(b, r.share, 4); c.append(" --budget "); c.append(b);
                }
                c.append(" < "); c.append(q(str(td, "/prompt.txt")));
                c.append(" > "); c.append(q(str(rdir, "/", n, ".json"))); c.append(" 2> "); c.append(q(str(rdir, "/", n, ".log"))); c.append(" 3<&-");
                r.t0 = ::time(); r.state = 1;
                r.h = sys::proc_open_keys(c, w, 1);
                // a run that cannot start is not a failed task, and a machine that cannot start one cannot judge the rest
                if r.h < 0 { r.state = 2; unstarted = true; stopped = true; break; }
            } else if r.state == 1 {
                var junk: u8[>..] = [];
                let late = ::time() - r.t0 > RUN_SECS;
                if late { stop_run(r.h); }
                if late || sys::proc_read(r.h, 30, junk) != 1 {
                    sys::proc_close(r.h); r.state = 2; left--; r.secs = ::time() - r.t0;
                    var res = brtry::Result { ok: false, is_error: false, cost: 0.0, text: [] };
                    brtry::read_result(str(rdir, "/", n, ".json"), res);
                    // without a result nobody knows what the run spent: all of its share counts against the budget
                    r.known = res.ok; r.cost = if res.ok { res.cost } else { 0.0 };
                    spent += if res.ok { res.cost } else { r.share };
                    r.share = 0.0;
                    r.finished = !late && res.ok && !res.is_error;
                    if !late {
                        sc.clear();
                        let st = run_check(cfg, str(td, "/check.sh"), w, !inj::off && (!res.ok || res.untrusted), sc);
                        r.passed = st == CHECK_PASS; r.unchecked = st == CHECK_NOT_RUN;
                        if st == CHECK_STOPPED { stopped = true; break; }
                    }
                }
            }
        }
        if left > 0 && !stopped { ::sleep_ms(20); }
    }
    if stopped {
        // Ctrl+C while one of our own commands ran: the runs still going must not keep spending with nobody watching
        for r in list { if r.state == 1 { stop_run(r.h); sys::proc_close(r.h); } }
        tidy(o, base, rdir, report);
        report.append(if unstarted { "a run could not be started: no results were written\n" } else { "stopped: no results were written\n" });
        return false;
    }
    // results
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
        if r.unchecked { lines.push(','); json::format_key(lines, "unchecked"); json::format_bool(lines, true); }
        lines.push(','); json::format_key(lines, "cost_known"); json::format_bool(lines, r.known);
        lines.push(','); json::format_key(lines, "cost_usd"); format_flt(lines, r.cost, 6);
        lines.push(','); json::format_key(lines, "seconds"); format_flt(lines, r.secs, 1);
        lines.append("}\n");
    }
    guard ::write_file(results, lines) else {
        report.append(str("cannot write ", results, "\n"));
        tidy(o, base, rdir, report);
        return false;
    }
    tidy(o, base, rdir, report);
    // table
    report.append("\n"); col(report, "task", 28); col(report, "passed", 20); report.append("median cost  median time\n");
    var rows: Line[>..] = [];
    for r in list {
        guard r.state == 2 || r.state == 3;
        rows.push(Line { task: r.task, rep: r.rep, passed: r.passed, finished: r.finished, skipped: r.state == 3, unchecked: r.unchecked, known: r.known, cost: r.cost, secs: r.secs });
    }
    var lo = 0; var hi = 0; var each = 0.0; var total = 0.0; var skipped = 0; var unchecked = 0; var nocost = 0;
    each_split(names, '\n') {
        guard it.len > 0;
        let s = side(rows, it);
        var ts: f64[>..] = [];
        for l in rows {
            guard l.task[..] == it;
            if l.skipped { skipped++; }
            else { ts.push(l.secs); total += l.cost; if l.unchecked { unchecked++; } if !l.known { nocost++; } }
        }
        if sure(s.p, s.r, s.u) { lo++; }
        if may(s.p, s.r, s.u) { hi++; }
        if s.cost < 0.0 { each = -1.0; } else if each >= 0.0 { each += s.cost; }
        col(report, it, 28); var c: u8[>..] = []; cell(s, c); col(report, c, 20);
        var m: u8[>..] = []; if s.cost < 0.0 { m.append("unknown"); } else { money(m, s.cost); }
        col(report, m, 13); format_flt(report, median(ts), 1); report.append("s\n");
    };
    report.append("\ntasks passed: "); span(report, lo, hi); report.append(str(" of ", nt, " (a task passes when most of its runs do)\n"));
    report.append("cost of one run of every task: "); if each < 0.0 { report.append("unknown"); } else { money(report, each); }
    report.append(if nocost > 0 { "   total: at least " } else { "   total: " }); money(report, total); report.append("\n");
    if skipped > 0 { report.append(str(skipped, " run", if skipped == 1 { " was" } else { "s were" }, " skipped: the budget ran out\n")); }
    if unchecked > 0 { report.append(str(unchecked, " run", if unchecked == 1 { " was" } else { "s were" }, " not judged: a run that may have read untrusted content has its check run only where the sandbox contains it\n")); }
    if nocost > 0 { report.append(str(nocost, " run", if nocost == 1 { "" } else { "s" }, " left no result, so the cost is unknown\n")); }
    report.append(str("results: ", results, "\n"));
    return true;
}

// Appends the result rows of a file. False when it cannot be read.
fn read_lines(path: const u8[:], rows: Line[>..]&) -> bool {
    var t: u8[>..] = [];
    guard ::read_file(path, t) else { return false; }
    each_split(t, '\n') { var l = Line {}; if parse_line(it, l) { rows.push(l); } };
    return true;
}

fn add_tasks(rows: const Line[:], aggs: Agg[>..]&) {
    for l in rows {
        var found = false;
        for g in aggs { if g.task[..] == l.task[..] { found = true; } }
        if !found { aggs.push(Agg { task: l.task, a: Side {}, b: Side {} }); }
    }
}

// What a file leaves unknown: repeats the budget skipped, runs whose check was not run, runs that left no result.
fn gaps(rows: const Line[:], skipped: i64&, unchecked: i64&, nocost: i64&) -> i64 {
    var ran = 0;
    for l in rows {
        if l.skipped { skipped++; }
        else { ran++; if l.unchecked { unchecked++; } if !l.known { nocost++; } }
    }
    return ran;
}

// One file's runs of a task, for a table: "2/3", and the runs with no known outcome named.
fn cell(s: const Side&, out: u8[>..]&) {
    if s.r + s.u == 0 { out.append("-"); return; }
    if s.r > 0 { out.append(str(s.p, "/", s.r)); }
    if s.u > 0 { out.append(str(if s.r > 0 { ", " } else { "" }, s.u, " not judged")); }
}

fn note(out: u8[>..]&, n: i64, one: const u8[:], many: const u8[:]) {
    guard n > 0 else { return; }
    if out.len > 0 { out.append(", "); }
    out.append(str(n, " ", if n == 1 { one } else { many }));
}

// Compares two result files. Returns the verdict, or 0 when a file cannot be read or holds no run.
fn compare(a: const u8[:], b: const u8[:], report: u8[>..]&) -> i32 {
    var la: Line[>..] = []; var lb: Line[>..] = [];
    guard read_lines(a, la) else { report.append(str("cannot read ", a, "\n")); return 0; }
    guard read_lines(b, lb) else { report.append(str("cannot read ", b, "\n")); return 0; }
    var skipped = 0; var unchecked = 0; var nocost = 0;
    guard gaps(la, skipped, unchecked, nocost) > 0 else { report.append(str("no results in ", a, "\n")); return 0; }
    guard gaps(lb, skipped, unchecked, nocost) > 0 else { report.append(str("no results in ", b, "\n")); return 0; }
    var aggs: Agg[>..] = [];
    add_tasks(la, aggs); add_tasks(lb, aggs);
    var newly: u8[>..] = []; var alone: u8[>..] = [];
    report.append("\n"); col(report, "task", 28); col(report, "before", 20); report.append("after\n");
    for &g in aggs {
        g.a = side(la, g.task); g.b = side(lb, g.task);
        let in_a = g.a.r + g.a.u > 0; let in_b = g.b.r + g.b.u > 0;
        if in_a != in_b { if alone.len > 0 { alone.append(", "); } alone.append(g.task); }
        if in_a && in_b && sure(g.a.p, g.a.r, g.a.u) && !may(g.b.p, g.b.r, g.b.u) { if newly.len > 0 { newly.append(", "); } newly.append(g.task); }
        col(report, g.task, 28); var ca: u8[>..] = []; cell(g.a, ca); col(report, ca, 20);
        var cb: u8[>..] = []; cell(g.b, cb); report.append(cb); report.append("\n");
    }
    let t = tally(aggs);
    report.append("\ntasks passed: "); span(report, t.a_lo, t.a_hi); report.append(" -> "); span(report, t.b_lo, t.b_hi);
    report.append(if t.partial { "\ncost of one run of every task both files ran: " } else { "\ncost of one run of every task: " });
    if t.cost_a < 0.0 { report.append("unknown"); } else { money(report, t.cost_a); }
    report.append(" -> ");
    if t.cost_b < 0.0 { report.append("unknown"); } else { money(report, t.cost_b); }
    report.append("\n");
    if newly.len > 0 { report.append(str("newly failing: ", newly, "\n")); }
    var unknown: u8[>..] = [];
    note(unknown, skipped, "run skipped when the budget ran out", "runs skipped when the budget ran out");
    note(unknown, unchecked, "run whose check was not run", "runs whose check was not run");
    note(unknown, nocost, "run that left no result, so no cost", "runs that left no result, so no cost");
    if alone.len > 0 { if unknown.len > 0 { unknown.append(", "); } unknown.append(str("in one file only: ", alone)); }
    if unknown.len > 0 { report.append(str("not observed: ", unknown, "\n")); }
    let worst, best = readings(t);
    let v = settle(worst, best);
    report.append(str("verdict: ", VERDICTS[v as i64], "\n"));
    if worst != best { report.append(str("(read against the change it is ", VERDICTS[worst as i64], ", read for it ", VERDICTS[best as i64], ": what was not observed decides)\n")); }
    else if v == UNCLEAR { report.append("(results did not get worse, but the cost went up by more than 5%)\n"); }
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
        // the commit can be gone (amended, then pruned). Asked first, because the pipe below reports tar's status, not git's
        if hex && brtry::git(top, str("cat-file -e ", q(str(m.head, "^{commit}"))), sc) == 0 &&
           sys::run(str(gitinfo::cmd(top), "archive --format=tar ", m.head, " | tar -x -C ", q(str(dest, "/repo"))), top, 120000, sc) == 0 {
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
        guard v.len <= 1000 || a == "--goal" || a == "--build-cmd" else { out.append(str("value too long for ", a, "\n")); return 1; }
        // a flag given twice: the last one counts
        if a == "--tasks" { o.tasks.clear(); o.tasks.append(v); }
        else if a == "--build-cmd" { build_cmd.clear(); build_cmd.append(v); }
        else if a == "--binary" { binary.clear(); binary.append(v); }
        else if a == "--goal" { goal.clear(); goal.append(v); }
        else if a == "--model" { guard v.len <= 160 else { out.append("model id too long\n"); return 1; } o.model.clear(); o.model.append(v); }
        else if a == "--repeat" { let n, ok = parse_int(v); guard ok && n >= 1 && n <= 10 else { out.append("--repeat needs 1 to 10\n"); return 1; } o.repeat = n; }
        else if a == "--budget" { let b, ok = ::parse_flt(v); guard ok && b > 0.0 else { out.append("--budget needs a positive amount in USD\n"); return 1; } budget = b; }
        else { out.append("usage: jgoose improve [--goal TEXT] [--tasks DIR] [--model M] [--repeat N] [--budget USD] [--build-cmd CMD] [--binary NAME]\n"); return 1; }
        i += 2;
    }
    var top: u8[>..] = [];
    guard brtry::toplevel(cfg.cwd, top) else { out.append("improve runs in a git repository with jgoose's source\n"); return 1; }
    if o.tasks.len == 0 { var t: u8[>..] = []; default_tasks(cfg, t); guard put(o.tasks, t) else { out.append(str("path too long: ", t, "\n")); return 1; } }
    var names: u8[>..] = [];
    guard list_tasks(o.tasks, "", names) > 0 else { out.append(str("no tasks in ", o.tasks, "\n")); return 1; }
    let d = str(top, "/", IMPROVE_DIR);
    // the paths bench is handed below: checked now, before a worktree exists or anything is spent
    var tag: u8[>..] = []; session::new_id(tag);
    var pd:  u8[>..] = [];  // where the proposing session's report is kept, once that folder exists
    var oa = o; var ob = o;
    guard put(oa.build, str(d, "/base/", binary)) && put(ob.build, str(d, "/try/", binary)) &&
          put(oa.out, str(cfg.home, "/bench/results/improve-", tag, "-before.jsonl")) && put(ob.out, str(cfg.home, "/bench/results/improve-", tag, "-after.jsonl")) else {
        out.append(str("path too long: ", d, " or ", cfg.home, "\n")); return 1;
    }
    guard brtry::scratch(top, IMPROVE_DIR) else { out.append(str("another improve is running or was cut off; if not running, remove ", d, " and run `git worktree prune`\n")); return 1; }
    var sc:   u8[>..] = [];
    var head: u8[>..] = [];
    guard brtry::git(top, "rev-parse --verify HEAD", head) == 0 else { out.append("this repository has no commit yet\n"); undo(top, d, pd); return 1; }
    let base_c = trim(head);
    let wb = str(d, "/base"); let wt = str(d, "/try");
    guard brtry::git(top, str("worktree add -q --detach ", IMPROVE_DIR, "/base ", base_c), sc) == 0 &&
          brtry::git(top, str("worktree add -q --detach ", IMPROVE_DIR, "/try ", base_c), sc) == 0 else {
        out.append(str("git worktree failed: ", trim(sc), "\n")); undo(top, d, pd); return 1;
    }
    // 1. ask for one change. What its session reports goes to the jgoose home like a run's report: beside the worktree
    // a command of the session could replace the file that says what the session read.
    let pn = str("improve-", tag);
    guard reports(cfg.home, pn, "", false) else { out.append(str("cannot create ", cfg.home, "/bench/runs/", pn, "\n")); undo(top, d, pd); return 1; }
    pd.append(str(cfg.home, "/bench/runs/", pn));
    let pf = str(d, "/prompt.txt");
    ::write_file(pf, str(IMPROVE_PROMPT, if goal.len > 0 { goal[..] } else { "Pick the change yourself." }));
    var exe: u8[>..] = []; sys::self_exe(exe);
    var c:   u8[>..] = [];
    c.append("exec "); c.append(q(exe)); c.append(" -p - --json --yes --session "); c.append(q(str("improve-", tag)));
    var sm: u8[>..] = [];
    if !sandbox::chosen && (!::env("JGOOSE_SANDBOX", sm) || sandbox::parse_mode(sm) < 0) { c.append(" --sandbox"); }
    if o.model.len > 0 { c.append(" --model "); c.append(q(o.model)); }
    var share = budget * 0.2; if share < 0.0001 { share = 0.0001; }
    var bs: u8[>..] = []; format_flt(bs, share, 4); c.append(" --budget "); c.append(bs);
    c.append(" < "); c.append(q(pf)); c.append(" > "); c.append(q(str(pd, "/change.json"))); c.append(" 2> "); c.append(q(str(pd, "/change.log")));
    ::write_stderr("improve: asking for one change\n");
    sc.clear(); sys::run_keys(c, wt, 1800000, sc);
    // Ctrl+C: nothing is built or benched after it, whatever was changed so far
    if sys::run_cancelled() != 0 { out.append("stopped\n"); undo(top, d, pd); return 1; }
    var ch = brtry::Result { ok: false, is_error: false, cost: 0.0, text: [] };
    brtry::read_result(str(pd, "/change.json"), ch);
    // The next steps build the change and run what was built, outside the sandbox. A session that read untrusted content
    // (unknown when it left no result) may have been told what to write, so its change is not built at all.
    if !inj::off && (!ch.ok || ch.untrusted) {
        out.append(str("the session that proposed the change ", if ch.ok { "read untrusted content" } else { "left no result" }, ", so the change was not built or run; dropped\n"));
        undo(top, d, pd); return 1;
    }
    gitinfo::forget();   // the session may have changed the config
    sc.clear(); sys::run(gitinfo::add_all(gitinfo::cmd(wt)), wt, 120000, sc);
    var files: u8[>..] = [];
    brtry::git(wt, str(gitinfo::DIFF, "--cached --name-only --no-renames -z ", base_c), files);
    if trim(files).len == 0 { out.append("the agent proposed no change\n"); undo(top, d, pd); return 1; }
    var bad: u8[>..] = [];
    each_split(files, 0) { if starts_with(it, "tests/") || starts_with(it, "bench/") || starts_with(it, ".github/") { if bad.len > 0 { bad.append(", "); } bad.append(it); } };
    if bad.len > 0 { out.append(str("the proposed change changes the benchmark or its tests (", bad, "), so it cannot be measured fairly; dropped\n")); undo(top, d, pd); return 1; }
    out.append(str("proposed change:\n")); each_split(files, 0) { if it.len > 0 { out.append(str("  ", it, "\n")); } };
    // 2. build both
    for k in 0..2 {
        let w = if k == 0 { wb[..] } else { wt[..] };
        ::write_stderr(str("improve: building ", w, "\n"));
        sc.clear();
        let built = sys::run(build_cmd, w, 1200000, sc);
        if sys::run_cancelled() != 0 { out.append("stopped\n"); undo(top, d, pd); return 1; }
        if built != 0 || !::file_exists(str(w, "/", binary)) {
            out.append(str("build failed in ", w, ":\n")); var t: u8[>..] = []; ui::oneline(t, trim(sc), 400); out.append(str(t, "\n"));
            undo(top, d, pd); return 1;
        }
    }
    // 3. bench both, with the rest of the budget split evenly
    var ra: u8[>..] = []; var rb: u8[>..] = []; var rep: u8[>..] = [];
    oa.label.append("before"); oa.budget = budget * 0.4;
    ob.label.append("after"); ob.budget = budget * 0.4;
    ::make_dir(str(cfg.home, "/bench")); ::make_dir(str(cfg.home, "/bench/results"));
    guard run_all(cfg, oa, rep, ra) && run_all(cfg, ob, rep, rb) else { out.append(rep); undo(top, d, pd); return 1; }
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
    undo(top, d, pd);
    return if kept { 0 } else { 1 };
}

// pd: the folder with the proposing session's report, "" before it exists
fn undo(top: const u8[:], d: const u8[:], pd: const u8[:]) {
    var sc: u8[>..] = [];
    brtry::git(top, str("worktree remove --force ", IMPROVE_DIR, "/base"), sc);
    brtry::git(top, str("worktree remove --force ", IMPROVE_DIR, "/try"), sc);
    sys::run(str("rm -rf ", q(d)), "", 60000, sc);
    if pd.len > 0 { sys::run(str("rm -rf ", q(pd)), "", 60000, sc); ::delete_file(str(pd, ".owner")); }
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
        // a flag given twice: the last one counts
        if a == "--tasks" { o.tasks.clear(); o.tasks.append(v); }
        else if a == "--only" { guard good_name(v) else { out.append(str("bad task name: ", v, "\n")); return 1; } o.only.clear(); o.only.append(v); }
        else if a == "--build" { o.build.clear(); o.build.append(v); }
        else if a == "--model" { guard v.len <= 160 else { out.append("model id too long\n"); return 1; } o.model.clear(); o.model.append(v); }
        else if a == "--out" { o.out.clear(); o.out.append(v); }
        else if a == "--repeat" { let n, ok = parse_int(v); guard ok && n >= 1 && n <= 10 else { out.append("--repeat needs 1 to 10\n"); return 1; } o.repeat = n; }
        else if a == "--budget" { let b, ok = ::parse_flt(v); guard ok && b > 0.0 else { out.append("--budget needs a positive amount in USD\n"); return 1; } o.budget = b; }
        else { out.append(USAGE); return 1; }
        i += 2;
    }
    if o.tasks.len == 0 { var t: u8[>..] = []; default_tasks(cfg, t); guard put(o.tasks, t) else { out.append(str("path too long: ", t, "\n")); return 1; } }
    var res: u8[>..] = [];
    return if run_all(cfg, o, out, res) { 0 } else { 1 };
}
