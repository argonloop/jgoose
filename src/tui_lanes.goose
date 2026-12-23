// Subagent dashboard rows, the loader and the current step of the status line. Pure helpers, used by src/tui_view.goose.
namespace tlane;
import std;
import src.theme;

let MAX_ROWS: i64 = 8;

// Counts lanes in tv::lanes text ("state\tdesc\tseconds\tcost_usd\ttools\tevents\n" per lane) by state.
fn counts(text: const u8[:]) -> i64, i64, i64, i64 {
    var run = 0; var ok = 0; var err = 0; var wait = 0;
    each_split(text, '\n') {
        if starts_with(it, "run\t") { run++; } else if starts_with(it, "ok\t") { ok++; }
        else if starts_with(it, "err\t") { err++; } else if starts_with(it, "wait\t") { wait++; }
    };
    return run, ok, err, wait;
}
// Lanes the user cancelled before they finished. Only desk::publish sets this state, when a batch ends early.
fn stopped(text: const u8[:]) -> i64 {
    var n = 0;
    each_split(text, '\n') { if starts_with(it, "stop\t") { n++; } };
    return n;
}

// Splits what follows the seconds of a lane: cost, tool calls, recent calls (0x1f between them).
// The last two are empty when the lane does not carry them.
fn extras(rest: const u8[:]) -> const u8[:], const u8[:], const u8[:] {
    let cost, more, _a = split_once(rest, '\t');
    let tools, events, _b = split_once(more, '\t');
    return cost, tools, events;
}

fn row(out: u8[>..]&, line: const u8[:], w: i64, t: f64) {
    let st, r1, _a = split_once(line, '\t');
    let desc, r2, _b = split_once(r1, '\t');
    let secs, r3, _c = split_once(r2, '\t');
    let cost, _tools, _events = extras(r3);
    out.append("  ");
    if st == "run" { theme::spin(t, out); }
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
    out.append("  "); theme::paint(theme::SPINNER, out);
    out.append(str(run, " running\x1b[0;2m · ", ok + err, " done"));
    if err > 0 { out.append(str(" (\x1b[0;31m", err, " failed\x1b[0;2m)")); }
    out.append(str(" · ", wait, " queued\x1b[0m\n"));
    var rows = 1;
    each_split(text, '\n') { if rows < MAX_ROWS && starts_with(it, "run\t") { row(out, it, w, t); rows++; } };
    while rows < MAX_ROWS { out.push('\n'); rows++; }
    return MAX_ROWS;
}

// ---------- loader ----------
// A small square with a bar sliding clockwise around it, in braille dots: 5 columns by LOAD_H rows, so 10 x 12 dots.
// The bar is a 2 x 2 block stretched over BAR of the LAP places along the edge of a 10 x 10 square. Square and bar never
// share a cell, so each keeps its own colour.
let LOAD_H: i64 = 3;
let LAP:    i64 = 32;
let BAR:    i64 = 7;
let LAP_S:  f64 = 2.0;

// Rows for the status line in a window of h rows when it ends above row below: the loader must leave some transcript.
fn status_h(h: i64, below: i64) -> i64 { return if h >= 20 && below - LOAD_H >= 4 { LOAD_H } else { 1 }; }

fn loader_pos(t: f64) -> i64 { return ((t / LAP_S * LAP) as i64) % LAP; }

fn in_bar(pos: i64, x: i64, y: i64) -> bool {
    for i in 0..BAR {
        let q = (pos + i) % LAP;
        let bx = if q < 8 { q } else if q < 16 { 8 } else if q < 24 { 24 - q } else { 0 };
        let by = if q < 8 { 0 } else if q < 16 { q - 8 } else if q < 24 { 8 } else { 32 - q };
        if x >= bx && x < bx + 2 && y >= by && y < by + 2 { return true; }
    }
    return false;
}

// Row r (0..LOAD_H) of the loader, always 5 columns wide.
fn loader_row(pos: i64, r: i64, bar_colour: const u8[:], square_colour: const u8[:], out: u8[>..]&) {
    let DOT = [0x01, 0x08, 0x02, 0x10, 0x04, 0x20, 0x40, 0x80];   // braille bit of each dot, row by row
    for c in 0..5 {
        var bits: i64 = 0; var square = false;
        for k in 0..8 {
            let x = c * 2 + k % 2; let y = r * 4 + k / 2 - 1;
            let mid = x >= 4 && x < 6 && y >= 4 && y < 6;
            if mid { square = true; }
            if mid || in_bar(pos, x, y) { bits += DOT[k]; }
        }
        if bits == 0 { out.push(' '); continue; }
        out.append(if square { square_colour } else { bar_colour });
        out.push(0xE2); out.push((0xA0 + bits / 64) as u8); out.push((0x80 + bits % 64) as u8);
    }
    out.append("\x1b[0m");
}

// ---------- current step ----------
let EVENT_S:   f64 = 3.0;
let EVENT_CMD: i64 = 50;   // bytes of the command shown with its result

var verb:      u8[>..];       // what the turn is doing now; empty = thinking
var answering: bool = false;  // with no tool running: the reply is streaming
var what:      u8[>..];       // the file, command or pattern it is doing it to
var testing:   bool = false;  // the running command is a test run; what may be cut too short to tell
var event:     u8[>..];       // result of the last tool worth a mention
var event_ok:  bool = false;
var event_t:   f64  = -100.0;
var done:      u8[>..];       // how the last turn ended, shown until the next one

fn is_test_cmd(cmd: const u8[:]) -> bool {
    for k in ["scripts/test.sh", "pytest", "cargo test", "go test", "npm test", "npm run test", "yarn test",
              "pnpm test", "bun test", "make test", "_test", "test.sh"] {
        if find(cmd, k) >= 0 { return true; }
    }
    return false;
}

fn verb_for(tool: const u8[:]) -> const u8[:] {
    if tool == "bash" { return "Running"; }
    if tool == "read" { return "Reading"; }
    if tool == "write" { return "Writing"; }
    if tool == "edit" || tool == "multiedit" { return "Editing"; }
    if tool == "ls" { return "Listing"; }
    if tool == "grep" || tool == "glob" || tool == "websearch" { return "Searching"; }
    if tool == "webfetch" { return "Fetching"; }
    if tool == "todo" { return "Planning"; }
    if tool == "subagent" { return "Delegating"; }
    return "Using";
}

fn set_step(v: const u8[:], w: const u8[:]) { answering = false; verb.clear(); verb.append(v); what.clear(); what.append(w); }

fn tool_start(name: const u8[:], about: const u8[:]) {
    let v = verb_for(name); testing = name == "bash" && is_test_cmd(about);
    set_step(v, if v == "Using" { name } else if name == "todo" { "" } else { about });
}

// For a result from a saved session, where only the text is left: an "[exit code N]" line that ends the output. The text
// of hooks and reminders comes after that.
fn exit_reported(output: const u8[:]) -> bool {
    var own = output[..];
    for mark in ["\n[PostToolUse hook", "\n\n[jgoose] "] { let k = find(own, mark); if k >= 0 { own = own[..k]; } }
    guard ends_with(own, "]") else { return false; }
    var from: i64 = own.len - 1;
    while from > 0 && own[from] != '\n' { from--; }
    return starts_with(own[from..], "\n[exit code ");
}
// exit: the exit code of a bash call, -1 when it is not known.
fn tool_failed(name: const u8[:], output: const u8[:], is_error: bool, exit: i32 = -1) -> bool {
    return is_error || (name == "bash" && (if exit >= 0 { exit != 0 } else { exit_reported(output) }));
}
fn tool_end(name: const u8[:], output: const u8[:], is_error: bool, now: f64, exit: i32 = -1) {
    let failed = tool_failed(name, output, is_error, exit);
    if failed || testing {
        event.clear();
        if name != "bash" { event.append(name); }
        else if what.len <= EVENT_CMD { event.append(what); }
        else {   // a long command must not push the result off the screen
            var e = EVENT_CMD; while e > 0 && (what[e] & 0xC0) == 0x80 { e--; }
            event.append(trim_end(what[0..e])); event.append("...");
        }
        event.append(if failed { " failed" } else { " passed" });
        event_ok = !failed; event_t = now;
    }
    set_step("", "");
}

fn turn_start() { set_step("", ""); event_t = -100.0; done.clear(); }
// How a turn ended.
let DONE: i64 = 0; let STOPPED: i64 = 1; let DENIED: i64 = 2; let FAILED: i64 = 3;
var ended: i64 = 0;
fn turn_end(secs: i64, how: i64) {
    ended = how; event_ok = how == DONE;
    done.clear();
    if how == DENIED { done.append("Denied"); return; }   // the user just answered: the time says nothing
    done.append(if how == STOPPED { "Stopped after " } else if how == FAILED { "Failed after " } else { "Done in " });
    if secs >= 60 { done.append(str(secs / 60, "m ")); }
    done.append(str(secs % 60, "s"));
}
fn has_event(now: f64) -> bool { return now - event_t < EVENT_S; }

// "[2/5] " from the todo list ("[x] ...", "[~] ...", "[ ] ..." lines) while some of it is open.
fn progress(todo: const u8[:], out: u8[>..]&) {
    var n = 0; var d = 0;
    each_split(todo, '\n') { if it.len > 4 && it[0] == '[' && it[2] == ']' { n++; if it[1] == 'x' { d++; } } };
    if d < n { out.append(str("[", d + 1, "/", n, "] ")); }
}
