// Terminal output. OWNER: session-cli lane. Keep signatures stable.
namespace ui;
import std;
import os;
import src.sys;

fn color_out() -> bool { return sys::isatty(1) != 0; }
fn color_err() -> bool { return sys::isatty(2) != 0; }
fn esc(code: const u8[:]) { if color_out() { ::write_stdout(code); } }

let RESET = "\x1b[0m"; let DIM = "\x1b[2m"; let RED = "\x1b[31m"; let CYAN = "\x1b[36m";
let GREEN = "\x1b[32m"; let BOLD = "\x1b[1m"; let ITAL = "\x1b[2;3m";

// One line, at most n bytes, newlines shown as spaces.
fn oneline(out: u8[>..]&, s: const u8[:], n: i64) {
    var k = 0;
    for c in s { guard k < n; out.push(if c == '\n' || c == '\r' || c == '\t' { ' ' } else { c }); k++; }
    if s.len > n { out.append("..."); }
}

// A short summary of a tool's JSON input: the most telling string field, else the raw JSON.
fn summarize(out: u8[>..]&, input_json: const u8[:]) {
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
            if rest[i] == '\\' && i + 1 < rest.len { let c = rest[i + 1]; v.push(if c == 'n' { ' ' } else { c }); i += 2; }
            else { v.push(rest[i]); i++; }
        }
        oneline(out, v, 100);
        return;
    }
    oneline(out, input_json, 100);
}

fn stream_text(s: const u8[:]) { ::write_stdout(s); ::flush_stdout(); }   // assistant text delta
fn stream_thinking(s: const u8[:]) { esc(ITAL); ::write_stdout(s); esc(RESET); ::flush_stdout(); }

fn tool_start(name: const u8[:], input_json: const u8[:]) {
    var l: u8[>..] = [];
    summarize(l, input_json);
    ::write_stdout("\n"); esc(DIM); ::write_stdout(str("> ", name, " ", l)); esc(RESET); ::write_stdout("\n"); ::flush_stdout();
}

fn tool_end(name: const u8[:], output: const u8[:], is_error: bool) {
    // preview: first 3 lines, each truncated
    var prev: u8[>..] = [];
    var lines = 0; var total = 0;
    each_split(output, '\n') { if lines < 3 && it.len > 0 { prev.append("  "); oneline(prev, it, 120); prev.push('\n'); lines++; } total++; };
    if is_error { esc(RED); } else { esc(DIM); }
    ::write_stdout(prev);
    if total > lines + 1 { ::write_stdout(str("  ... (", total, " lines, ", output.len, " bytes)\n")); }
    if is_error && output.len == 0 { ::write_stdout(str("  ", name, " failed\n")); }
    esc(RESET); ::flush_stdout();
}

fn info(s: const u8[:]) { esc(CYAN); ::write_stdout(s); esc(RESET); ::write_stdout("\n"); ::flush_stdout(); }
fn error(s: const u8[:]) {
    if color_err() { ::write_stderr(RED); }
    ::write_stderr(s);
    if color_err() { ::write_stderr(RESET); }
    ::write_stderr("\n");
}
// Ask yes/no on the terminal. Returns true for yes.
fn confirm(q: const u8[:]) -> bool {
    esc(BOLD); ::write_stdout(q); ::write_stdout(" [y/N] "); esc(RESET); ::flush_stdout();
    var l: u8[>..] = []; guard ::read_line(l) else { return false; }
    let t = trim(l);
    return t == "y" || t == "Y" || t == "yes";
}
// Read one user prompt. Returns false at EOF.
fn prompt(out: u8[>..]&) -> bool { ::write_stdout("\n"); esc(GREEN); esc(BOLD); ::write_stdout("> "); esc(RESET); ::flush_stdout(); return ::read_line(out); }

// Cancel hook: the provider calls this between stream polls; the TUI makes it
// return true after Esc / Ctrl+C. Plain mode never cancels.
fn poll_cancel() -> bool { return false; }
