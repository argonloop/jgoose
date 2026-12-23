// Unit tests for src/tui_lanes.goose: subagent dashboard rows, the loader and the current step.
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

// The loader at a place of the lap as 12 lines of 10 dots, read back from its braille.
fn picture(pos: i64) -> u8[>..] {
    var out: u8[>..] = [];
    let DOT = [0x01, 0x08, 0x02, 0x10, 0x04, 0x20, 0x40, 0x80];
    for r in 0..tlane::LOAD_H {
        var o: u8[>..] = []; tlane::loader_row(pos, r, "", "", o);
        let row = strip(o);
        var bits: i64[>..] = []; var i = 0;
        while i < row.len { if row[i] == ' ' { bits.push(0); i++; } else { bits.push((row[i + 1] as i64 - 0xA0) * 64 + row[i + 2] as i64 - 0x80); i += 3; } }
        for y in 0..4 { for b in bits { for x in 0..2 { out.push(if (b & DOT[y * 2 + x]) != 0 { 'X' } else { '.' }); } } }
    }
    return out;
}
fn progress(todo: const u8[:]) -> u8[>..] { var o: u8[>..] = []; tlane::progress(todo, o); return o; }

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

    // ---- loader ----
    check(picture(0) == "..........XXXXXXXX..XXXXXXXX..........................XX........XX......................................................", str("bar along the top:\n", picture(0)));
    check(picture(27) == "..........XXX.......XXX.......XX........XX........XX..XX....XX..XX....XX................................................", str("bar bent round the top left corner:\n", picture(27)));
    {
        var sizes = true; var moves = true; var square = true;
        for p in 0..tlane::LAP {
            let pic = picture(p);
            if pic.len != 120 || pic[..] == picture((p + 1) % tlane::LAP)[..] { moves = false; }
            if pic[54] != 'X' || pic[55] != 'X' || pic[64] != 'X' || pic[65] != 'X' { square = false; }
            for r in 0..tlane::LOAD_H { var o: u8[>..] = []; tlane::loader_row(p, r, "", "", o); if md::vis_width(strip(o)) != 5 { sizes = false; } }
        }
        check(sizes, "loader rows are always 5 columns");
        check(moves, "loader moves at every place of the lap");
        check(square, "the square in the middle stays");
    }
    check(tlane::loader_pos(0.0) == 0 && tlane::loader_pos(1.0) == 16 && tlane::loader_pos(2.0) == 0, "one lap takes 2 seconds");

    check(tlane::status_h(40, 30) == 3 && tlane::status_h(18, 14) == 1, "the loader needs 20 rows");
    check(tlane::status_h(20, 3) == 1 && tlane::status_h(20, 6) == 1 && tlane::status_h(20, 7) == 3, "and gives way when tasks and subagents take the space");

    // ---- current step ----
    check(tlane::is_test_cmd("cd x && scripts/test.sh tui") && tlane::is_test_cmd("pytest -q") && tlane::is_test_cmd("cargo test --lib")
          && tlane::is_test_cmd("go test ./...") && tlane::is_test_cmd("npm test") && !tlane::is_test_cmd("ls -la") && !tlane::is_test_cmd("cargo build"),
          "is_test_cmd");
    tlane::turn_start();
    check(tlane::verb.len == 0 && tlane::done.len == 0 && !tlane::has_event(0.0), "a turn starts clean");
    tlane::tool_start("bash", "npm test"); check(tlane::verb == "Running" && tlane::what == "npm test", "bash step");
    tlane::tool_end("bash", "ok", false, 10.0);
    check(tlane::has_event(11.0) && tlane::event_ok && tlane::event == "npm test passed" && tlane::verb.len == 0, "a passing test run is mentioned");
    check(!tlane::has_event(13.5), "and forgotten after 3 seconds");
    tlane::tool_start("bash", "ls"); tlane::tool_end("bash", "a b", false, 20.0); check(!tlane::has_event(20.5), "other commands are not mentioned");
    tlane::tool_start("bash", "pytest"); tlane::tool_end("bash", "1 failed\n[exit code 1]", false, 30.0);
    check(tlane::has_event(30.5) && !tlane::event_ok && tlane::event == "pytest failed", "a failing command is mentioned");
    tlane::tool_start("read", "a.py"); check(tlane::verb == "Reading" && tlane::what == "a.py", "read step");
    check(!tlane::tool_failed("bash", "\n[exit code 0]\n", false) && !tlane::tool_failed("bash", "log\n[exit code 1]\nall good\n", false), "an exit code that a command printed is not its result");
    check(tlane::tool_failed("bash", "a\n[exit code 1]\nb\n[exit code 2]", false) && tlane::tool_failed("bash", "x\n[exit code 1]\n[PostToolUse hook] y", false), "the reported exit code counts, also before the text of a hook");
    check(tlane::tool_failed("bash", "x\n[exit code 1]\n[PostToolUse hook] log\n[exit code 0]\nmore", false) && !tlane::tool_failed("bash", "x\n[PostToolUse hook] log\n[exit code 1]", false), "an exit code in the text of a hook does not count");
    check(tlane::tool_failed("bash", "log\n[PostToolUse hook] ordinary output\n[exit code 1]", false, 1) && !tlane::tool_failed("bash", "x\n[exit code 1]", false, 0), "a known exit code decides, whatever the command printed");
    tlane::tool_end("read", "no such file", true, 40.0); check(tlane::event == "read failed", "a failing tool is mentioned");
    tlane::tool_start("mcp_files_list", "x"); check(tlane::verb == "Using" && tlane::what == "mcp_files_list", "unknown tools show their name");
    tlane::turn_end(48, tlane::DONE); check(tlane::done == "Done in 48s" && tlane::event_ok, "done line");
    tlane::turn_end(125, tlane::STOPPED); check(tlane::done == "Stopped after 2m 5s" && !tlane::event_ok, "stopped line");
    tlane::turn_end(3, tlane::DENIED); check(tlane::done == "Denied" && !tlane::event_ok, "denied line");
    tlane::turn_end(14, tlane::FAILED); check(tlane::done == "Failed after 14s" && !tlane::event_ok, "failed line");
    check(progress("[x] a\n[~] bb\n[ ] c\n") == "[2/3] " && progress("[x] a\n") == "" && progress("") == "", "todo progress");

    if fails == 0 { print("ALL PASS"); } else { print(fails, " FAILED"); exit(1); }
}
