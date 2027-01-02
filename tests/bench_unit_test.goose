// Unit tests for src/bench.goose: the verdict rules, the median, reading result lines, and what is never scored
// (a skipped repeat, a check that was not run, a task one file does not have, a cost no result reported).
import std;
import os;
import src.types;
import src.sys;
import src.config;
import src.sandbox;
import src.bench;

var fails = 0;
fn check(ok: bool, what: const u8[:]) { if !ok { print("FAIL ", what); fails++; } else { print("ok   ", what); } }

fn sd(ran: i64, r: i64, p: i64, u: i64, cost: f64) -> bench::Side { return bench::Side { ran: ran, r: r, p: p, u: u, cost: cost }; }
fn none() -> bench::Side { return bench::Side {}; }
// The verdict of a comparison of these tasks.
fn rule(aggs: const bench::Agg[:]) -> i32 {
    let t = bench::tally(aggs);
    let worst, best = bench::readings(t);
    return bench::settle(worst, best);
}

// The check of a run that may have read untrusted content (wary) runs only where the sandbox contains it, which is what
// the injection guard asks of a command (inj::contained). A project whose git hooks folder is behind a link is one the
// sandbox cannot protect: a check there could fill the folder for the user's next commit.
fn check_gate() {
    var cwd: u8[>..] = []; sys::getcwd(cwd);
    let enforcing = sandbox::backend() == "sandbox-exec" || sandbox::backend() == "bwrap";
    guard enforcing else { print("ok   skip: the check gate (no sandbox backend)"); return; }
    let base = str(cwd, "/build/benchgate");
    let hooks = "git init -q . && git config core.hooksPath .husky";
    var o: u8[>..] = [];
    sys::run(str("rm -rf '", base, "' && mkdir -p '", base, "/ok/.husky' '", base, "/link/real' && : > '", base, "/empty.cfg' && echo 'touch check-ran' > '", base,
                 "/check.sh' && cd '", base, "/ok' && ", hooks, " && cd ../link && ln -s real .husky && ", hooks), cwd, 20000, o);
    sys::setenv("GIT_CONFIG_NOSYSTEM", "1");
    sys::setenv("GIT_CONFIG_GLOBAL", str(base, "/empty.cfg"));   // never the user's own git config
    sys::setenv("JGOOSE_SANDBOX", "on");
    var cfg = config::new_config();
    var jh: u8[>..] = []; ::env("JGOOSE_HOME", jh);
    cfg.cwd.append(cwd); cfg.home.append(jh);
    let script = str(base, "/check.sh");
    var o1: u8[>..] = [];
    check(bench::run_check(cfg, script, str(base, "/ok"), true, o1) == bench::CHECK_PASS && ::file_exists(str(base, "/ok/check-ran")),
          str("a wary run's check runs where the sandbox contains it: ", o1));
    var o2: u8[>..] = [];
    check(bench::run_check(cfg, script, str(base, "/link"), true, o2) == bench::CHECK_NOT_RUN && !::file_exists(str(base, "/link/check-ran")) && find(o2, "check not run") >= 0,
          str("and is not run where the sandbox cannot protect the git hooks folder: ", o2));
    var o3: u8[>..] = [];
    check(bench::run_check(cfg, script, str(base, "/link"), false, o3) == bench::CHECK_PASS && ::file_exists(str(base, "/link/check-ran")),
          "the check of a run that read nothing untrusted runs there as before");
    sys::setenv("JGOOSE_SANDBOX", "");
}

fn unknowns() {
    check(bench::sure(2, 3, 0) && bench::may(2, 3, 0), "two of three judged runs passing is a pass");
    check(!bench::sure(1, 1, 1) && bench::may(1, 1, 1), "one pass and one unknown run pass only if the unknown one did");
    check(!bench::sure(0, 0, 1) && bench::may(0, 0, 1), "a task with no judged run may pass or fail");
    check(!bench::may(0, 2, 1), "two failures of three cannot become a pass");
    check(bench::settle(bench::BETTER, bench::BETTER) == bench::BETTER && bench::settle(bench::SAME, bench::BETTER) == bench::UNCLEAR
          && bench::settle(bench::WORSE, bench::SAME) == bench::UNCLEAR, "a verdict stands only when both readings give it");
    var c3: f64[>..] = [0.1, 0.3, 0.2]; var c2: f64[>..] = [0.1, 0.3]; var c0: f64[>..] = [];
    check(bench::task_cost(c3, 3) == 0.2, "a task's cost is the median of its runs");
    check(bench::task_cost(c2, 3) < 0.0 && bench::task_cost(c0, 0) < 0.0, "a task's cost is unknown when a run's cost is, or when it never ran");

    var r = bench::Line {};
    check(bench::parse_line("{\"task\":\"t\",\"passed\":false,\"unchecked\":true,\"cost_known\":true,\"cost_usd\":0.5}", r) && r.unchecked && r.known, "a row says when its check was not run and when its cost is known");
    var old = bench::Line {}; var old_done = bench::Line {}; var no_result = bench::Line {};
    check(bench::parse_line("{\"task\":\"t\",\"passed\":true,\"cost_usd\":0.5}", old) && !old.known, "a row that says neither that it finished nor that its cost is known has an unknown cost");
    check(bench::parse_line("{\"task\":\"t\",\"passed\":true,\"finished\":true,\"cost_usd\":0.5}", old_done) && old_done.known, "a row from before cost_known has a known cost when the run finished");
    check(bench::parse_line("{\"task\":\"t\",\"finished\":true,\"cost_known\":false,\"cost_usd\":0}", no_result) && !no_result.known, "a row that says its cost is unknown is believed");

    var rows: bench::Line[>..] = [];
    rows.push(bench::Line { task: "t", passed: true, known: true, cost: 0.2 });
    rows.push(bench::Line { task: "t", skipped: true });
    rows.push(bench::Line { task: "t", unchecked: true, known: true, cost: 0.4 });
    rows.push(bench::Line { task: "other", passed: true, known: true, cost: 9.0 });
    let s = bench::side(rows, "t");
    check(s.ran == 2 && s.r == 1 && s.p == 1 && s.u == 2 && s.cost > 0.29 && s.cost < 0.31, "a skipped repeat and a run without a check are not judged; the cost is of the runs that ran");
    rows.push(bench::Line { task: "t", passed: true });
    check(bench::side(rows, "t").cost < 0.0, "one run without a known cost makes the task's cost unknown");
    let gone = bench::side(rows, "absent");
    check(gone.ran == 0 && gone.r + gone.u == 0 && gone.cost < 0.0, "a task a file does not have has no runs and no cost");

    var a: bench::Agg[>..] = [];
    a.push(bench::Agg { task: "b", a: sd(2, 2, 0, 0, 0.1), b: sd(1, 1, 1, 1, 0.1) });
    check(rule(a) == bench::UNCLEAR, "one pass and one skipped repeat is not a task that now passes");
    a.clear();
    a.push(bench::Agg { task: "t1", a: sd(1, 1, 1, 0, 0.1), b: sd(1, 1, 1, 0, 0.1) });
    check(rule(a) == bench::SAME, "the same results at the same cost are the same");
    a.push(bench::Agg { task: "t2", a: none(), b: sd(1, 1, 1, 0, 0.1) });
    check(rule(a) == bench::UNCLEAR, "a task only the after file has is not a gain");
    a.clear();
    a.push(bench::Agg { task: "t1", a: sd(1, 1, 1, 0, 0.1), b: sd(1, 1, 1, 0, 0.1) });
    a.push(bench::Agg { task: "t2", a: sd(1, 1, 1, 0, 0.1), b: none() });
    check(rule(a) == bench::UNCLEAR, "a task that passed and was not run again is not known to fail");
    a.push(bench::Agg { task: "t3", a: sd(1, 1, 1, 0, 0.1), b: sd(1, 1, 0, 0, 0.1) });
    check(rule(a) == bench::WORSE, "a task seen to fail is worse whatever the unknown ones did");
    a.clear();
    a.push(bench::Agg { task: "a", a: sd(3, 3, 3, 0, 0.01), b: sd(3, 3, 3, 0, 0.01) });
    a.push(bench::Agg { task: "b", a: sd(3, 3, 3, 0, 0.05), b: sd(3, 3, 3, 0, 0.047) });
    a.push(bench::Agg { task: "c", a: sd(3, 3, 3, 0, 1.0), b: sd(3, 3, 3, 0, 2.0) });
    let t = bench::tally(a);
    check(t.cost_a > 1.05 && t.cost_a < 1.07 && t.cost_b > 2.05 && t.cost_b < 2.06, "the cost compared is each task's median, added up");
    check(rule(a) == bench::UNCLEAR, "a costly task that doubles is not hidden by cheap ones");
    a.clear();
    a.push(bench::Agg { task: "t1", a: sd(1, 1, 0, 0, 0.1), b: sd(1, 1, 1, 0, -1.0) });
    check(rule(a) == bench::UNCLEAR && bench::tally(a).cost_b < 0.0, "more tasks passed at an unknown cost is unclear");
    a.clear();
    a.push(bench::Agg { task: "t1", a: sd(1, 1, 1, 0, 0.1), b: sd(1, 1, 1, 0, 0.05) });
    a.push(bench::Agg { task: "t2", a: sd(1, 1, 1, 0, 9.0), b: sd(0, 0, 0, 1, -1.0) });
    check(bench::tally(a).cost_a < 0.11 && rule(a) == bench::UNCLEAR, "a task one file never ran has no cost to compare and no known result");
    a.clear();
    a.push(bench::Agg { task: "t1", a: sd(1, 1, 0, 0, 0.1), b: sd(1, 1, 1, 0, 0.1) });
    check(rule(a) == bench::BETTER, "a task seen to pass now, at the same cost, is better");
    a.push(bench::Agg { task: "x", a: sd(1, 1, 0, 0, 9.0), b: sd(0, 0, 0, 1, -1.0) });
    check(bench::tally(a).partial && rule(a) == bench::UNCLEAR, "a gain is not better while a task never ran in one file: what it costs there is unknown");
    a.clear();
    a.push(bench::Agg { task: "t1", a: sd(1, 1, 0, 0, 0.1), b: sd(1, 1, 1, 0, 0.1) });
    a.push(bench::Agg { task: "x", a: sd(0, 0, 0, 2, -1.0), b: sd(0, 0, 0, 2, -1.0) });
    check(!bench::tally(a).partial && rule(a) == bench::UNCLEAR, "a task neither file ran leaves the costs comparable and its result unknown");
}

fn main() {
    unknowns();
    check_gate();
    check(bench::verdict(2, 1, 1, 0.1, 0.1) == bench::WORSE, "fewer tasks passed is worse");
    check(bench::verdict(2, 3, 1, 0.1, 0.1) == bench::WORSE, "more passed but one newly failing is still worse");
    check(bench::verdict(2, 3, 0, 0.1, 0.1) == bench::BETTER, "more passed, none lost, same cost is better");
    check(bench::verdict(2, 3, 0, 0.1, 0.5) == bench::UNCLEAR, "more passed at five times the cost is unclear");
    check(bench::verdict(2, 2, 0, 0.1, 0.104) == bench::SAME, "a cost change under 5% is the same");
    check(bench::verdict(2, 2, 0, 0.1, 0.106) == bench::UNCLEAR, "same results, cost up over 5%, is unclear");
    check(bench::verdict(2, 2, 0, 0.1, 0.094) == bench::BETTER, "same results, over 5% cheaper, is better");
    check(bench::verdict(0, 0, 0, 0.0, 0.0) == bench::SAME, "nothing passed on either side, no cost, is the same");
    check(bench::verdict(2, 2, 0, 0.0, 0.01) == bench::UNCLEAR, "a cost that appears from zero is unclear");
    var v: f64[>..] = [3.0, 1.0, 2.0];
    check(bench::median(v) == 2.0, "median of an odd count");
    v.push(10.0);
    check(bench::median(v) == 2.5, "median of an even count");
    var e: f64[>..] = [];
    check(bench::median(e) == 0.0, "median of nothing is 0");
    var r = bench::Line {};
    check(bench::parse_line("{\"task\":\"t-a\",\"rep\":2,\"passed\":true,\"cost_usd\":0.25,\"seconds\":3.5}", r)
          && r.task[..] == "t-a" && r.passed && r.cost == 0.25 && r.secs == 3.5, "a result line is read");
    var r2 = bench::Line {};
    check(!bench::parse_line("{\"rep\":1,\"passed\":true}", r2), "a line without a task is skipped");
    check(!bench::parse_line("not json", r2), "a broken line is skipped");
    check(bench::good_name("my-task-2") && !bench::good_name("../x") && !bench::good_name("") && !bench::good_name("A b"),
          "task names are lowercase letters, digits and dashes");
    if fails > 0 { print(fails, " FAILED"); ::exit(1); }
    print("ALL PASS");
}
