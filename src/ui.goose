// Terminal output. OWNER: session-cli lane. Keep signatures stable.
namespace ui;
import std;
import os;
import json;
import src.sys;
import src.tui_view;
import src.signal;
import src.tui_workspace;
import src.tui_lanes;
import src.tools;

// Headless (-p): the final answer alone goes to stdout (printed by the caller); streamed text is
// suppressed, tool rows and info go to stderr, and interactive questions are denied.
var headless = false;
// Live headless output: LIVE_TEXT (-p with a terminal as stdout) shows the reply as it arrives, LIVE_JSON
// (--stream-json) prints one event per line. Off for pipes and --json: their readers expect the final answer alone.
let LIVE_TEXT: i32 = 1; let LIVE_JSON: i32 = 2;
var live: i32 = 0;
var answer = false;          // a reply of the turn itself is arriving (not e.g. a compaction summary)
var mid_line = false;        // LIVE_TEXT: the text so far does not end with a newline
fn end_line() { if mid_line { mid_line = false; ::write_stdout("\n"); ::flush_stdout(); } }
// One --stream-json line. An empty key2 is left out, and so is is_error when err is negative.
fn live_event(kind: const u8[:], key: const u8[:], value: const u8[:], key2: const u8[:], value2: const u8[:], err: i32) {
    guard live == LIVE_JSON else { return; }
    var o: u8[>..] = [];
    o.push('{'); json::format_key(o, "type"); json::format_string(o, kind);
    o.push(','); json::format_key(o, key); json::format_string(o, value);
    if key2.len > 0 { o.push(','); json::format_key(o, key2); json::format_string(o, value2); }
    if err >= 0 { o.push(','); json::format_key(o, "is_error"); json::format_bool(o, err != 0); }
    o.append("}\n");
    ::write_stdout(o); ::flush_stdout();
}
fn live_text(s: const u8[:]) {
    guard answer && s.len > 0 else { return; }
    if live == LIVE_TEXT { ::write_stdout(s); ::flush_stdout(); mid_line = s[s.len - 1] != '\n'; }
    else { live_event("text", "text", s, "", "", -1); }
}
// The reply starts again: text already sent for it may repeat.
fn live_retry(s: const u8[:]) { if answer { live_event("retry", "message", s, "", "", -1); } }
// Text already shown for this reply is replaced by what follows.
fn restart_text(why: const u8[:]) { live_retry(why); if live != LIVE_JSON { stream_text("\n\n"); } }
// NO_COLOR (https://no-color.org): set and not empty means plain text here. The chat window has its own check in tv::enter.
fn no_color() -> bool { var v: u8[>..] = []; return ::env("NO_COLOR", v) && v.len > 0; }
fn color_out() -> bool { return !headless && sys::isatty(1) != 0 && !no_color(); }
fn w(s: const u8[:]) { if headless { end_line(); ::write_stderr(s); } else { ::write_stdout(s); } }
fn color_err() -> bool { return sys::isatty(2) != 0 && !no_color(); }
fn esc(code: const u8[:]) { if color_out() { ::write_stdout(code); } }

let RESET = "\x1b[0m"; let DIM = "\x1b[2m"; let RED = "\x1b[31m"; let CYAN = "\x1b[36m";
let GREEN = "\x1b[32m"; let BOLD = "\x1b[1m"; let THINK = "\x1b[3;38;5;241m";   // reasoning: italic grey, as in jcode

// One line, at most n bytes, newlines shown as spaces.
fn oneline(out: u8[>..]&, s: const u8[:], n: i64) {
    var e = min(n, s.len);
    while e > 0 && e < s.len && (s[e] & 0xC0) == 0x80 { e--; }   // do not split a UTF-8 sequence
    for c in s[0..e] { out.push(if c == '\n' || c == '\r' || c == '\t' { ' ' } else { c }); }
    if s.len > n { out.append("..."); }
}

// Every string value of "key" in a JSON text, in order (simple scan, enough for tool inputs).
fn field_values(input_json: const u8[:], key: const u8[:], vals: u8[>..]&, sep: const u8[:]) -> i64 {
    let pat = str("\"", key, "\"");
    var n = 0;
    var rest = input_json[..];
    loop {
        let _b, after, found = split_once(rest, pat);
        guard found else { break; }
        var i = 0;
        while i < after.len && (after[i] == ' ' || after[i] == ':') { i++; }
        guard i < after.len && after[i] == '"' else { rest = after; continue; }
        i++;
        var v: u8[>..] = [];
        while i < after.len && after[i] != '"' {
            if after[i] == '\\' && i + 1 < after.len { let c = after[i + 1]; v.push(if c == 'n' || c == 't' || c == 'r' { ' ' } else { c }); i += 2; }
            else { v.push(after[i]); i++; }
        }
        if n > 0 { vals.append(sep); }
        vals.append(v); n++;
        rest = after[min(i + 1, after.len)..];
    }
    return n;
}

// Tool-specific one-line summaries; false to fall back to the generic one.
fn summarize_tool(out: u8[>..]&, name: const u8[:], input_json: const u8[:]) -> bool {
    if name == "subagent" {
        var d: u8[>..] = [];
        let n = field_values(input_json, "description", d, " · ");
        guard n > 0 else { return false; }
        out.append(str(n, " task", if n == 1 { "" } else { "s" }, ": ")); oneline(out, d, 100);
        return true;
    }
    if name == "todo" {
        var a:  u8[>..] = []; field_values(input_json, "action", a, "");
        var c:  u8[>..] = []; field_values(input_json, "content", c, " · ");
        var st: u8[>..] = []; field_values(input_json, "status", st, "");
        guard a.len > 0 else { return false; }
        out.append(a);
        if c.len > 0 { out.append(": "); oneline(out, c, 90); }
        else if st.len > 0 { var id: u8[>..] = []; let _b, af, f = split_once(input_json, "\"id\""); if f { for ch in af { if ch >= '0' && ch <= '9' { id.push(ch); } else if id.len > 0 { break; } } }
            out.append(str(" #", id, " → ", st)); }
        return true;
    }
    return false;
}

// Subagent results as one line per task with a blank line between them.
fn subagent_preview(output: const u8[:], out: u8[>..]&) {
    var desc: u8[>..] = [];
    var first = true;
    each_split(output, '\n') {
        if starts_with(it, "## Subagent ") { let _h, d, f = split_once(it, ": "); desc.clear(); if f { desc.append(d); } }
        else if starts_with(it, "status: ") && desc.len > 0 {
            let ok = starts_with(it, "status: ok");
            let _s, cost, hc = split_once(it, "cost: ");
            if !first { out.append("\n\n"); }
            out.append(if ok { "✓ " } else { "✗ " });
            oneline(out, desc, 100);
            if hc { out.append("  · "); oneline(out, trim(cost), 40); }
            first = false; desc.clear();
        } else if starts_with(it, "total cost: ") { out.append("\n\n"); out.append(it); }
    };
}

// A short summary of a tool's JSON input: the most telling string field, else the raw JSON. Approval questions use it,
// so it keeps the command exactly as written.
fn summarize(out: u8[>..]&, input_json: const u8[:]) { summarize_as(out, input_json, false); }
// The same for a tool row: paths are shown from the project folder, shortened before the cut so the file name stays.
fn summarize_row(out: u8[>..]&, input_json: const u8[:]) { summarize_as(out, input_json, true); }
fn summarize_as(out: u8[>..]&, input_json: const u8[:], short: bool) {
    let keys = ["command", "file_path", "path", "pattern", "query", "url"];
    for k in keys {
        let pat = str("\"", k, "\"");
        let before, after, found = split_once(input_json, pat);
        guard found;
        let _b, rest, has = split_once(after, '"');
        guard has;
        // value until the next unescaped quote
        var v: u8[>..] = [];
        var i = 0;
        while i < rest.len && rest[i] != '"' {
            if rest[i] == '\\' && i + 1 < rest.len { let c = rest[i + 1]; v.push(if c == 'n' || c == 't' || c == 'r' { ' ' } else { c }); i += 2; }
            else { v.push(rest[i]); i++; }
        }
        var rv: u8[>..] = []; if short { rel(v, rv); } else { rv.append(v); }
        oneline(out, rv, 100);
        return;
    }
    oneline(out, input_json, 100);
}

var in_thinking = false;   // plain mode: break the line when reasoning ends
fn stream_text(s: const u8[:]) {
    if tv::active { tlane::answering = true; tv::append(tv::K_TEXT, s); tv::draw_soon(); return; }
    if headless { live_text(s); return; }
    if in_thinking { in_thinking = false; ::write_stdout("\n\n"); }
    ::write_stdout(s); ::flush_stdout(); }   // assistant text delta
fn stream_thinking(s: const u8[:]) {
    if tv::active { tlane::answering = false; tv::append(tv::K_THINK, s); tv::draw_soon(); return; }
    if headless { return; }
    if !in_thinking { in_thinking = true; esc(DIM); ::write_stdout("thinking: "); esc(RESET); }
    esc(THINK); ::write_stdout(s); esc(RESET); ::flush_stdout(); }

// Paths inside the project folder shown from it: "out.txt" for "<cwd>/out.txt". Chat window only.
fn path_char(c: u8) -> bool {
    return (c >= 'a' && c <= 'z') || (c >= 'A' && c <= 'Z') || (c >= '0' && c <= '9')
        || c == '/' || c == '.' || c == '_' || c == '-' || c == '~'
        || c == '+' || c == '@' || c == '%' || c == ',' || c >= 0x80;   // = and : stay breaks, so x=<cwd>/f is still shortened
}
fn rel(s: const u8[:], out: u8[>..]&) {
    guard tv::active && tv::files_root.len > 1 else { out.append(s); return; }
    let root = str(tv::files_root, "/");
    var i = 0;
    while i < s.len {
        let at_start = i == 0 || !path_char(s[i - 1]);   // only the folder at the start of a path, never inside one
        if at_start && i + root.len <= s.len && s[i..i + root.len] == root[..] { i += root.len; continue; }
        out.push(s[i]); i++;
    }
}
var edit_path: u8[>..] = [];   // the file of the running edit, from the project folder
fn tool_start(name: const u8[:], input_json: const u8[:]) {
    var l0: u8[>..] = [];
    if !summarize_tool(l0, name, input_json) { summarize_row(l0, input_json); }
    var l: u8[>..] = []; l.append(l0);
    if tv::active {
        var about: u8[>..] = [];
        var cv:    u8[>..] = [];
        if name == "bash" { field_values(input_json, "command", cv, " "); oneline(about, cv, 200); } else { about.append(l); }
        tlane::tool_start(name, about);
        edit_path.clear();
        if tools::is_edit(name) { var fp: u8[>..] = []; field_values(input_json, "file_path", fp, " "); var rp: u8[>..] = []; rel(fp, rp); tv::sanitize(rp, edit_path); }
        if name == "bash" { tlane::testing = tlane::is_test_cmd(cv); }
        tv::add(tv::K_RUN, str(name, "\x1f", l)); tv::draw(); return;
    }
    in_thinking = false;
    if headless { live_event("tool_start", "name", name, "input", input_json, -1); w(str("> ", name, " ", l, "\n")); return; }
    ::write_stdout("\n"); esc(DIM); ::write_stdout(str("> ", name, " ", l)); esc(RESET); ::write_stdout("\n"); ::flush_stdout();
}

fn tool_end(name: const u8[:], output: const u8[:], is_error: bool, exit: i32 = -1) {
    // preview: first 3 lines, each truncated
    var prev: u8[>..] = [];
    var lines = 0; var total = 0;
    let cap = if find(output, "\n@@ ") >= 0 { 16 } else { 3 };   // diffs from edit/write get a longer preview
    each_split(output, '\n') { if lines < cap && it.len > 0 { var r: u8[>..] = [];
        // only the status line write and edit print about the file; other output is shown as it is
        if lines == 0 && tools::is_edit(name) { rel(it, r); } else { r.append(it); }
        prev.append("  "); oneline(prev, r, 120); prev.push('\n'); lines++; } total++; };
    if tv::active {
        let failed = tlane::tool_failed(name, output, is_error, exit);
        var label:   u8[>..] = []; tv::sanitize(tlane::what, label);
        var preview: u8[>..] = []; tv::sanitize(prev, preview);
        let plus, minus = desk::delta(output);   // counted on the full output: the preview is cut
        desk::record(name, label, preview, !failed, name == "bash" && tlane::testing, plus, minus, edit_path);
        // A shell command can print a diff too: only edits show counts.
        if !failed && tools::is_edit(name) { tv::finish_tool(true, plus, minus); } else { tv::finish_tool(!failed); }
        tlane::tool_end(name, output, is_error, ::clock(), exit);
        if name == "todo" { tv::todo.clear(); tools::todo_lines(tv::todo); }
        if name == "subagent" && find(output, "## Subagent ") >= 0 {
            var sp: u8[>..] = []; subagent_preview(output, sp);
            tv::add(tv::K_PREV, sp); tv::draw(); return;
        }
        if total > lines + 1 { prev.append(str("... (", total, " lines, ", output.len, " bytes)\n")); }
        if is_error && output.len == 0 { prev.append(str(name, " failed\n")); }
        var t: u8[>..] = [];
        // Only the two-space prefix added above goes: the rest is the indentation of the output, which a diff needs to line up.
        each_split(prev, '\n') { if it.len > 0 { t.append(if starts_with(it, "  ") { it[2..] } else { it[..] }); t.push('\n'); } };
        tv::add(tv::K_PREV, trim_end(t)); tv::draw(); return;
    }
    live_event("tool_end", "name", name, "", "", if is_error { 1 } else { 0 });
    if is_error { esc(RED); } else { esc(DIM); }
    w(prev);
    if total > lines + 1 { w(str("  ... (", total, " lines, ", output.len, " bytes)\n")); }
    if is_error && output.len == 0 { w(str("  ", name, " failed\n")); }
    esc(RESET); ::flush_stdout();
}

// Transient UI feedback should not become part of the conversation.
fn hint(s: const u8[:]) {
    if tv::active { tv::note.clear(); tv::note.append(s); tv::draw(); }
    else { info(s); }
}
fn info(s: const u8[:]) {
    if tv::active { tv::add(tv::K_INFO, s); tv::draw(); return; }
    if headless { w(s); w("\n"); return; }
    esc(CYAN); ::write_stdout(s); esc(RESET); ::write_stdout("\n"); ::flush_stdout(); }
// A request that is tried again: in the chat window each attempt replaces the row of the one before.
fn retry(s: const u8[:]) {
    if tv::active { tv::retry_line(s); tv::draw(); return; }
    live_retry(s);
    info(s);
}
fn error(s: const u8[:]) {
    if tv::active { tv::add(tv::K_ERR, s); tv::draw(); return; }
    end_line();
    if color_err() { ::write_stderr(RED); }
    ::write_stderr(s);
    if color_err() { ::write_stderr(RESET); }
    ::write_stderr("\n");
}
// Ask yes/no on the terminal. Returns true for yes.
fn confirm(q: const u8[:]) -> bool {
    if tv::active { return tv::pick(q, "Yes\nNo", '\n', false, true) == 0; }
    if headless { w(str(q, " -> denied (headless; pass --yes to allow)\n")); return false; }
    esc(BOLD); ::write_stdout(q); ::write_stdout(" [y/N] "); esc(RESET); ::flush_stdout();
    var l: u8[>..] = []; guard ::read_line(l) else { return false; }
    let t = trim(l);
    return t == "y" || t == "Y" || t == "yes";
}
// Said once before the plain prompt loop reads from a stdin that is not a terminal.
let PIPED_LINES = "stdin is a pipe or file, not a terminal: every line is run as if you typed it (slash commands, ! shell commands, @file). To pass a task with piped text as data, use -p \"task\".";
// Read one user prompt. Returns false at EOF.
fn prompt(out: u8[>..]&) -> bool { ::write_stdout("\n"); esc(GREEN); esc(BOLD); ::write_stdout("> "); esc(RESET); ::flush_stdout(); return ::read_line(out); }
// Ask for one line of text (OAuth code paste). TUI: modal prompt; plain: the line on stdin.
// Returns false on Esc/Ctrl+C/EOF or when headless.
fn ask_line(q: const u8[:], out: u8[>..]&) -> bool {
    if tv::active { return tv::ask_line(q, out); }
    if headless { return false; }
    esc(BOLD); ::write_stdout(q); esc(RESET); ::flush_stdout();
    return ::read_line(out);
}

// Subagent lanes for the live dashboard (see tv::lanes for the format); empty clears it.
// OWNER: tui-swarm lane. Plain/headless mode ignores it.
fn lanes_set(text: const u8[:]) { if tv::active { desk::publish(text); tv::lanes.clear(); tv::lanes.append(text); tv::draw_soon(); } }

// Keeps the chat window moving during a long wait.
fn tick() { if tv::active { tv::draw_soon(); } }

// How long a loop that reads a reply may wait for more of it: short while streamed text is still being revealed, so the
// frames stay even, else idle.
fn wait_ms(idle: i32) -> i32 { return if tv::active && tv::hold > 0 { 15 } else { idle }; }

// Lets the rest of a streamed reply appear at its own pace before the next step, for at most FLOW_OUT_S seconds. What is
// left then shows at once with the next row or the end of the turn. False when the user cancelled meanwhile.
let FLOW_OUT_S: f64 = 0.8;
fn flow_out() -> bool {
    guard tv::active else { return true; }
    let t0 = ::clock();
    // Not while a paste is arriving: a longer turn could push a pause in it over tv::PASTE_IDLE, which cuts the paste off.
    while tv::hold > 0 && !tv::pasting && ::clock() - t0 < FLOW_OUT_S {
        if poll_cancel() { return false; }   // also draws
        ::sleep_ms(15);
    }
    return true;
}

// Cancel hook: the provider and long-running tools call this between polls; the TUI makes it
// return true after Esc / Ctrl+C. Plain mode never cancels. A cancel also marks the running tool
// cancelled, which ends the turn (the agent loop clears the mark before each tool and reads it after).
fn poll_cancel() -> bool {
    guard tv::active else { return false; }
    sig::poll();   // the phone can stop the turn too
    let key = tv::poll_cancel();
    let phone = sig::take_stop();
    guard key || phone else { return false; }
    sys::tool_cancelled = true;
    return true;
}

// Ask the user to pick one of `options` ("\n"-separated labels, e.g. "Yes\nYes, always this session\nNo").
// Returns the chosen index, or -1 if cancelled (Esc). Plain mode: numbered prompt on stdin.
// OWNER: chatbox lane (TUI version: arrow-key selectable box).
// body: the full text to approve. The chat window shows it inside the box, plain mode prints it under the question.
// phone_q, phone_body: set for approvals that may also be answered on the phone (see sig::ask): the question and the full
// text, nothing shortened. The first option must then mean "yes, once" and the last one "no".
fn choose(q: const u8[:], options: const u8[:], body: const u8[:] = "", phone_q: const u8[:] = "", phone_body: const u8[:] = "") -> i64 {
    if tv::active {
        let asked = phone_q.len > 0 && sig::ask(phone_q, phone_body);
        let r = tv::pick(q, options, '\n', false, true, body);
        var label: u8[>..] = [];
        var i = 0;
        each_split(options, '\n') { if i == r { label.append(it); } i++; };
        if asked { sig::close_ask(r >= 0 && r < i - 1); }   // i: number of options, the last one is "no"
        var about: u8[>..] = [];   // the box is gone after the answer, so the transcript keeps a short form of the body
        if body.len > 0 { about.push(' '); oneline(about, body, 100); }
        tv::add(tv::K_INFO, str("  ", q, about, " → ", if r >= 0 { label[..] } else if body.len > 0 { "denied" } else { "cancelled" })); tv::draw();
        return r;
    }
    if headless { w(str(q, " -> denied (headless; pass --yes to allow)\n")); return -1; }
    ::write_stdout(q); ::write_stdout("\n");
    if body.len > 0 { ::write_stdout(body); ::write_stdout("\n"); }
    var i = 0;
    each_split(options, '\n') { i++; ::write_stdout(str("  ", i, ") ", it, "\n")); };
    ::write_stdout("> "); ::flush_stdout();
    var l: u8[>..] = [];
    guard ::read_line(l) else { return -1; }
    let n, ok = parse_int(trim(l));
    guard ok && n >= 1 && n <= i else { return -1; }
    return n - 1;
}
