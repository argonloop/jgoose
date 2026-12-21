// Unit tests for src/bench.goose: the verdict rules, the median and reading result lines.
import std;
import os;
import src.types;
import src.bench;

var fails = 0;
fn check(ok: bool, what: const u8[:]) { if !ok { print("FAIL ", what); fails++; } else { print("ok   ", what); } }

fn main() {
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
