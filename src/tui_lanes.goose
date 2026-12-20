// Subagent dashboard rows and the status-line goose's moods. Pure helpers, used by src/tui_view.goose.
namespace tlane;
import std;

let MAX_ROWS: i64 = 8;
let SPIN = ["⠋", "⠙", "⠹", "⠸", "⠼", "⠴", "⠦", "⠧", "⠇", "⠏"];

// Counts lanes in tv::lanes text ("state\tdesc\tseconds\tcost_usd\n" per lane) by state.
fn counts(text: const u8[:]) -> i64, i64, i64, i64 {
    var run = 0; var ok = 0; var err = 0; var wait = 0;
    each_split(text, '\n') {
        if starts_with(it, "run\t") { run++; } else if starts_with(it, "ok\t") { ok++; }
        else if starts_with(it, "err\t") { err++; } else if starts_with(it, "wait\t") { wait++; }
    };
    return run, ok, err, wait;
}

fn row(out: u8[>..]&, line: const u8[:], w: i64, t: f64) {
    let st, r1, _a = split_once(line, '\t');
    let desc, r2, _b = split_once(r1, '\t');
    let secs, cost, _c = split_once(r2, '\t');
    out.append("  ");
    if st == "run" { out.append("\x1b[38;5;214m"); out.append(SPIN[((t * 10.0) as i64) % SPIN.len]); }
    else if st == "ok" { out.append("\x1b[32m✓"); }
    else if st == "err" { out.append("\x1b[31m✗"); }
    else { out.append("\x1b[2m·"); }
    out.append("\x1b[0m ");
    var tail: u8[>..] = [];
    if st != "wait" { tail.append(str(secs, "s")); }
    else { tail.append("queued"); }
    let c, hc = parse_flt(cost);
    if hc && c > 0.0 { tail.append(" · $"); format_flt(tail, c, 3); }
    // description fills the middle, seconds and cost stay right-aligned
    let tcols = count(tail) { ch => (ch & 0xC0) != 0x80 };
    let room = max(w - 4 - tcols - 2, 4);
    var d: u8[>..] = [];
    var n = 0;
    for ch in desc { if n < room || (ch & 0xC0) == 0x80 { d.push(ch); if (ch & 0xC0) != 0x80 { n++; } } }
    out.append(if st == "wait" { "\x1b[2m" } else { "" }); out.append(d); out.append("\x1b[0m");
    var gap = room - n; while gap > 0 { out.push(' '); gap--; }
    out.append("\x1b[2m  "); out.append(tail); out.append("\x1b[0m\n");
}

// Renders the dashboard into out, one '\n'-terminated row per line, and returns the row count.
// At most MAX_ROWS lanes show one row each; with more, a summary row and the running lanes follow,
// padded to MAX_ROWS so the layout does not jump while lanes finish.
fn dash(text: const u8[:], w: i64, t: f64, out: u8[>..]&) -> i64 {
    var n = 0;
    each_split(text, '\n') { if it.len > 0 { n++; } };
    guard n > 0 else { return 0; }
    if n <= MAX_ROWS {
        each_split(text, '\n') { if it.len > 0 { row(out, it, w, t); } };
        return n;
    }
    let run, ok, err, wait = counts(text);
    out.append(str("  \x1b[38;5;214m", run, " running\x1b[0;2m · ", ok + err, " done"));
    if err > 0 { out.append(str(" (\x1b[0;31m", err, " failed\x1b[0;2m)")); }
    out.append(str(" · ", wait, " queued\x1b[0m\n"));
    var rows = 1;
    each_split(text, '\n') { if rows < MAX_ROWS && starts_with(it, "run\t") { row(out, it, w, t); rows++; } };
    while rows < MAX_ROWS { out.push('\n'); rows++; }
    return MAX_ROWS;
}

// ---------- goose moods ----------
let M_SWIM:  i64 = 0;   // busy: the swimming goose
let M_NONE:  i64 = 1;   // idle, nothing to show
let M_CHEER: i64 = 2;   // a test run just passed
let M_HONK:  i64 = 3;   // a tool just failed
let M_SLEEP: i64 = 4;   // idle for a minute
let M_FLY:   i64 = 5;   // several subagents running: V-formation

let EVENT_S: f64 = 2.0;
let SLEEP_S: f64 = 60.0;

var ev:       i64 = 1;     // M_NONE, M_CHEER or M_HONK
var ev_t:     f64 = -100.0;
var idle_t0:  f64 = 0.0;   // when the last turn ended
var last_cmd: u8[>..];     // bash command of the running tool

fn is_test_cmd(cmd: const u8[:]) -> bool {
    for k in ["scripts/test.sh", "pytest", "cargo test", "go test", "npm test", "npm run test", "yarn test",
              "pnpm test", "bun test", "make test", "_test", "test.sh"] {
        if find(cmd, k) >= 0 { return true; }
    }
    return false;
}

fn tool_start(name: const u8[:], command: const u8[:]) { last_cmd.clear(); if name == "bash" { last_cmd.append(command); } }
// A bash run counts as failed when the tool reports a non-zero exit ("[exit code N]" suffix) or a timeout.
fn tool_end(name: const u8[:], output: const u8[:], is_error: bool, now: f64) {
    let failed = is_error || (name == "bash" && (find(output, "\n[exit code ") >= 0 || find(output, "\n[timed out after ") >= 0));
    if failed { ev = M_HONK; ev_t = now; }
    else if name == "bash" && is_test_cmd(last_cmd) { ev = M_CHEER; ev_t = now; }
    last_cmd.clear();
}
fn turn_end(now: f64) { idle_t0 = now; }

// The mood to show at time now.
fn mood(now: f64, busy: bool, lanes_running: i64) -> i64 {
    if ev != M_NONE && now - ev_t < EVENT_S { return ev; }
    if busy { return if lanes_running > 1 { M_FLY } else { M_SWIM }; }
    if idle_t0 > 0.0 && now - idle_t0 >= SLEEP_S { return M_SLEEP; }
    return M_NONE;
}

// A non-swimming frame for the mood (the swim animation lives in tv::pond).
fn frame(m: i64, t: f64, out: u8[>..]&) {
    if m == M_CHEER {
        out.append(if ((t * 4.0) as i64) % 2 == 0 { "\x1b[38;5;77m\\(o>/ \x1b[1;32mtests pass!\x1b[0m" } else { "\x1b[38;5;77m _(^>  \x1b[1;32mtests pass!\x1b[0m" });
    } else if m == M_HONK {
        out.append("\x1b[38;5;77m_(O\x1b[38;5;214m>\x1b[1;31m! HONK\x1b[0m");
    } else if m == M_SLEEP {
        out.append("\x1b[2;38;5;77m_(-> \x1b[0;2mz");
        out.append(if ((t / 1.5) as i64) % 2 == 0 { "Z" } else { "z" });
        out.append("\x1b[0m");
    } else if m == M_FLY {
        // a V of geese seen from below, wings flapping (14 columns, like the pond)
        let up = ((t * 3.0) as i64) % 2 == 0;
        let g = if up { "\\v/" } else { "-v-" };
        out.append("\x1b[38;5;77m"); out.append(g); out.append(" "); out.append(g);
        out.append("\x1b[38;5;214m>\x1b[38;5;77m"); out.append(g); out.append(" "); out.append(g); out.append("\x1b[0m");
    }
}
