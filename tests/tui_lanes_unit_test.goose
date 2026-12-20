// Unit tests for src/tui_lanes.goose: subagent dashboard rows and the goose mood state machine.
import std;
import os;
import src.markdown;
import src.tui_lanes;

var fails = 0;
fn check(ok: bool, what: const u8[:]) { if !ok { print("FAIL ", what); fails++; } else { print("ok   ", what); } }
fn strip(s: const u8[:]) -> u8[>..] {
    var out: u8[>..] = [];
    var i = 0;
    while i < s.len { if s[i] == 0x1b { i += md::esc_len(s, i); } else { out.push(s[i]); i++; } }
    return out;
}
fn nlines(s: const u8[:]) -> i64 { return count(s) { c => c == '\n' }; }
fn maxw(s: const u8[:]) -> i64 { var w = 0; each_split(s, '\n') { w = max(w, md::vis_width(it)); }; return w; }

fn main() {
    // ---- dashboard ----
    { var o: u8[>..] = []; check(tlane::dash("", 80, 0.0, o) == 0 && o.len == 0, "dash empty"); }
    {
        var o: u8[>..] = [];
        let n = tlane::dash("run\tfix parser\t12\t0\nok\twrite docs\t30\t0.0123\nerr\tbench\t5\t0\nwait\tlint\t0\t0\n", 60, 0.0, o);
        let p = strip(o);
        check(n == 4 && nlines(o) == 4, "dash one row per lane");
        check(find(p, "⠋ fix parser") >= 0 && find(p, "12s") >= 0, "dash running row: spinner, desc, seconds");
        check(find(p, "✓ write docs") >= 0 && find(p, "30s · $0.012") >= 0, "dash ok row: check, cost");
        check(find(p, "✗ bench") >= 0, "dash err row");
        check(find(p, "· lint") >= 0 && find(p, "queued") >= 0, "dash wait row shows queued");
        check(maxw(p) <= 60, "dash fits width");
        var same = true; var w0 = -1;
        each_split(p, '\n') { if it.len > 0 { let ww = md::vis_width(it); if w0 < 0 { w0 = ww; } else if ww != w0 { same = false; } } };
        check(same, "dash rows right-aligned to the same width");
    }
    {   // spinner animates
        var a: u8[>..] = []; var b: u8[>..] = [];
        tlane::dash("run\tx\t1\t0\n", 40, 0.0, a); tlane::dash("run\tx\t1\t0\n", 40, 0.15, b);
        check(a[..] != b[..], "dash spinner advances");
    }
    {   // long descriptions truncate, wide chars count as wide
        var o: u8[>..] = [];
        tlane::dash("run\taaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa\t3\t0\n", 30, 0.0, o);
        check(maxw(strip(o)) <= 30, "dash truncates long descriptions");
    }
    {   // more than 8 lanes: summary + running, fixed at 8 rows
        var t: u8[>..] = [];
        for i in 0..12 { t.append(str("run\trunning ", i, "\t", i, "\t0\n")); }
        for i in 0..20 { t.append(str("ok\tdone ", i, "\t9\t0\n")); }
        t.append("err\tbroken\t2\t0\n");
        for i in 0..17 { t.append(str("wait\tq ", i, "\t0\t0\n")); }
        var o: u8[>..] = [];
        let n = tlane::dash(t, 80, 0.0, o);
        let p = strip(o);
        check(n == 8 && nlines(o) == 8, "dash collapses to 8 rows");
        check(starts_with(p, "  12 running · 21 done (1 failed) · 17 queued"), "dash summary row");
        check(find(p, "running 0") >= 0 && find(p, "running 6") >= 0 && find(p, "running 7") < 0, "dash shows the first running lanes");
        check(find(p, "done 0") < 0 && find(p, "q 0") < 0, "dash hides finished and queued lanes when collapsed");
        // later, fewer running: still 8 rows (no jumping)
        var t2: u8[>..] = [];
        t2.append("run\tlast\t50\t0\n");
        for i in 0..40 { t2.append(str("ok\td ", i, "\t1\t0\n")); }
        var o2: u8[>..] = [];
        check(tlane::dash(t2, 80, 0.0, o2) == 8 && nlines(o2) == 8, "dash keeps 8 rows as lanes finish");
    }
    {
        let r, k, e, w = tlane::counts("run\ta\t1\t0\nok\tb\t1\t0\nok\tc\t1\t0\nerr\td\t1\t0\nwait\te\t0\t0\n");
        check(r == 1 && k == 2 && e == 1 && w == 1, "counts by state");
    }

    // ---- goose moods ----
    check(tlane::mood(1.0, false, 0) == tlane::M_NONE, "mood idle before any turn");
    check(tlane::mood(1.0, true, 0) == tlane::M_SWIM, "mood busy swims");
    check(tlane::mood(1.0, true, 1) == tlane::M_SWIM, "mood one lane swims");
    check(tlane::mood(1.0, true, 3) == tlane::M_FLY, "mood several lanes fly");
    check(tlane::is_test_cmd("cd x && scripts/test.sh tui") && tlane::is_test_cmd("pytest -q") && tlane::is_test_cmd("cargo test --lib")
          && tlane::is_test_cmd("go test ./...") && tlane::is_test_cmd("npm test") && !tlane::is_test_cmd("ls -la") && !tlane::is_test_cmd("cargo build"),
          "is_test_cmd");
    // passing test run: cheer for ~2s, then back to swimming
    tlane::tool_start("bash", "scripts/test.sh");
    tlane::tool_end("bash", "ALL PASS", false, 10.0);
    check(tlane::mood(10.5, true, 0) == tlane::M_CHEER, "cheer after passing tests");
    check(tlane::mood(11.9, false, 0) == tlane::M_CHEER, "cheer shows when idle too");
    check(tlane::mood(12.1, true, 0) == tlane::M_SWIM, "cheer ends after 2s");
    // non-test bash success: no cheer
    tlane::tool_start("bash", "ls");
    tlane::tool_end("bash", "a b", false, 20.0);
    check(tlane::mood(20.5, true, 0) == tlane::M_SWIM, "plain bash: no event");
    // failing test run (non-zero exit reported in output): honk, not cheer
    tlane::tool_start("bash", "pytest");
    tlane::tool_end("bash", "1 failed\n[exit code 1]", false, 30.0);
    check(tlane::mood(30.5, true, 0) == tlane::M_HONK, "honk after failing test run");
    check(tlane::mood(32.5, true, 0) == tlane::M_SWIM, "honk ends after 2s");
    // any failed tool honks
    tlane::tool_start("read", "");
    tlane::tool_end("read", "no such file", true, 40.0);
    check(tlane::mood(41.0, true, 4) == tlane::M_HONK, "honk beats flying");
    check(tlane::mood(42.5, true, 4) == tlane::M_FLY, "fly after honk");
    // idle a minute after a turn: sleep
    tlane::turn_end(100.0);
    check(tlane::mood(130.0, false, 0) == tlane::M_NONE, "awake after 30s idle");
    check(tlane::mood(160.5, false, 0) == tlane::M_SLEEP, "asleep after 60s idle");
    check(tlane::mood(160.5, true, 0) == tlane::M_SWIM, "a new turn wakes the goose");

    // ---- frames ----
    { var o: u8[>..] = []; tlane::frame(tlane::M_HONK, 0.0, o); check(find(strip(o), "_(O>!") >= 0 && find(o, "HONK") >= 0, "honk frame"); }
    { var o: u8[>..] = []; tlane::frame(tlane::M_SLEEP, 0.0, o); check(starts_with(strip(o), "_(-> z"), "sleep frame"); }
    { var o: u8[>..] = []; tlane::frame(tlane::M_CHEER, 0.0, o); check(find(o, "tests pass") >= 0, "cheer frame"); }
    { var o: u8[>..] = []; tlane::frame(tlane::M_FLY, 0.0, o); check(count(strip(o)) { c => c == 'v' } == 4, "fly frame: four geese"); }
    { var o: u8[>..] = []; tlane::frame(tlane::M_NONE, 0.0, o); check(o.len == 0, "none frame empty"); }

    if fails == 0 { print("ALL PASS"); } else { print(fails, " FAILED"); exit(1); }
}
