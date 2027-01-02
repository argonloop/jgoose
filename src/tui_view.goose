// TUI state and rendering: transcript, composer box, footer, popups, pickers, key decoding.
// OWNER: tui-window lane. Imported by ui (routing) and tui (event loop); imports neither.
namespace tv;
import std;
import os;
import src.sys;
import src.types;
import src.markdown;
import src.diff;
import src.tui_files;
import src.clipboard;
import src.tui_lanes;
import src.theme;
import src.look;
import src.tui_workspace;
import src.signal;

// Transcript segment kinds.
let K_USER: u8 = 1; let K_TEXT: u8 = 2; let K_THINK: u8 = 3;
let K_RUN:  u8 = 4; let K_OK: u8 = 5; let K_FAIL: u8 = 6; let K_PREV: u8 = 7;
let K_INFO: u8 = 8; let K_ERR: u8 = 9; let K_BANNER: u8 = 10;

// Keys above the byte range.
let KEY_NONE:      i32 = -1; let KEY_EOF: i32 = -2;
let KEY_UP:        i32 = 1000; let KEY_DOWN: i32 = 1001; let KEY_LEFT: i32 = 1002; let KEY_RIGHT: i32 = 1003;
let KEY_HOME:      i32 = 1004; let KEY_END: i32 = 1005; let KEY_DEL: i32 = 1006;
let KEY_PGUP:      i32 = 1007; let KEY_PGDN: i32 = 1008; let KEY_ESC: i32 = 1009; let KEY_ALT_ENTER: i32 = 1010;
let KEY_SHIFT_TAB: i32 = 1011; let KEY_PASTED: i32 = 1012;
let KEY_WHEEL_UP:  i32 = 1013; let KEY_WHEEL_DOWN: i32 = 1014; let KEY_SHIFT_UP: i32 = 1015; let KEY_SHIFT_DOWN: i32 = 1016;
let KEY_MOUSE:     i32 = 1017;   // a click/drag report: see mouse_btn, mouse_x, mouse_y, mouse_up

let RESET = "\x1b[0m";
let PLACEHOLDER = "Ask jgoose anything · / commands · @ files · ! shell · # memory";

var active:      bool = false;
var busy:        bool = false;
var pasting:     bool = false;
var full_clear:  bool = true;
var tr:          u8[>..]; // segments: 0x01, kind, text...
var last_kind:   u8   = 0;
var scroll:      i64  = 0; // visual lines scrolled up from the bottom
var last_total:  i64  = 0; // visual line count at the previous draw (keeps a scrolled view anchored)
var mouse:       bool = true; // wheel scrolling via SGR mouse reports (JGOOSE_MOUSE=0 turns it off)
var inp:         u8[>..]; // composer text
var cur:         i64 = 0; // byte cursor in inp
var hdr:         u8[>..]; // header text of the old bar: the banner replaced it, and only a unit test still sets it
var cmds:        u8[>..]; // "name\tdesc\n" lines for autocomplete
var pop_sel:     i64 = 0;
var last_draw:   f64 = 0.0;
var note:        u8[>..]; // one-shot hint override
var turn_failed: bool = false;   // the last turn ended with an error, not by the user's Esc (set by tui::turn)
var queued:      u8[>..];  // messages sent with Enter during a turn, each followed by 0x00; tui::run sends them afterwards
var vl:          u8[>..];  // rendered visual lines
var vo:          i64[>..]; // start offset of each visual line in vl
var vg:          i64[>..]; // gutter columns of each visual line (the prefix a copy leaves out)

// pastel row backgrounds (set per segment while rendering; empty = terminal default)
var pbg: u8[>..];
var pfg: u8[>..];
var pw:  i64 = 0;         // row width painted rows are padded to

// mouse: last report, and the drag selection in visual-line coordinates
var mouse_btn: i64  = 0;
var mouse_x:   i64  = 0;
var mouse_y:   i64  = 0;
var mouse_up:  bool = false;
var sel_on:    bool = false;
var sel_al:    i64  = 0; var sel_ac: i64 = 0; var sel_bl: i64 = 0; var sel_bc: i64 = 0;
var d_first:   i64  = 0;  // transcript geometry of the last frame
var d_rows:    i64  = 0;

// status shown in the footer / spinner
var mode: u8 = 0;         // jc::MODE_* mirror (0 normal, 1 accept edits, 2 plan)
// The mode that counts right now. Shift+Tab applies at once, cfg.mode only follows when the turn ends.
fn live_mode(cfg: const jc::Config&) -> u8 { return if active { mode } else { cfg.mode }; }
var ctx_tokens: i64 = 0;  // estimated context size
var tok_in:     i64 = 0;  // usage at turn start
var tok_out:    i64 = 0;  // session output tokens at turn start
var live = jc::Usage { 0, 0 };   // usage the running turn updates (spinner + footer read it)
var ctx_win:      i64 = 0; // model context window (pricing), 0 unknown
var turn_t0:      f64 = 0.0;
var stream_bytes: i64 = 0;
var todo:         u8[>..]; // tools::list_todos output, shown as a pinned strip
var files_root:   u8[>..]; // cwd for @file completion
var lanes:        u8[>..]; // subagent lanes for the live dashboard: "state\tdesc\tseconds\tcost_usd\n" per lane (state: run|ok|err|wait)

// bracketed paste
var pastes:  u8[>..];     // collapsed pastes, each followed by 0x00
var npastes: i64 = 0;

// modal picker (ui::choose, /resume, Ctrl+R)
var pk_on:     bool = false;
var pk_title:  u8[>..];
var pk_items:  u8[>..];
var pk_sep:    u8   = '\n';
var pk_filter: bool = false;
var pk_q:      u8[>..];
var pk_sel:    i64 = 0;
var pk_preview = false;   // /ui live preview
var pk_body: u8[>..];     // approvals: the full text to approve, shown wrapped above the options
var pk_off:  i64  = 0;    // first body row shown, when they do not all fit
var pk_text: bool = false;     // single-line prompt (ui::ask_line), not a list
var pk_line: u8[>..];

fn is_cont(c: u8) -> bool { return (c & 0xC0) == 0x80; }
// Display columns (CJK/emoji 2, combining 0), skipping ANSI escapes.
fn cols(s: const u8[:]) -> i64 { return md::vis_width(s); }
fn vcols(s: const u8[:]) -> i64 { return md::vis_width(s); }
// Column width of the character starting at s[i] (0 for continuation bytes).
fn cw_at(s: const u8[:], i: i64) -> i64 {
    if is_cont(s[i]) { return 0; }
    let _n, w = md::char_at(s, i);
    return w;
}

// Append s cut to at most n columns (escapes copied, never split a wide char).
fn trunc(out: u8[>..]&, s: const u8[:], n: i64) {
    var k = 0; var i = 0;
    while i < s.len {
        if s[i] == 27 { let e = md::esc_len(s, i); out.append(s[i..i + e]); i += e; continue; }
        let b, w = md::char_at(s, i);
        guard k + w <= n else { break; }
        k += w; out.append(s[i..min(i + b, s.len)]); i += b;
    }
}

// Like trunc, but a cut text ends in "…" so it cannot be mistaken for the whole one.
fn trunc_dots(out: u8[>..]&, s: const u8[:], n: i64) {
    if cols(s) <= n { out.append(s); return; }
    trunc(out, s, n - 1); out.append("…");
}

// Like trunc_dots for a path: the middle goes, so the start and the last folder stay ("~/dev/…/ledger").
fn trunc_path(out: u8[>..]&, s: const u8[:], n: i64) {
    if cols(s) <= n { out.append(s); return; }
    var last = 0; for i in 0..s.len { if s[i] == '/' { last = i; } }
    let tail = s[last..];
    var head = -1;   // the longest run of whole folders that still fits
    for i in 0..last { if s[i] == '/' && cols(s[..i]) + 2 + cols(tail) <= n { head = i; } }
    if head >= 0 { out.append(s[..head]); out.append("/…"); out.append(tail); return; }
    if 1 + cols(tail) <= n { out.append("…"); out.append(tail); return; }
    trunc_dots(out, tail[(if tail.len > 1 && tail[0] == '/' { 1 } else { 0 })..], n);
}

// NO_COLOR (https://no-color.org): set and not empty means no colours. Bold, dim and reverse stay.
var no_color: bool = false;
fn strip_color(s: const u8[:], out: u8[>..]&) {
    var i = 0;
    while i < s.len {
        if s[i] != 27 { out.push(s[i]); i++; continue; }
        let e = max(md::esc_len(s, i), 1);
        let q = s[i..i + e];
        i += e;
        if q.len < 4 || q[1] != '[' || q[q.len - 1] != 'm' { out.append(q); continue; }
        var keep: u8[>..] = []; var skip = 0; var ext = false;
        each_split(q[2..q.len - 1], ';') {
            var n = 0;
            for c in it { if c >= '0' && c <= '9' { n = n * 10 + (c - '0') as i64; } }
            if ext { ext = false; skip = if n == 2 { 3 } else { 1 }; }   // 38;2;r;g;b or 38;5;n
            else if skip > 0 { skip--; }
            else if n == 38 || n == 48 { ext = true; }
            else if n < 30 || (n > 49 && n < 90) || n > 107 {
                if keep.len > 0 { keep.push(';'); }
                keep.append(it);
            }
        };
        if keep.len > 0 { out.append(str("\x1b[", keep, "m")); }
    }
}
fn put_frame(frame: const u8[:]) {
    if !no_color {
        if look::workspace == 0 { sys::term_write(frame); return; }
        var b: u8[>..] = []; on_surface(frame, b);
        sys::term_write(b); return;
    }
    var plain: u8[>..] = []; strip_color(frame, plain);
    sys::term_write(plain);
}

// Copies untrusted text with terminal controls neutralized: ESC and other C0 bytes dropped
// (keeps \n, \t, and 0x1f as the tool-row separator), DEL and C1 codepoints U+0080-U+009F
// dropped, stray/invalid UTF-8 bytes replaced by U+FFFD so 8-bit C1 bytes never reach the tty.
fn sanitize(s: const u8[:], out: u8[>..]&) {
    var i = 0;
    while i < s.len {
        let c = s[i];
        if c < 0x80 {
            if c == '\t' { out.append("    "); }
            else if c == '\n' || c == 0x1f || (c >= 32 && c != 127) { out.push(c); }
            i++; continue;
        }
        var n = 0;
        if (c & 0xE0) == 0xC0 && c >= 0xC2 { n = 2; } else if (c & 0xF0) == 0xE0 { n = 3; } else if (c & 0xF8) == 0xF0 && c <= 0xF4 { n = 4; }
        var ok = n > 0 && i + n <= s.len;
        if ok { for k in 1..n { if !is_cont(s[i + k]) { ok = false; } } }
        if !ok { out.append("\xEF\xBF\xBD"); i++; continue; }
        if c == 0xC2 && s[i + 1] < 0xA0 { i += 2; continue; }   // C1 control
        out.append(s[i..i + n]); i += n;
    }
}
fn spaces(out: u8[>..]&, n: i64) { var k = n; while k > 0 { out.push(' '); k--; } }
fn rep(out: u8[>..]&, s: const u8[:], n: i64) { var k = n; while k > 0 { out.append(s); k--; } }

fn set_header(s: const u8[:]) { hdr.clear(); hdr.append(s); }
fn set_cmds(s: const u8[:]) { cmds.clear(); cmds.append(s); }

// Markdown and syntax colours are indexed shades picked for a dark background. This is the shade that takes the place of
// one of them on the light background, or -1 when it stays.
fn light_shade(c: i64) -> i64 {
    return if c == 176 || c == 213 { 90 }          // keywords, first heading
           else if c == 114 { 22 }                 // strings, done boxes
           else if c == 215 || c == 222 { 94 }     // numbers, third heading
           else if c == 180 { 58 }                 // types
           else if c == 75 || c == 117 { 25 }      // functions, links, second heading, list marks
           else if c == 216 { 88 }                 // inline code
           else if c == 244 || c == 250 { 240 }    // comments, quotes
           else { -1 };
}
// Appends an escape of the frame, with its indexed text colour replaced for the light background.
fn shaded(q: const u8[:], out: u8[>..]&) {
    let k = find(q, "38;5;");
    if theme::light && k >= 0 {
        let c, ok = parse_int(q[k + 5..q.len - 1]);
        let s = if ok { light_shade(c) } else { -1 };
        if s >= 0 { out.append(q[..k + 5]); out.append(str(s, "m")); return; }
    }
    out.append(q);
}

// The workspaces bring their own text colour. The light set also paints the background; the dark set keeps the terminal's
// own, so a light terminal needs the light set: enter() asks for the background, terminal_reply() picks the set.
// Every escape that would go back to the terminal's default colours goes back to the theme's instead; erased cells
// take the background as well.
fn on_surface(frame: const u8[:], out: u8[>..]&) {
    var base: u8[>..] = []; surface(base); ink(base);
    out.append(base);
    // Terminals draw "dim" differently, some too faint to read, so dim text takes the secondary colour.
    var i = 0; var dim = false;
    while i < frame.len {
        if frame[i] != 27 { out.push(frame[i]); i++; continue; }
        let e = md::esc_len(frame, i);
        let q = frame[i..i + e];
        if starts_with(q, "\x1b[0") || q == "\x1b[m" { dim = false; }
        if q == "\x1b[2m" { muted(out); dim = true; }
        else if q == "\x1b[0;2m" { out.append("\x1b[0m"); out.append(base); muted(out); dim = true; }
        else if q == "\x1b[22m" { out.append(q); if dim { ink(out); dim = false; } }
        else if q == "\x1b[0m" || q == "\x1b[m" { out.append("\x1b[0m"); out.append(base); }
        else if starts_with(q, "\x1b[0;") {
            out.append("\x1b[0m"); out.append(base);
            var rest: u8[>..] = []; rest.append("\x1b["); rest.append(q[4..]);
            if !soft(rest, out) { shaded(rest, out); }
        }
        else if q == "\x1b[39m" { ink(out); }
        else if q == "\x1b[49m" { surface(out); }
        else if soft(q, out) {}   // raw ANSI colours become the status colours
        else if q == "\x1b[1;33m" { out.append("\x1b[1m"); amber(out); }
        // code block; in 256-colour dark mode the composer has this same shade, so it stays
        else if (theme::light || theme::truecolor) && q == "\x1b[48;5;235m" { theme::token(theme::RAISED, out, true); }
        else {
            shaded(q, out);
            if q == "\x1b[39;23m" || q == "\x1b[24;39m" { ink(out); }   // end of a highlighted token or a link
        }
        i += e;
    }
    out.append("\x1b[0m");
}

// ---------- transcript ----------

fn clean_push(c: u8) { if c != 1 { tr.push(c); } }
var replaying: bool = false;   // the transcript is being rebuilt from a saved session (resume, rewind)
var run_t0:    f64[>..]; // start times of the tool rows still running, oldest first

// Smooth streaming: tr always holds the whole text, but the last `hold` bytes of a streamed answer or thinking are not
// shown yet. Every frame shows some more of them. A new row, a question and the end of the turn show everything.
var hold:     i64 = 0;
var reveal_t: f64 = 0.0;      // when the last bytes were revealed
let REVEAL_LAG: f64 = 0.25;   // roughly how many seconds the screen is behind the model
let REVEAL_MIN: f64 = 90.0;   // bytes per second when little is waiting
fn reveal_step(waiting: i64, dt: f64) -> i64 {
    let share = (waiting * dt / REVEAL_LAG) as i64;
    let least = (dt * REVEAL_MIN) as i64;
    return max(max(share, least), 1);
}
fn reveal() {
    guard hold > 0 else { return; }
    if !busy || pk_on { hold = 0; return; }
    let now = ::clock();
    let dt = min(now - reveal_t, 0.1);   // a late frame must not become a jump
    reveal_t = now;
    hold = max(hold - reveal_step(hold, dt), 0);
    while hold > 0 && is_cont(tr[tr.len - hold]) { hold--; }   // never stop inside a character
}

fn add(kind: u8, text: const u8[:]) {
    hold = 0;
    if kind == K_RUN && !replaying { run_t0.push(::clock()); }
    tr.push(1); tr.push(kind); last_kind = kind;
    for c in text { clean_push(c); }
}
// Like add, but keeps ANSI escapes (trusted text such as the banner).
fn add_raw(kind: u8, text: const u8[:]) {
    hold = 0;
    tr.push(1); tr.push(kind); last_kind = kind;
    for c in text { if c != 1 { tr.push(c); } }
}
// The notice that a request is tried again, on one row. The next attempt replaces it instead of adding a row.
fn retry_line(text: const u8[:]) {
    var at = -1; for i in 0..tr.len { if tr[i] == 1 { at = i; } }
    if at >= 0 && at + 2 <= tr.len && tr[at + 1] == K_INFO && starts_with(tr[at + 2..], "⟳ ") { tr.resize(at); lc_dirty = true; }
    var one: u8[>..] = []; for c in text { one.push(if c == '\n' { ' ' } else { c }); }
    var cut: u8[>..] = []; trunc_dots(cut, one, max(look::text_width(max(sys::term_size() % 65536, 30)) - 6, 20));
    add(K_INFO, cut);
}
fn append(kind: u8, text: const u8[:]) {
    if last_kind != kind { tr.push(1); tr.push(kind); last_kind = kind; hold = 0; }
    if busy { stream_bytes += text.len; }
    let was = tr.len;
    for c in text { clean_push(c); }
    if busy && !replaying && tr.len > was {
        if hold == 0 { reveal_t = ::clock(); }
        hold += tr.len - was;
    }
}
fn clear_transcript() { turn_failed = false; hold = 0; desk::clear(); toggled.clear(); tr.clear(); run_t0.clear(); last_kind = 0; scroll = 0; full_clear = true; lc_dirty = true; }

// "0.4s", "12s", "2m 5s"
fn fmt_dur(out: u8[>..]&, d: f64) {
    if d < 10.0 { format_flt(out, max(d, 0.0), 1); out.append("s"); }
    else if d < 60.0 { out.append(str(d as i64, "s")); }
    else { let n = d as i64; out.append(str(n / 60, "m ", n % 60, "s")); }
}
// Marks the oldest still-running tool row as finished, and adds how long it took as a third field.
// Edits also get a fourth field, their added and removed lines ("25 0").
fn finish_tool(ok: bool, plus: i64 = 0, minus: i64 = 0) {
    var i = 0;
    while i + 1 < tr.len {
        if tr[i] == 1 && tr[i + 1] == K_RUN {
            tr[i + 1] = if ok { K_OK } else { K_FAIL };
            var more: u8[>..] = [];
            if run_t0.len > 0 && !replaying {
                more.push(0x1f); fmt_dur(more, ::clock() - run_t0[0]);
                var rest: f64[>..] = [];
                for k in 1..run_t0.len { rest.push(run_t0[k]); }
                run_t0.clear(); for x in rest { run_t0.push(x); }
            }
            if plus + minus > 0 {
                if more.len == 0 { more.push(0x1f); }   // a replayed row has no duration
                more.push(0x1f); more.append(str(plus, " ", minus));
            }
            if more.len > 0 {
                var j = i + 2;
                while j < tr.len && tr[j] != 1 { j++; }
                var t: u8[>..] = []; t.append(tr[0..j]); t.append(more); t.append(tr[j..]);
                tr.clear(); tr.append(t);
            }
            lc_dirty = true; return;
        }
        i++;
    }
}

fn is_tool(k: u8) -> bool { return k == K_RUN || k == K_OK || k == K_FAIL || k == K_PREV; }

fn emit(prefix: const u8[:], style: const u8[:], body: const u8[:]) {
    vo.push(vl.len); vg.push(cols(prefix));
    if pbg.len == 0 { vl.append(prefix); vl.append(style); vl.append(body); vl.append(RESET); return; }
    var line: u8[>..] = []; line.append(prefix); line.append(style); line.append(body);
    paint(line, vl);
}

// Soft cards: each kind of row gets a dark, slightly tinted background with pastel text
// (blue for you, orange for tools, red for errors). 24-bit colour when the terminal says it has
// it (COLORTERM), else the nearest 256-colour shades.
var truecolor: bool = false;
fn tc(out: u8[>..]&, fg: bool, r: i64, g: i64, b: i64, c256: i64) {
    if truecolor { out.append(str(if fg { "\x1b[38;2;" } else { "\x1b[48;2;" }, r, ";", g, ";", b, "m")); }
    else { out.append(str(if fg { "\x1b[38;5;" } else { "\x1b[48;5;" }, c256, "m")); }
}
// The background token of a row type, -1 for rows without one (the banner).
fn row_token(kind: u8) -> i64 {
    if kind == K_USER { return theme::ROW_USER; }
    if kind == K_TEXT { return theme::REPLY; }
    if kind == K_THINK { return theme::ROW_THINK; }
    if kind == K_PREV { return theme::ROW_OUTPUT; }
    if is_tool(kind) { return theme::ROW_TOOL; }
    if kind == K_INFO { return theme::ROW_INFO; }
    if kind == K_ERR { return theme::ROW_ERROR; }
    return -1;
}
fn set_paint(kind: u8) {
    pbg.clear(); pfg.clear();
    let row = row_token(kind);
    guard row >= 0 else { return; }
    theme::token(row, pbg, true);
    if kind == K_TEXT { theme::token(theme::REPLY_TEXT, pfg); return; }
    if look::style() != look::CLASSIC || theme::light {   // the pastel text of classic is made for dark rows
        if kind == K_PREV || kind == K_THINK { muted(pfg); } else { ink(pfg); }
        return;
    }
    if kind == K_USER { tc(pfg, true, 170, 200, 255, 153); }          // pastel blue
    else if kind == K_THINK { tc(pfg, true, 150, 160, 185, 146); }    // misty blue
    else if is_tool(kind) { tc(pfg, true, 255, 200, 155, 223); }      // pastel orange
    else if kind == K_INFO { tc(pfg, true, 235, 210, 175, 187); }     // sand
    else { tc(pfg, true, 255, 160, 160, 217); }                       // pastel red
}
// Soft replacements for the bright ANSI colours inside painted rows.
fn soft(q: const u8[:], out: u8[>..]&) -> bool {
    if q == "\x1b[32m" { green(out); return true; }   // green
    if q == "\x1b[31m" { red(out); return true; }   // red
    if q == "\x1b[33m" { amber(out); return true; }   // yellow
    if q == "\x1b[36m" { blue(out); return true; }   // cyan
    return false;
}
// Copies line onto the current card background, padded to pw columns. Resets re-apply the
// background and text colour, and bright terminal colours are swapped for soft ones.
fn paint(line: const u8[:], out: u8[>..]&) {
    var on: u8[>..] = []; on.append(pbg); on.append(pfg);
    out.append(on);
    var i = 0;
    while i < line.len {
        if line[i] != 27 { out.push(line[i]); i++; continue; }
        let e = md::esc_len(line, i);
        let q = line[i..i + e];
        if q == "\x1b[0m" || q == "\x1b[m" { out.append("\x1b[0m"); out.append(on); }
        else if starts_with(q, "\x1b[0;") { out.append("\x1b[0m"); out.append(on); out.append("\x1b["); out.append(q[4..]); }
        else if soft(q, out) {}
        else if q == "\x1b[37m" || q == "\x1b[39m" { out.append(pfg); }
        else if q == "\x1b[39;23m" { out.append("\x1b[23m"); out.append(pfg); }   // end of a highlighted token
        else if q == "\x1b[24;39m" { out.append("\x1b[24m"); out.append(pfg); }   // end of a link
        else if q == "\x1b[49m" { out.append(pbg); }
        else { out.append(q); }
        i += e;
    }
    spaces(out, pw - cols(line));
    out.append(RESET);
}

// Word-wraps one logical line into visual lines of `width` columns after a 2-column prefix.
// Word-wrap spans [a, b) of ln for rows of `avail` columns.
fn wrap_spans(ln: const u8[:], avail: i64, a: i64[>..]&, b: i64[>..]&) {
    var pos = 0;
    while pos < ln.len {
        var i = pos; var c = 0; var sp = -1;
        while i < ln.len {
            if !is_cont(ln[i]) { let w = cw_at(ln, i); guard c + w <= avail else { break; } c += w; }
            if ln[i] == ' ' { sp = i; }
            i++;
        }
        var end = i; var next = i;
        if i < ln.len && sp > pos { end = sp; next = sp + 1; }
        if end == pos && next == pos { end = min(pos + 1, ln.len); next = end; }
        a.push(pos); b.push(end);
        pos = next;
    }
}
fn wrap_line(ln: const u8[:], width: i64, p1: const u8[:], p2: const u8[:], style: const u8[:], first: bool, _shaded: bool) {
    if ln.len == 0 { emit(if first { p1 } else { p2 }, style, ""); return; }
    var a: i64[>..] = []; var b: i64[>..] = [];
    wrap_spans(ln, max(width - 3, 10), a, b);
    for k in 0..a.len { emit(if first && k == 0 { p1 } else { p2 }, style, ln[a[k]..b[k]]); }
}

var model_label: u8[>..];   // live "provider · model", substituted for the banner's \x02 placeholder
var bn_cwd:      u8[>..];   // the short folder and the session id, for the one-line banners of /ui
var bn_session:  u8[>..];
// The model in use, without the provider and vendor prefixes.
fn short_model() -> const u8[:] {
    var m = model_label[..];
    let ms = rfind(m, " · "); if ms >= 0 { m = m[ms + 4..]; }
    let sl = rfind(m, "/"); if sl >= 0 { m = m[sl + 1..]; }
    return m;
}
// The workspaces have one accent each; the older layouts take theirs from the chosen palette.
fn accent(out: u8[>..]&) { if look::workspace != 0 { mint(out); } else { theme::paint(theme::SPINNER, out); } }
fn render_banner(text: const u8[:], width: i64) {
    let st = look::style();
    if st != look::CLASSIC {
        let sess = if bn_session.len > 4 { bn_session[bn_session.len - 4..] } else { bn_session[..] };
        var l: u8[>..] = [];
        if st == look::CARDS {
            let bw = max(width, 20);
            var top: u8[>..] = []; accent(top); top.append("╭─ "); top.append(RESET); top.append(str("\x1b[1mjgoose ", jc::VERSION, RESET, " "));
            accent(top); rep(top, "─", bw - 12 - jc::VERSION.len); top.append("╮"); top.append(RESET);
            var tt:  u8[>..] = []; trunc(tt, top, bw); emit("", "", tt);
            var mid: u8[>..] = []; mid.append(str(short_model(), "\x1b[2m · \x1b[0m", bn_cwd, "\x1b[2m · session ", sess, RESET));
            var mt:  u8[>..] = []; trunc(mt, mid, bw - 4);
            var row: u8[>..] = []; accent(row); row.append("│"); row.append(RESET); row.append(" "); row.append(mt); spaces(row, bw - 4 - vcols(mt));
            row.append(" "); accent(row); row.append("│"); row.append(RESET); emit("", "", row);
            var bot: u8[>..] = []; accent(bot); bot.append("╰"); rep(bot, "─", bw - 2); bot.append("╯"); bot.append(RESET);
            emit("", "", bot);
            return;
        }
        if st == look::FOCUS { l.append(str("    \x1b[2mjgoose ", jc::VERSION, " · ", short_model(), RESET)); }
        else {
            l.append(if st == look::AIRY || look::workspace == look::MINIMAL { "  " } else { "" }); accent(l); l.append("jgoose "); l.append(RESET);
            l.append(str("\x1b[1m", jc::VERSION, RESET));
            let dot = if st == look::AIRY { "\x1b[2m  ·  \x1b[0m" } else { "\x1b[2m · \x1b[0m" };
            l.append(str(dot, short_model()));
            if look::workspace == 0 { l.append(str(dot, bn_cwd)); }   // the header of a workspace already names the folder
            if st == look::AIRY { l.append(str(dot, "\x1b[2msession ", sess, RESET)); }
        }
        var lt: u8[>..] = []; trunc(lt, l, width - 1); emit("", "", lt);
        return;
    }
    let bw = min(width - 2, 72);
    var top: u8[>..] = []; top.append("\x1b[38;5;214m╭"); rep(top, "─", bw - 2); top.append("╮");
    emit(" ", "", top);
    each_split(text, '\n') {
        var line: u8[>..] = [];
        var full: u8[>..] = [];
        for c in it { if c == 2 { full.append(model_label); } else { full.push(c); } }
        var line: u8[>..] = []; trunc(line, full, bw - 3);   // a long folder must not push the right edge out
        var b:    u8[>..] = []; b.append("\x1b[38;5;214m│\x1b[0m "); b.append(line); b.append(RESET);
        spaces(b, bw - 3 - vcols(line)); b.append("\x1b[38;5;214m│");
        emit(" ", "", b);
    };
    var bot: u8[>..] = []; bot.append("\x1b[38;5;214m╰"); rep(bot, "─", bw - 2); bot.append("╯");
    emit(" ", "", bot);
}

// Reasoning is shown as a short summary in the flow: at most THINK_SENTENCES sentences, the
// latest ones while it streams, the first ones once the model has moved on.
let THINK_SENTENCES: i64 = 3;
fn sentence_ends(text: const u8[:], ends: i64[>..]&) {
    var i = 0;
    while i < text.len {
        let c = text[i];
        let at_end = i + 1 >= text.len;
        if c == '\n' && !at_end && text[i + 1] == '\n' { ends.push(i); i += 2; continue; }
        if (c == '.' || c == '!' || c == '?') && (at_end || text[i + 1] == ' ' || text[i + 1] == '\n') { ends.push(i + 1); }
        i++;
    }
    if ends.len == 0 || ends[ends.len - 1] < text.len { ends.push(text.len); }
}
fn think_summary(text: const u8[:], live: bool, out: u8[>..]&) {
    var ends: i64[>..] = [];
    sentence_ends(text, ends);
    let cut = !look::think_full && ends.len > THINK_SENTENCES;
    var a: i64 = 0; var b: i64 = text.len;
    if cut && live { a = ends[ends.len - THINK_SENTENCES - 1]; out.append("… "); }
    else if cut { b = ends[THINK_SENTENCES - 1]; }
    var sp = false;   // whitespace runs (line breaks, paragraph gaps) become one space
    for c in trim(text[a..b]) {
        if c == '\n' || c == ' ' || c == '\r' { if !sp { out.push(' '); } sp = true; } else { out.push(c); sp = false; }
    }
    if cut && !live { out.append(" …"); }
}

// Reasoning text: italic grey, as in jcode (rgb 100,100,100; 256-colour 241).
fn think_style(out: u8[>..]&) { out.append("\x1b[3m"); if look::workspace != 0 { muted(out); return; } tc(out, true, 100, 100, 100, 241); }
// Rows a streaming reasoning summary always takes, so the transcript above it does not jump.
let THINK_ROWS: i64 = 3;
fn render_seg(kind: u8, text: const u8[:], width: i64, live: bool, prev: u8 = 0, next: u8 = 0) {
    pw = width;
    let st = look::style();
    set_paint(kind);   // every row type has its own background, in every layout
    if st == look::CLASSIC { render_body(kind, text, width, live); }
    else {
        md::card = look::workspace != 0 && kind == K_TEXT;
        md::code_mode = if md::card { 2 } else if st == look::CARDS { 1 } else if st == look::COMPACT { 3 } else { 2 };
        md::head_rule = !md::card && (st == look::AIRY || st == look::FOCUS);
        render_styled(kind, text, width, live, prev, next);
        md::code_mode = 0; md::head_rule = false; md::card = false;
    }
    pbg.clear(); pfg.clear();
}

// Word-wraps one logical line after prefixes p1 (first row) and p2 (the rest).
fn wrap_with(ln: const u8[:], width: i64, p1: const u8[:], p2: const u8[:], style: const u8[:], first: bool) {
    if ln.len == 0 { emit(if first { p1 } else { p2 }, style, ""); return; }
    var a: i64[>..] = []; var b: i64[>..] = [];
    wrap_spans(ln, max(width - max(cols(p1), cols(p2)) - 1, 10), a, b);
    for k in 0..a.len { emit(if first && k == 0 { p1 } else { p2 }, style, ln[a[k]..b[k]]); }
}
fn cap_name(out: u8[>..]&, name: const u8[:]) {
    guard name.len > 0 else { return; }
    let c = name[0];
    out.push(if c >= 'a' && c <= 'z' { c - 32 } else { c });
    out.append(name[1..]);
}
// One line of tool output summed up: the first line, then how many more or the size of a diff.
fn preview_summary(text: const u8[:], out: u8[>..]&) {
    var n = 0; var plus = 0; var minus = 0; var diff = false;
    var firstl: u8[>..] = [];
    each_split(text, '\n') {
        if it.len > 0 {
            if firstl.len == 0 { firstl.append(it); }
            n++;
            if starts_with(it, "@@ ") { diff = true; }
            else if starts_with(it, "+") && !starts_with(it, "+++") { plus++; }
            else if starts_with(it, "-") && !starts_with(it, "---") { minus++; }
        }
    };
    out.append(firstl);
    if diff { out.append(str(" · +", plus, " -", minus)); }
    else if n > 1 { out.append(str(" · +", n - 1, " more line", if n == 2 { "" } else { "s" })); }
}
// The /ui layouts other than classic (see src/look.goose).
fn render_styled(kind: u8, text: const u8[:], width: i64, live: bool, prev: u8, next: u8) {
    let st = look::style();
    let ind = look::indent();
    var lead: u8[>..] = []; spaces(lead, ind);
    let tw = look::text_width(width);
    if kind == K_BANNER { if look::workspace != look::QUIET { render_banner(text, width); } return; }
    if kind == K_THINK {
        var s: u8[>..]  = []; think_summary(text, live, s);
        var a: i64[>..] = []; var b: i64[>..] = [];
        wrap_spans(s, max(tw - ind - 3, 10), a, b);
        let k0 = if live && !look::think_full { max(a.len - THINK_ROWS, 0) } else { 0 };
        var p1: u8[>..] = []; p1.append(lead); p1.append("\x1b[2m✻\x1b[0m ");
        var p2: u8[>..] = []; p2.append(lead); p2.append("  ");
        var n = 0;
        var ts: u8[>..] = []; think_style(ts);
        for k in k0..a.len { emit(if n == 0 { p1[..] } else { p2[..] }, ts, s[a[k]..b[k]]); n++; }
        if n == 0 { emit(p1, "", ""); n++; }
        if live { while n < THINK_ROWS { emit("", "", ""); n++; } }
        return;
    }
    if kind == K_USER {
        var p1: u8[>..] = []; var p2: u8[>..] = [];
        if look::workspace == look::QUIET {
            mint(p1); p1.append("▏ ❯ "); ink(p1); mint(p2); p2.append("▏   "); ink(p2);
        }
        else if st == look::AIRY { p1.append(lead); accent(p1); p1.append("┃"); p1.append(RESET); p1.append(" "); p2.append(p1); }
        else if st == look::COMPACT { if look::workspace == look::MINIMAL { p1.append(lead); p2.append(lead); } accent(p1); p1.append(if look::workspace == look::MINIMAL { "❯" } else { "›" }); p1.append(RESET); p1.append(" "); p2.append("  "); }
        else if st == look::CARDS { p1.append(" "); accent(p1); p1.append("you"); p1.append(RESET); p1.append("   "); spaces(p2, 7); }
        else { p1.append(lead); p2.append(lead); }
        var first = true;
        each_split(text, '\n') { wrap_with(it, tw, p1, p2, "\x1b[1m", first); first = false; };
        if first { emit(p1, "", ""); }
        return;
    }
    if kind == K_RUN || kind == K_OK || kind == K_FAIL {
        let name, rest, _f = split_once(text, 0x1f);
        let summ, times, _g = split_once(rest, 0x1f);
        let dur, counts, _h = split_once(times, 0x1f);
        var file_delta: u8[>..] = [];
        if counts.len > 0 {
            let plus, minus, _i = split_once(counts, ' ');
            green(file_delta); file_delta.append(str("+", plus)); red(file_delta); file_delta.append(str(" −", minus));
        }
        let mc = if kind == K_OK { "\x1b[32m" } else if kind == K_FAIL { "\x1b[31m" } else { "\x1b[33m" };
        var left:  u8[>..] = [];
        var right: u8[>..] = [];
        var tail:  u8[>..] = [];   // a duration that follows the summary (compact, focus): kept when the summary is cut
        if look::workspace == look::SWARM && file_delta.len > 0 { right.append(file_delta); right.append(RESET); }
        else if dur.len > 0 { right.append("\x1b[2m"); right.append(dur); right.append(RESET); }
        if look::workspace == look::QUIET {
            left.append(lead);
            if kind == K_OK { green(left); left.append("✓ "); }
            else if kind == K_FAIL { red(left); left.append("✗ "); }
            else { mint(left); left.append("○ "); }
            ink(left);
            cap_name(left, name); left.append("  ");
            if name == "edit" || name == "write" || name == "multiedit" { blue(left); }
            left.append(summ);
            right.clear(); muted(right);
            if file_delta.len > 0 { right.append(file_delta); muted(right); } else { right.append(dur); }
            if next == K_PREV && kind == K_OK { right.append(if detail_open { "  ▼" } else { "  ▶" }); }
            right.push(' ');
        } else if st == look::AIRY {
            left.append(lead); left.append(mc); left.append(if kind == K_RUN { "○" } else if look::workspace == 0 { "●" } else if kind == K_OK { "✓" } else { "✗" }); left.append(RESET); left.append(" ");
            left.append("\x1b[1m"); cap_name(left, name); left.append(RESET); left.append("  "); left.append(summ);
        } else if st == look::COMPACT {
            left.append(lead); left.append(mc); left.append(if kind == K_OK { "✓" } else if kind == K_FAIL { "✗" } else { "○" }); left.append(RESET);
            left.append(" "); left.append(name); left.append(" \x1b[2m"); left.append(summ); left.append(RESET);
            right.clear();
            if look::workspace == look::MINIMAL && file_delta.len > 0 { tail.append("  "); tail.append(file_delta); tail.append(RESET); }
            else if dur.len > 0 { tail.append(str("\x1b[2m · ", dur, RESET)); }
        } else if st == look::CARDS {
            let bc = if kind == K_OK { "\x1b[2m" } else { mc };
            left.append(lead); left.append(bc); left.append(if next == K_PREV { "╭─" } else { "──" }); left.append(RESET);
            left.append(" \x1b[1m"); left.append(name); left.append(RESET); left.append("\x1b[2m · \x1b[0m"); left.append(summ); left.append(" ");
            var room = width - 2 - vcols(right) - 1;
            var lt:   u8[>..] = []; trunc(lt, left, room - 2);
            var line: u8[>..] = []; line.append(lt); line.append(bc); rep(line, "─", max(room - vcols(lt), 0)); line.append(RESET);
            if right.len > 0 { line.append(" "); line.append(right); }
            emit("", "", line);
            return;
        } else {
            left.append(lead); left.append(if kind == K_FAIL { "\x1b[31m" } else { "\x1b[2m" }); left.append(name); left.append(" ");
            left.append(summ); left.append(RESET);
            if dur.len > 0 { tail.append(str("\x1b[2m  ", dur, RESET)); right.clear(); }
        }
        let room = tw - 1 - (if right.len > 0 { vcols(right) + 2 } else { 0 }) - vcols(tail);
        var lt: u8[>..] = []; trunc(lt, left, room); lt.append(RESET); lt.append(tail);
        if right.len > 0 { spaces(lt, room - vcols(lt) + 2); lt.append(right); }
        emit("", "", lt);
        return;
    }
    if kind == K_PREV {
        if (st == look::FOCUS && prev != K_FAIL) || (prev == K_OK && look::workspace != 0 && !(if look::workspace == look::QUIET { detail_open } else { desk::expanded })) { return; }
        if st == look::COMPACT && look::workspace == 0 {
            var sm: u8[>..] = []; preview_summary(text, sm);
            var p:  u8[>..] = []; p.append(lead); p.append("  ");
            var lt: u8[>..] = []; trunc(lt, sm, max(tw - cols(p) - 1, 10));
            emit(p, if prev == K_FAIL { "\x1b[31m" } else { "\x1b[2m" }, lt);
            return;
        }
        var o: u8[>..] = [];
        diff::numbered(text, max(tw - ind - 6, 10), o);
        var p: u8[>..] = [];
        let bc = if prev == K_FAIL { "\x1b[31m" } else if prev == K_RUN { "\x1b[33m" } else { "\x1b[2m" };
        if look::workspace == look::QUIET { p.append("  │ "); }
        else if st == look::CARDS { p.append(lead); p.append(bc); p.append("│"); p.append(RESET); p.append(" "); }
        else { p.append(lead); p.append("  "); }
        each_split(trim_end(o), '\n') { emit(p, if it.len > 0 && it[0] == 27 { "" } else { "\x1b[2m" }, it); };
        if st == look::CARDS { var e: u8[>..] = []; e.append(lead); e.append(bc); e.append("╰─"); e.append(RESET); emit("", "", e); }
        return;
    }
    if kind == K_TEXT {
        var o: u8[>..] = [];
        let lw = if st == look::CARDS { 7 } else { ind };
        md::render(text, max(tw - lw - (if md::card { ind } else { 1 }), 10), o);
        var p1: u8[>..] = []; var p2: u8[>..] = [];
        if st == look::CARDS { p1.append(" "); accent(p1); p1.append("goose"); p1.append(RESET); p1.append(" "); spaces(p2, 7); }
        else { p1.append(lead); p2.append(lead); }
        var first = true;
        if md::card { emit(lead, "", ""); }   // the card has an empty row above and below the text
        each_split(trim_end(o), '\n') { emit(if first { p1[..] } else { p2[..] }, "", it); first = false; };
        if md::card { emit(lead, "", ""); }
        return;
    }
    var p1: u8[>..] = []; p1.append(lead); if st == look::CARDS { p1.append("  "); }
    var p2: u8[>..] = []; p2.append(p1);
    var style = "";
    if kind == K_INFO { style = "\x1b[36m"; }
    else if kind == K_ERR { p1.append("\x1b[31m!\x1b[0m "); p2.append("  "); style = "\x1b[31m"; }
    var first = true;
    each_split(text, '\n') { wrap_with(it, tw, p1, p2, style, first); first = false; };
}
fn render_body(kind: u8, text: const u8[:], width: i64, live: bool) {
    if kind == K_BANNER { render_banner(text, width); return; }
    if kind == K_THINK {
        var s: u8[>..]  = []; think_summary(text, live, s);
        var a: i64[>..] = []; var b: i64[>..] = [];
        wrap_spans(s, max(width - 3, 10), a, b);
        let k0 = if live && !look::think_full { max(a.len - THINK_ROWS, 0) } else { 0 };
        var n = 0;
        var ts: u8[>..] = []; think_style(ts);
        for k in k0..a.len { emit(if n == 0 { "\x1b[2m✻\x1b[0m " } else { "  " }, ts, s[a[k]..b[k]]); n++; }
        if n == 0 { emit("\x1b[2m✻\x1b[0m ", "", ""); n++; }
        if live { while n < THINK_ROWS { emit("  ", "", ""); n++; } }
        return;
    }
    if kind == K_RUN || kind == K_OK || kind == K_FAIL {
        let mark = if kind == K_OK { "\x1b[32m●\x1b[0m " } else if kind == K_FAIL { "\x1b[31m●\x1b[0m " } else { "\x1b[33m○\x1b[0m " };
        let name, summ_d, _f = split_once(text, 0x1f);
        let summ, _d, _g = split_once(summ_d, 0x1f);
        var b: u8[>..] = [];
        b.append("\x1b[1m"); trunc(b, name, width - 4); b.append("\x1b[0;2m(");
        trunc(b, summ, max(width - 8 - cols(name), 0)); b.append(")");
        emit(mark, "", b);
        return;
    }
    if kind == K_PREV {
        var o: u8[>..] = [];
        diff::colorize(text, max(width - 6, 10), o);
        var first = true;
        each_split(trim_end(o), '\n') { emit(if first { "\x1b[2m  ⎿ \x1b[0m" } else { "    " }, "", it); first = false; };
        return;
    }
    if kind == K_TEXT {
        var o: u8[>..] = [];
        md::render(text, max(width - 4, 10), o);
        var first = true;
        each_split(trim_end(o), '\n') { emit(if first { "\x1b[37m●\x1b[0m " } else { "  " }, "", it); first = false; };
        return;
    }
    var p1 = "  "; var style = "";
    if kind == K_USER { p1 = "\x1b[2m❯\x1b[0m "; }
    else if kind == K_INFO { style = "\x1b[36m"; }
    else if kind == K_ERR { p1 = "\x1b[31m!\x1b[0m "; style = "\x1b[31m"; }
    var first = true;
    each_split(text, '\n') { wrap_line(it, width, p1, "  ", style, first, false); first = false; };
}

// Render cache: every segment before the last one is final, so its visual lines are kept.
// Only the last (possibly streaming) segment is re-rendered; width/label changes, clears and
// finish_tool force a full relayout. Nothing changed means no work at all.
var lc_dirty: bool = true;
var lc_w:     i64  = -1;
var lc_trlen: i64  = -1;
var lc_at:    i64  = 0;    // tr offset of the last segment
var lc_vl:    i64  = 0;    // vl/vo sizes before the last segment
var lc_vo:    i64  = 0;
var lc_prev:  u8   = 0;    // prev kind before the last segment
var lc_label: u8[>..];
var lc_style: i64 = -1;
var lc_color: i64 = -1;
// Blank rows before a block.
fn gap(prev: u8, kind: u8) -> i64 {
    if prev == 0 { return 0; }
    if look::workspace != 0 && kind == K_USER { return 1; }
    if look::workspace == look::MINIMAL && (prev == K_BANNER || kind == K_TEXT && is_tool(prev) || prev == K_TEXT && is_tool(kind)) { return 1; }
    if look::workspace != 0 && is_tool(prev) && is_tool(kind) { return 0; }
    if kind == K_PREV && is_tool(prev) { return 0; }
    if kind == K_INFO && prev == K_INFO { return 0; }
    let st = look::style();
    if st == look::COMPACT { return if kind == K_USER { 1 } else { 0 }; }
    if (st == look::AIRY || st == look::FOCUS) && kind == K_USER { return 2; }
    return 1;
}
// Focus hit targets use transcript offsets, not screen rows, across wraps and scrolling.
struct Disclosure { row: i64, offset: i64 }
var links:   Disclosure[>..];
var toggled: i64[>..];
var detail_open = false;
fn is_open(offset: i64) -> bool {
    for n in toggled { if n == offset { return !desk::expanded; } }
    return desk::expanded;
}
fn toggle_detail(offset: i64) {
    lc_dirty = true;
    for i in 0..toggled.len {
        if toggled[i] == offset { toggled[i] = toggled[toggled.len - 1]; toggled.pop(); return; }
    }
    toggled.push(offset);
}
fn layout(width: i64) {
    if lc_label[..] != model_label[..] { lc_dirty = true; lc_label.clear(); lc_label.append(model_label); }
    let style = look::cur + look::workspace * look::NAMES.len;
    if style != lc_style || theme::color != lc_color { lc_dirty = true; lc_style = style; lc_color = theme::color; }
    if width != lc_w { lc_dirty = true; }
    if !lc_dirty && tr.len - hold == lc_trlen { return; }
    var prev: u8 = 0;
    var i = 0;
    if lc_dirty || lc_at > tr.len {
        vl.clear(); vo.clear(); vg.clear();
    } else {
        vl.resize(lc_vl); vo.resize(lc_vo); vg.resize(lc_vo); prev = lc_prev; i = lc_at;
    }
    while links.len > 0 && links[links.len - 1].row >= vo.len { links.pop(); }
    lc_dirty = false; lc_w = width;
    var clean: u8[>..] = [];
    while i < tr.len {
        let kind = tr[i + 1];
        var j = i + 2;
        while j < tr.len && tr[j] != 1 { j++; }
        if j >= tr.len { lc_at = i; lc_vl = vl.len; lc_vo = vo.len; lc_prev = prev; }
        clean.clear();
        let end = if j >= tr.len { tr.len - hold } else { j };   // the part of a streamed text that is shown so far
        if kind == K_BANNER { clean.append(tr[i + 2..end]); } else { sanitize(tr[i + 2..end], clean); }
        var body = clean[..];
        if kind == K_TEXT || kind == K_THINK { body = trim(body); }
        if body.len > 0 || kind == K_USER {
            var g = gap(prev, kind);
            while g > 0 {
                pbg.clear();
                if look::workspace == look::QUIET { surface(pbg); pw = width; }
                emit("", "", ""); g--;
            }
            var next: u8 = if j + 1 < tr.len { tr[j + 1] } else { 0 };
            if next == K_PREV {   // output of only blanks is not drawn, so it does not count
                var k = j + 2; var vis = false;
                while k < tr.len && tr[k] != 1 { let c = tr[k]; if c != ' ' && c != '\n' && c != '\t' && c != '\r' { vis = true; } k++; }
                if !vis { next = 0; }
            }
            if look::workspace == look::QUIET {
                if kind == K_OK && next == K_PREV { links.push(Disclosure { row: vo.len, offset: j }); }
                if kind == K_OK || kind == K_PREV { detail_open = is_open(if kind == K_OK { j } else { i }); }
            }
            render_seg(kind, body, width, busy && j >= tr.len, prev, next);
            prev = kind;
        }
        i = j;
    }
    lc_trlen = tr.len - hold;
}

// ---------- composer ----------

fn insert(c: u8) { insert_at(inp, cur, c); cur++; }
// Replaces inp[a..b] with s in one pass.
fn splice(a: i64, b: i64, s: const u8[:]) {
    var t: u8[>..] = [];
    t.append(inp[..a]); t.append(s); t.append(inp[b..]);
    inp.clear(); inp.append(t);
}
fn insert_str(s: const u8[:]) { splice(cur, cur, s); cur += s.len; }
fn del_range(a: i64, b: i64) { guard b > a; splice(a, b, ""); if cur > a { cur = max(a, cur - (b - a)); } }
fn set_input(s: const u8[:]) { inp.clear(); inp.append(s); cur = inp.len; }
fn clear_input() { inp.clear(); cur = 0; pop_sel = 0; }
fn prev_char(i: i64) -> i64 { var j = i - 1; while j > 0 && is_cont(inp[j]) { j--; } return max(j, 0); }
fn next_char(i: i64) -> i64 { var j = i + 1; while j < inp.len && is_cont(inp[j]) { j++; } return min(j, inp.len); }
fn line_start(i: i64) -> i64 { var j = i; while j > 0 && inp[j - 1] != '\n' { j--; } return j; }
fn line_end(i: i64) -> i64 { var j = i; while j < inp.len && inp[j] != '\n' { j++; } return j; }
fn multiline() -> bool { return contains(inp, '\n'); }

// Moves the cursor one logical line up (dir < 0) or down. False if there is none.
fn move_vert(dir: i64) -> bool {
    let ls = line_start(cur); let col = cur - ls;
    if dir < 0 {
        guard ls > 0 else { return false; }
        let ps = line_start(ls - 1); cur = min(ps + col, ls - 1);
    } else {
        let le = line_end(cur);
        guard le < inp.len else { return false; }
        let ns = le + 1; cur = min(ns + col, line_end(ns));
    }
    while cur > 0 && cur < inp.len && is_cont(inp[cur]) { cur--; }
    return true;
}

fn page() -> i64 { let sz = sys::term_size(); return max(sz / 65536 / 2, 1); }

fn cycle_mode() { mode = (mode + 1) % 3; }

// Editing keys shared by the idle loop and the in-turn poll. True if handled.
fn edit_key(k: i32) -> bool {
    if !pasting && !pk_on && look::workspace != 0 {
        if k == 15 { toggled.clear(); desk::expanded = !desk::expanded; lc_dirty = true; return true; }
        if look::workspace >= look::MINIMAL {
            if k == 2 { desk::set_panel(!desk::panel_visible()); return true; }
            if k == 14 || k == 16 { desk::set_panel(true); desk::cycle(if k == 14 { 1 } else { -1 }); return true; }
            // Only during a turn: at an idle prompt the arrows recall earlier messages, and Ctrl+N/P selects an agent.
            if look::workspace == look::SWARM && busy && panel_count > 0 && inp.len == 0 && (k == KEY_UP || k == KEY_DOWN) {
                desk::cycle(if k == KEY_DOWN { 1 } else { -1 }); return true;
            }
        }
    }
    if k == 13 && pasting { insert('\n'); return true; }
    if k == 10 || k == KEY_ALT_ENTER { insert('\n'); return true; }
    if k == 9 && pasting { insert_str("    "); return true; }
    if k >= 32 && k < 256 && k != 127 { insert(k as u8); pop_sel = 0; return true; }
    if k == 127 || k == 8 { if cur > 0 { del_range(prev_char(cur), cur); } pop_sel = 0; return true; }
    if k == KEY_DEL { if cur < inp.len { del_range(cur, next_char(cur)); } return true; }
    if k == KEY_LEFT { if cur > 0 { cur = prev_char(cur); } return true; }
    if k == KEY_RIGHT { if cur < inp.len { cur = next_char(cur); } return true; }
    if k == KEY_HOME && inp.len == 0 { scroll = 1 << 40; return true; }   // empty prompt: top / bottom of the transcript
    if k == KEY_END && inp.len == 0 { scroll = 0; return true; }
    if k == KEY_HOME || k == 1 { cur = line_start(cur); return true; }
    if k == KEY_END || k == 5 { cur = line_end(cur); return true; }
    if k == 21 { del_range(line_start(cur), cur); return true; }
    if k == 11 { del_range(cur, line_end(cur)); return true; }
    if k == 23 {
        var j = cur;
        while j > 0 && (inp[j - 1] == ' ' || inp[j - 1] == '\n') { j--; }
        while j > 0 && inp[j - 1] != ' ' && inp[j - 1] != '\n' { j--; }
        del_range(j, cur); return true;
    }
    if k == KEY_PGUP { scroll += page(); return true; }
    if k == KEY_MOUSE { mouse_event(); return true; }
    if k == KEY_WHEEL_UP || k == KEY_SHIFT_UP { scroll += if k == KEY_WHEEL_UP { 3 } else { 1 }; return true; }
    if k == KEY_WHEEL_DOWN || k == KEY_SHIFT_DOWN { scroll = max(scroll - (if k == KEY_WHEEL_DOWN { 3 } else { 1 }), 0); return true; }
    if k == KEY_PGDN { scroll = max(scroll - page(), 0); return true; }
    if k == 12 { full_clear = true; return true; }
    return false;
}

// ---------- bracketed paste ----------

// A bracketed paste is read literally up to ESC[201~ (no byte acts as a key). It can arrive in pieces, so read_key
// takes what is there and returns: a slow paste must not hold up the command or the redraw that runs meanwhile.
let PASTE_END = "\x1b[201~";
let PASTE_IDLE = 2.0;          // seconds without a byte that end a broken paste
var paste_raw: u8[>..] = [];   // body so far
var paste_m = 0;               // bytes of PASTE_END matched so far
var paste_last: f64 = 0.0;     // when the last byte came

fn paste_open() {
    pasting = true; sys::paste_open(1);
    paste_raw.clear(); paste_m = 0; paste_last = ::clock();
}

// Reads what has arrived of the open paste. KEY_PASTED when it is complete, KEY_NONE while more is to come.
fn paste_step(timeout_ms: i32) -> i32 {
    var wait = timeout_ms;
    loop {
        let b = sys::read_byte(wait);
        if b == -2 { break; }
        if b < 0 {
            guard ::clock() - paste_last >= PASTE_IDLE else { return KEY_NONE; }
            break;
        }
        wait = 0; paste_last = ::clock();
        if b == PASTE_END[paste_m] { paste_m++; if paste_m == PASTE_END.len { break; } continue; }
        if paste_m > 0 { paste_raw.append(PASTE_END[..paste_m]); paste_m = 0; if b == PASTE_END[0] { paste_m = 1; continue; } }
        paste_raw.push(b as u8);
    }
    pasting = false; sys::paste_open(0);
    paste_insert(paste_raw);
    paste_raw.clear();
    return KEY_PASTED;
}

// Neutralizes control bytes and inserts the paste with one splice (big pastes collapse to a tag).
fn paste_insert(raw: const u8[:]) {
    // \r\n and \r become \n
    var nl: u8[>..] = [];
    for k in 0..raw.len { let c = raw[k]; if c == 13 { if k + 1 < raw.len && raw[k + 1] == 10 { continue; } nl.push(10); } else { nl.push(c); } }
    var body: u8[>..] = [];
    sanitize(nl, body);
    var t: u8[>..] = [];
    for c in body { if c != 0x1f { t.push(c); } }
    guard t.len > 0;
    var lines = 1;
    let te = trim_end(t);
    for c in te { if c == '\n' { lines++; } }
    if lines > 5 || t.len > 500 {
        npastes++;
        pastes.append(t); pastes.push(0);
        insert_str(str("[Pasted text #", npastes, " +", lines, " lines]"));
    } else { insert_str(t); }
}
// Copies text into out with every "[Pasted text #N +L lines]" replaced by the paste.
fn expand_pastes(text: const u8[:], out: u8[>..]&) {
    var i = 0;
    let tag = "[Pasted text #";
    while i < text.len {
        if starts_with(text[i..], tag) {
            let rest = text[i + tag.len..];
            let numtxt, _r, f1 = split_once(rest, ' ');
            let close = find(rest, "]");
            let n, ok = parse_int(numtxt);
            if f1 && ok && close > 0 && n >= 1 && n <= npastes {
                var k = 1; var s = 0;
                for j in 0..pastes.len { if pastes[j] == 0 { if k == n { out.append(pastes[s..j]); } k++; s = j + 1; } }
                i += tag.len + close + 1;
                continue;
            }
        }
        out.push(text[i]); i++;
    }
}

// ---------- autocomplete (slash commands and @files) ----------

// True when the composer holds a bare "/word" being typed.
fn popup_query() -> bool {
    guard inp.len > 0 && inp[0] == '/' else { return false; }
    for c in inp { if c == ' ' || c == '\n' { return false; } }
    return true;
}
// Start of an "@query" token ending at the cursor, or -1.
fn at_token() -> i64 {
    var j = cur;
    while j > 0 && inp[j - 1] != ' ' && inp[j - 1] != '\n' { j--; }
    guard j < inp.len && inp[j] == '@' else { return -1; }
    // the token must end at the cursor
    guard cur >= inp.len || inp[cur] == ' ' || inp[cur] == '\n' else { return -1; }
    return j;
}
// Fills out with matching "name\tdesc\n" lines. File matches have an empty desc.
fn matches(out: u8[>..]&) -> i64 {
    var n = 0;
    let at = at_token();
    if at >= 0 && files_root.len > 0 {
        tf::load(files_root);
        var m: u8[>..] = [];
        n = tf::search(inp[at + 1..cur], 8, m);
        each_split(m, '\n') { if it.len > 0 { out.append(it); out.append("\t\n"); } };
        return n;
    }
    guard popup_query() else { return 0; }
    each_split(cmds, '\n') {
        let name, _d, _f = split_once(it, '\t');
        if it.len > 0 && starts_with(name, inp[..]) { out.append(it); out.push('\n'); n++; }
    };
    return n;
}
// The selected match's name into out. False if no popup.
fn selected(out: u8[>..]&) -> bool {
    var m: u8[>..] = [];
    let n = matches(m);
    guard n > 0 else { return false; }
    let sel = clamp(pop_sel, 0, n - 1);
    var i = 0; var done = false;
    each_split(m, '\n') { if !done && i == sel { let name, _d, _f = split_once(it, '\t'); out.append(name); done = true; } i++; };
    return done;
}
// Applies the selected completion. True if something was inserted.
fn accept_popup() -> bool {
    var s: u8[>..] = [];
    guard selected(s) else { return false; }
    let at = at_token();
    if at >= 0 {
        del_range(at + 1, cur); insert_str(s); insert(' ');
        pop_sel = 0; return true;
    }
    set_input(s);
    return true;
}
fn file_popup() -> bool { return at_token() >= 0; }

// ---------- modal picker ----------

// Case-insensitive substring test.
fn ci_contains(hay: const u8[:], q: const u8[:]) -> bool {
    guard q.len <= hay.len else { return false; }
    for i in 0..hay.len - q.len + 1 {
        var ok = true;
        for j in 0..q.len { if tf::lc(hay[i + j]) != tf::lc(q[j]) { ok = false; break; } }
        if ok { return true; }
    }
    return false;
}
// Indices (into the sep-separated item list) that match the current filter.
fn pk_visible(idx: i64[>..]&, offs: i64[>..]&, ends: i64[>..]&) {
    var i = 0; var s = 0;
    for j in 0..pk_items.len + 1 {
        guard j == pk_items.len || pk_items[j] == pk_sep;
        let it = pk_items[s..j];
        let last = j == pk_items.len;
        if it.len > 0 || !last {
            if !pk_filter || ci_contains(it, pk_q) {
                if it.len > 0 { idx.push(i); offs.push(s); ends.push(j); }
            }
            i++;
        }
        s = j + 1;
    }
}

let SETTLE_MS: i32 = 350;
// Runs a blocking picker in place of the composer. Returns the chosen item index, -1 on Esc.
// numbered: 1-9 pick directly. filter: typed text narrows the list (substring match).
// body: text shown in full above the options; it also gives the box the warning colour of an approval.
fn pick(title: const u8[:], items: const u8[:], sep: u8, filter: bool, numbered: bool, body: const u8[:] = "") -> i64 {
    // the title is one row of the frame: nothing in it moves the cursor or starts another row
    var t1: u8[>..] = []; sanitize(title, t1);
    pk_on = true; pk_title.clear(); for c in t1 { pk_title.push(if c == '\n' || c == 0x1f { ' ' } else { c }); }
    pk_body.clear(); pk_body.append(body); pk_off = 0;
    pk_items.clear(); pk_items.append(items); pk_sep = sep; pk_filter = filter; pk_q.clear();
    pk_sel = if pk_preview { max(look::workspace - 1, 0) } else { 0 };
    var result = -1;
    var by_phone = false;
    // A question can open while the user is typing their next message. Keys already on their way must not answer it
    // (a typed '1' would approve a command), so they go to the composer until the keyboard is quiet for a moment.
    // A paste that is still arriving is not quiet, however long its gaps are. The phone can answer or stop meanwhile: the
    // loop below then takes that before it reads a key.
    if numbered && !pk_preview {
        draw();
        loop {
            let k = read_key(SETTLE_MS);
            if k == KEY_ESC || k == 3 { pk_on = false; draw(); return -1; }
            if k != KEY_NONE && k != KEY_EOF && k != 13 { edit_key(k); }
            sig::poll();
            if sig::stop_asked || sig::ask_answer != sig::NONE { break; }
            if k == KEY_NONE && pasting { continue; }
            guard k != KEY_NONE && k != KEY_EOF else { break; }
            draw_soon();
        }
    }
    loop {
        if pk_preview { look::apply(pk_sel + 1); }
        draw();
        var k = KEY_NONE;
        while k == KEY_NONE && !sig::stop_asked && sig::ask_answer == sig::NONE {
            k = read_key(if pk_preview { 60 } else { 200 });
            sig::poll();
            if k == KEY_NONE { draw(); }
        }
        // The phone stopped the turn: close without an answer, even if a key came at the same moment. The flag stays
        // set, so the rest of the turn stops too; tui::turn clears it.
        if sig::stop_asked { break; }
        var idx: i64[>..] = []; var o: i64[>..] = []; var e: i64[>..] = [];
        pk_visible(idx, o, e);
        // Answered on the phone (only an approval sent by sig::ask can be): yes is the first option, "once", and no is the
        // last one. The options between them allow more than this call and stay on the laptop.
        if k == KEY_NONE {
            by_phone = true;
            if idx.len > 0 { result = if sig::ask_answer == sig::YES { idx[0] } else { idx[idx.len - 1] }; }
            break;
        }
        if k == KEY_EOF || k == KEY_ESC || k == 3 { break; }
        if k == KEY_UP || k == 16 || (k == 18 && filter) { pk_sel = max(pk_sel - 1, 0); continue; }
        if k == KEY_DOWN || k == 14 || k == 9 { pk_sel = min(pk_sel + 1, max(idx.len - 1, 0)); continue; }
        if k == KEY_PGUP || k == KEY_WHEEL_UP { pk_off = max(pk_off - (if k == KEY_PGUP { body_page() } else { 3 }), 0); continue; }
        if k == KEY_PGDN || k == KEY_WHEEL_DOWN { pk_off += if k == KEY_PGDN { body_page() } else { 3 }; continue; }   // draw() limits it
        if k == 13 || k == 10 { if idx.len > 0 { result = idx[clamp(pk_sel, 0, idx.len - 1)]; } break; }
        if numbered && !filter && k >= '1' && k <= '9' { let n = (k - '1') as i64; if n < idx.len { result = idx[n]; break; } continue; }
        if filter {
            if k == 127 || k == 8 { if pk_q.len > 0 { pk_q.pop(); } pk_sel = 0; continue; }
            if k >= 32 && k < 256 && k != 127 { pk_q.push(k as u8); pk_sel = 0; continue; }
        }
    }
    if !by_phone { sig::ask_answer = sig::NONE; }   // the laptop was first: an answer that came with the key does not count
    pk_on = false;
    if !pk_preview { draw(); }
    return result;
}

// Single-line modal prompt in place of the composer (e.g. pasting an OAuth code).
// Returns true with out filled on Enter; false on Esc/Ctrl+C/EOF.
fn ask_line(title: const u8[:], out: u8[>..]&) -> bool {
    pk_on = true; pk_text = true; pk_title.clear(); pk_title.append(title);
    pk_line.clear(); pk_sel = 0;
    var ok = false;
    loop {
        draw();
        let k = read_key(200);
        if k == KEY_NONE { continue; }
        if k == KEY_EOF || k == KEY_ESC || k == 3 { break; }
        if k == 13 || k == 10 { ok = true; break; }
        if k == 127 || k == 8 { if pk_line.len > 0 { pk_line.pop(); } continue; }
        if k == 21 { pk_line.clear(); continue; }
        if k >= 32 && k < 256 && k != 127 { pk_line.push(k as u8); }
    }
    pk_on = false; pk_text = false;
    if ok { out.append(pk_line); }
    pk_line.clear();
    draw();
    return ok;
}

// ---------- drawing ----------

fn goto(f: u8[>..]&, row: i64, col: i64) { f.append(str("\x1b[", row, ";", col, "H")); }

fn kfmt(n: i64) -> u8[>..] {
    var o: u8[>..] = [];
    if n >= 1000 { o.append(str(n / 1000, ".", (n % 1000) / 100, "k")); } else { o.append(str(n)); }
    return o;
}

fn mode_badge(out: u8[>..]&) {
    if mode == 1 { out.append("\x1b[1;35m⏵⏵ accept edits on\x1b[0m"); }
    else if mode == 2 { out.append("\x1b[1;36m⏸ plan mode on\x1b[0m"); }
    else if theme::color == 0 { out.append("\x1b[2m● normal\x1b[0m"); }
    else { theme::paint(theme::SPINNER, out); out.append("●\x1b[0;2m normal\x1b[0m"); }
}

// pk_body cut into rows by column, not by word, so that no character of a command goes missing.
// A run of lines that show nothing takes one row, which says how many they are: the box has few rows, and text that
// begins with a screenful of line breaks would fill them all and show none of what is asked about.
fn body_rows(w: i64, out: u8[>..]&) -> i64 {
    guard pk_body.len > 0 else { return 0; }
    let avail = max(w - 6, 10);
    var n = 0; var blank = 0;
    each_split(pk_body, '\n') {
        var raw: u8[>..] = [];
        for c in it { if c == '\t' { raw.append("    "); } else { raw.push(c); } }
        var l: u8[>..] = []; sanitize(raw, l);
        if shows_nothing(l) { blank++; }
        else {
            n += blank_row(blank, out); blank = 0;
            var i = 0; var used = 0;
            while i < l.len {
                let k, cw = md::char_at(l, i);
                if used > 0 && used + cw > avail { out.push('\n'); n++; used = 0; }
                out.append(l[i..i + k]); used += cw; i += k;
            }
            out.push('\n'); n++;
        }
    };
    n += blank_row(blank, out);
    return n;
}
// The row for k lines that show nothing: one of them is an empty row, as it is in the text.
fn blank_row(k: i64, out: u8[>..]&) -> i64 {
    guard k > 0 else { return 0; }
    if k > 1 { out.append(str("··· ", k, " blank lines ···")); }
    out.push('\n');
    return 1;
}
// True if a row of the box would be empty: nothing in it, or only spaces of some kind (the no-break and the wide
// ones, and the Braille cell without dots). The invisible characters never get here, ui::visible writes them out.
fn shows_nothing(l: const u8[:]) -> bool {
    var i = 0;
    while i < l.len {
        let k, _cw = md::char_at(l, i);
        let n = max(k, 1);
        var cp: i64 = if n == 1 { l[i] } else if n == 2 { l[i] & 0x1F } else if n == 3 { l[i] & 0x0F } else { l[i] & 0x07 };
        for j in 1..n { if i + j < l.len { cp = cp * 64 + (l[i + j] & 0x3F); } }
        guard cp == 32 || cp == 0xA0 || cp == 0x1680 || (cp >= 0x2000 && cp <= 0x200A) || cp == 0x202F || cp == 0x205F || cp == 0x2800 || cp == 0x3000 else { return false; }
        i += n;
    }
    return true;
}
// Rows the body may take in a window of h rows; the rest is for the options, the borders and the header.
fn body_cap(h: i64) -> i64 { return max(h - 13, 2); }
// Rows PgUp and PgDn move the body by: one less than are shown, so that one stays in view.
fn body_page() -> i64 { return max(body_cap(sys::term_size() / 65536) - 2, 1); }
// Rows the body takes in the box, with the blank row below it.
fn body_height(h: i64, w: i64) -> i64 {
    var bl: u8[>..] = [];
    let n = body_rows(w, bl);
    return if n > 0 { min(n, body_cap(h)) + 1 } else { 0 };
}
fn body_row(f: u8[>..]&, row: i64, w: i64, edge: const u8[:], text: const u8[:], hidden: bool) {
    goto(f, row, 1);
    f.append(edge); f.append("│"); f.append(RESET); f.append("  ");
    if hidden { amber(f); } else { theme::token(theme::CODE, f); }
    f.append(text); f.append(RESET); spaces(f, w - 4 - cols(text));
    f.append(edge); f.append("│"); f.append(RESET);
}

// Inner rows of the picker box (body, search row and list rows).
fn pk_height(h: i64, w: i64) -> i64 {
    if pk_text { return 1; }
    var idx: i64[>..] = []; var o: i64[>..] = []; var e: i64[>..] = [];
    pk_visible(idx, o, e);
    return max(min(idx.len, min(10, h / 2)), 1) + (if pk_filter { 1 } else { 0 }) + body_height(h, w);
}

fn draw_picker(f: u8[>..]&, h: i64, w: i64) -> i64 {
    if pk_text {
        let rows = 1;
        let top_row = h - 2 - rows;
        goto(f, top_row, 1);
        var t: u8[>..] = []; t.append("╭─ "); t.append("\x1b[1m"); trunc(t, pk_title, w - 8); t.append("\x1b[0;36m ");
        let tl = min(4 + cols(pk_title), w - 4);
        f.append("\x1b[36m"); f.append(t); rep(f, "─", w - tl - 1); f.append("╮\x1b[0m\x1b[K");
        goto(f, top_row + 1, 1);
        f.append("\x1b[36m│\x1b[0m ");
        var q: u8[>..] = []; trunc(q, pk_line, w - 8); q.append("▏");
        f.append(q); spaces(f, w - 4 - cols(q)); f.append(" \x1b[36m│\x1b[0m");
        goto(f, top_row + 2, 1);
        f.append("\x1b[36m╰"); rep(f, "─", w - 2); f.append("╯\x1b[0m\x1b[K");
        goto(f, h, 1);
        f.append("\x1b[2m"); trunc(f, "  Enter confirm · Esc cancel", w - 1); f.append("\x1b[0m\x1b[K");
        return top_row;
    }
    var idx: i64[>..] = []; var o: i64[>..] = []; var e: i64[>..] = [];
    pk_visible(idx, o, e);
    let n = idx.len;
    pk_sel = clamp(pk_sel, 0, max(n - 1, 0));
    let extra = if pk_filter { 1 } else { 0 };
    let body = body_height(h, w);
    let rows = pk_height(h, w) - extra - body;
    let top_row = h - 2 - rows - extra - body;
    var edge: u8[>..] = [];
    if body > 0 { amber(edge); } else { accent(edge); }
    goto(f, top_row, 1);
    var name: u8[>..] = []; trunc_dots(name, pk_title, w - 8);
    f.append(edge); f.append("╭─ \x1b[1m"); f.append(name); f.append(RESET); f.append(edge); f.append(" ");
    rep(f, "─", w - cols(name) - 5); f.append("╮\x1b[0m\x1b[K");
    var r = top_row + 1;
    if body > 0 {
        var bl: u8[>..] = [];
        let total = body_rows(w, bl);
        let room = body - 1;
        let fit = if total > room { room - 1 } else { room };   // the last row says which part this is
        pk_off = clamp(pk_off, 0, max(total - fit, 0));
        var bi = 0;
        each_split(bl, '\n') { if bi >= pk_off && bi < pk_off + fit { body_row(f, r + bi - pk_off, w, edge, it, false); } bi++; };
        if total > room {
            // how much there is comes before the keys: it is what a narrow window must not cut
            var lines = 1; for c in pk_body { if c == '\n' { lines++; } }
            var more: u8[>..] = [];
            trunc_dots(more, str("… rows ", pk_off + 1, "-", pk_off + fit, " of ", total, " · ", pk_body.len, " bytes in ", lines, if lines == 1 { " line" } else { " lines" }, " · PgUp/PgDn shows the rest"), w - 6);
            body_row(f, r + fit, w, edge, more, true);
        }
        body_row(f, r + room, w, edge, "", false);
        r += body;
    }
    if pk_filter {
        goto(f, r, 1);
        var q: u8[>..] = []; q.append("search: "); trunc(q, pk_q, w - 14); q.append("▏");
        f.append(edge); f.append("│\x1b[0m "); f.append(q); spaces(f, w - 4 - cols(q)); f.append(" "); f.append(edge); f.append("│\x1b[0m");
        r++;
    }
    let first = clamp(pk_sel - rows + 1, 0, max(n - rows, 0));
    for i in 0..rows {
        goto(f, r + i, 1);
        f.append(edge); f.append("│\x1b[0m");
        let vi = first + i;
        var line: u8[>..] = [];
        if vi < n {
            let it = pk_items[o[vi]..e[vi]];
            line.append(if vi == pk_sel { " ❯ " } else { "   " });
            if !pk_filter { line.append(str(vi + 1, ". ")); }
            let a, b, has = split_once(it, '\t');
            for c in a { if c == '\n' { line.append("⏎ "); } else { line.push(c); } }
            if has { if pk_preview { spaces(line, 8 - cols(a)); } line.append("  "); for c in b { line.push(if c == '\n' { ' ' } else { c }); } }
        } else if n == 0 { line.append("   (no matches)"); }
        var sl: u8[>..] = []; sanitize(line, sl);
        var lb: u8[>..] = []; trunc(lb, sl, w - 3);
        if vi == pk_sel && pk_preview { accent(f); f.append("\x1b[1m"); } else if vi == pk_sel && vi < n { accent(f); f.append("\x1b[1m"); } else { f.append("\x1b[0m"); }
        f.append(lb); spaces(f, w - 2 - cols(lb)); f.append(RESET); f.append(edge); f.append("│\x1b[0m");
    }
    goto(f, r + rows, 1);
    f.append(edge); f.append("╰"); rep(f, "─", w - 2); f.append("╯\x1b[0m\x1b[K");
    goto(f, h, 1);
    f.append("\x1b[2m");
    if pk_preview { trunc(f, if w < 50 { "  1–3 pick · Esc cancel" } else { "  ↑↓ preview   Enter save   Esc cancel   1–3 pick" }, w - 1); }
    else { trunc(f, if pk_filter { "  ↑↓ select · Enter confirm · Esc cancel" } else if pk_body.len > 0 { "  ↑↓ select · Enter confirm · Esc deny and stop · 1-9 pick" } else { "  ↑↓ select · Enter confirm · Esc cancel · 1-9 pick" }, w - 1); }
    f.append("\x1b[0m\x1b[K");
    return top_row;
}

// The running turn in n rows from row: the square loader with the step, the numbers and the last result beside it.
// With another shape, or when n is 1, all of it is one line behind the loader of that shape, 1 to 4 columns wide.
fn draw_step(f: u8[>..]&, row: i64, n: i64, w: i64) {
    let t = ::clock();
    var step: u8[>..] = [];
    theme::paint(theme::STEP, step); step.append("\x1b[1m"); if !pk_preview { tlane::progress(todo, step); }
    step.append(if pk_preview { look::LABELS[pk_sel] } else if tlane::verb.len > 0 { tlane::verb[..] } else if tlane::answering { "Answering" } else { "Thinking" }); step.append(RESET);
    if !pk_preview && tlane::what.len > 0 {
        step.append(" "); if theme::color > 0 { theme::paint(theme::FILE, step); }
        sanitize(tlane::what, step); step.append(RESET);
    }
    let nums = str((t - turn_t0) as i64, "s · ↑ ", kfmt(if live.last_input_tokens > 0 { live.last_input_tokens } else { tok_in }),
                   " ↓ ", kfmt(max(live.output_tokens - tok_out, stream_bytes / 4)), " tokens");
    var last: u8[>..] = [];
    if pk_preview {
        theme::paint(theme::DONE, last); last.append("✓ done  "); theme::paint(theme::FAILED, last); last.append("✗ failed  ");
        theme::paint(theme::ASKS, last); last.append("? asks"); last.append(RESET);
    } else if tlane::has_event(t) {
        if tlane::event_ok { theme::paint(theme::DONE, last); last.append("✓ "); } else { theme::paint(theme::FAILED, last); last.append("✗ "); }
        sanitize(tlane::event, last); last.append(RESET);
    } else { last.append("\x1b[2mesc to stop\x1b[0m"); }
    if n == 1 || theme::shape > 0 {
        var tail: u8[>..] = []; tail.append("\x1b[2m · ");
        if pk_preview || tlane::has_event(t) { tail.append(RESET); tail.append(last); } else { tail.append(nums); tail.append(" · esc to stop\x1b[0m"); }
        for r in 0..n { goto(f, row + r, 1); f.append("\x1b[K"); }
        goto(f, row + n / 2, 1); f.append("  "); theme::loader(t, f); f.append("\x1b[0m ");
        let room = w - 4 - theme::loader_cols();
        let sw = min(vcols(step), max(room - vcols(tail), 10));
        trunc(f, step, sw); f.append(RESET); trunc(f, tail, max(room - sw, 0)); f.append(RESET);
        return;
    }
    var g: u8[>..] = []; theme::paint(theme::SPINNER, g);
    var b: u8[>..] = []; theme::paint(theme::FILE, b);
    let pos = tlane::loader_pos(t - turn_t0);
    for r in 0..n {
        goto(f, row + r, 1); f.append("  ");
        tlane::loader_row(pos, r, g, b, f);
        f.append("  ");
        if r == 0 { trunc(f, step, w - 10); } else if r == 1 { f.append("\x1b[2m"); trunc(f, nums, w - 10); } else { trunc(f, last, w - 10); }
        f.append(RESET); f.append("\x1b[K");
    }
}

// ---------- mouse: wheel scrolling and drag-to-copy ----------

fn line_plain(li: i64, out: u8[>..]&) {
    let e = if li + 1 < vo.len { vo[li + 1] } else { vl.len };
    let l = vl[vo[li]..e];
    var i = 0;
    while i < l.len { if l[i] == 27 { i += md::esc_len(l, i); } else { out.push(l[i]); i++; } }
}
// Byte offset in plain text where column col starts (plain.len past the end).
fn col_byte(plain: const u8[:], col: i64) -> i64 {
    var c = 0; var i = 0;
    while i < plain.len {
        let n, w = md::char_at(plain, i);
        guard c + w <= col else { return i; }
        c += w; i += max(n, 1);
    }
    return plain.len;
}
// Ordered selection: (line, col) from start to end, end column inclusive.
fn sel_range() -> i64, i64, i64, i64 {
    if sel_al < sel_bl || (sel_al == sel_bl && sel_ac <= sel_bc) { return sel_al, sel_ac, sel_bl, sel_bc; }
    return sel_bl, sel_bc, sel_al, sel_ac;
}
fn in_sel(li: i64) -> bool { let a, _ac, b, _bc = sel_range(); return li >= a && li <= b; }
// Column span [c0, c1) of line li that the selection covers.
fn sel_cols(li: i64) -> i64, i64 {
    let a, ac, b, bc = sel_range();
    let c0 = if li == a { ac } else { 0 };
    let c1 = if li == b { bc + 1 } else { 1 << 30 };
    return c0, c1;
}
// A selected row: plain text with the covered columns in reverse video.
fn sel_row(li: i64, f: u8[>..]&) {
    var p: u8[>..] = []; line_plain(li, p);
    let c0, c1 = sel_cols(li);
    let x0 = col_byte(p, c0); let x1 = max(col_byte(p, c1), x0);
    f.append(p[..x0]); f.append("\x1b[7m"); f.append(p[x0..x1]); f.append("\x1b[0m"); f.append(p[x1..]);
}
// The selected text: gutters (markers, indents) left out, trailing padding trimmed.
fn sel_text(out: u8[>..]&) {
    let a, _ac, b, _bc = sel_range();
    for li in a..min(b + 1, vo.len) {
        var p: u8[>..] = []; line_plain(li, p);
        let c0, c1 = sel_cols(li);
        let g = if li < vg.len { vg[li] } else { 0 };
        let x0 = col_byte(p, max(c0, g)); let x1 = max(col_byte(p, c1), x0);
        if li > a { out.push('\n'); }
        out.append(trim_end(p[x0..x1]));
    }
}
fn mouse_event() {
    let b = mouse_btn;
    if (b & 64) != 0 {   // wheel
        if (b & 3) == 0 { scroll += 3; } else if (b & 3) == 1 { scroll = max(scroll - 3, 0); }
        return;
    }
    if !sel_on && (mouse_y <= panel_top || (panel_left > 0 && mouse_x > panel_left && mouse_y <= d_rows + panel_top)) {
        let slot = mouse_y - panel_head - panel_first;
        if !mouse_up && b == 0 && slot >= 0 && slot < panel_count {
            if look::workspace == look::MINIMAL { desk::selected = panel_start + slot; }
            else { desk::agent = panel_start + slot; }
        }
        return;
    }
    let row = mouse_y - 1 - panel_top; let col = max(mouse_x - 1, 0);
    let li = d_first + clamp(row, 0, max(d_rows - 1, 0));
    if (b & 32) != 0 {   // drag: extend; at the top or bottom edge, scroll along
        guard sel_on;
        if row <= 0 { scroll += 1; } else if row >= d_rows - 1 && scroll > 0 { scroll -= 1; }
        sel_bl = li; sel_bc = col; return;
    }
    guard (b & 3) == 0;  // left button only
    if !mouse_up {
        sel_on = row < d_rows && row >= 0;
        sel_al = li; sel_ac = col; sel_bl = li; sel_bc = col;
        return;
    }
    guard sel_on;
    sel_bl = li; sel_bc = col;
    sel_on = false;
    if sel_al == sel_bl && sel_ac == sel_bc {
        if look::workspace == look::QUIET && row >= 0 && row < d_rows {
            for link in links { if link.row == li { toggle_detail(link.offset); break; } }
        }
        return;
    }
    var t: u8[>..] = []; sel_text(t);
    guard t.len > 0;
    note.clear();
    if clip::copy(t) { note.append(str("copied ", t.len, " characters")); } else { note.append("no clipboard available"); }
}

// Panels are composed separately from transcript lines, so they never enter copied text.
var panel_top:   i64 = 0;
var panel_left:  i64 = 0;
var panel_start: i64 = 0;
var panel_count: i64 = 0;
var panel_first: i64 = 0;
var panel_head:  i64 = 0;   // rows of the status bar above the panel and the transcript

// cap: the most rows the list may take, 0 for a quarter of the panel and at most 6.
fn panel_list(n: i64, at: i64, rows: i64, first: i64, cap: i64 = 0) {
    panel_count = if cap > 0 { min(n, cap) } else { min(n, max(1, min(6, rows / 4))) };
    panel_start = clamp(at - panel_count / 2, 0, n - panel_count);
    panel_first = first;
}
// Section heading of the Minimal sidebar and the Swarm dashboard.
fn section(out: u8[>..]&, text: const u8[:]) { muted(out); out.append(text); out.append("\x1b[0m\n"); }
// One panel row: left is cut to fit, right stays on the right edge.
fn panel_row(out: u8[>..]&, left: const u8[:], right: const u8[:], width: i64) {
    let room = max(width - cols(right) - 1, 1);
    var l: u8[>..] = []; trunc(l, left, room);
    out.append(l); spaces(out, room - cols(l) + 1); out.append(right); out.append("\x1b[0m\n");
}
fn delta_text(out: u8[>..]&, plus: i64, minus: i64) {
    green(out); out.append(str("+", plus)); red(out); out.append(str(" −", minus));
}
var session_t0: f64 = 0.0;   // when the window opened
// Context use in percent of the model's window.
fn ctx_pct() -> i64 {
    let win = if ctx_win > 0 { ctx_win } else { 200000 };
    return if live.last_input_tokens > 0 && ctx_win > 0 { live.last_input_tokens * 100 / ctx_win } else { ctx_tokens * 100 / win };
}
// Nothing to show in the Minimal panel yet: the chat keeps the whole window.
fn edits_empty() -> bool { return desk::edits.len == 0 && desk::tests.len == 0 && !(busy && tlane::testing); }
// Where the last part of a path starts.
fn base_of(p: const u8[:]) -> i64 {
    var b: i64 = 0;
    for k in 0..p.len { if p[k] == '/' && k + 1 < p.len { b = k + 1; } }
    return b;
}
// The file name of edit i, with its parent folder when another changed file has the same name.
fn edit_name(i: i64, out: u8[>..]&) {
    var p: u8[>..] = []; p.append(desk::edits[i].path);
    var b = base_of(p);
    var clash = false;
    for j in 0..desk::edits.len {
        if j != i {
            var q: u8[>..] = []; q.append(desk::edits[j].path);
            if q[base_of(q)..] == p[b..] { clash = true; }
        }
    }
    if clash && b > 0 { b = base_of(p[..b - 1]); }
    out.append(p[b..]);
}
fn edits_panel(out: u8[>..]&, width: i64, rows: i64) {
    let n = desk::edits.len;
    let short = rows < 12;    // stacked above the chat: changed files only
    let airy = rows >= 18;    // room for blank rows between the sections
    if n > 0 { section(out, str("CHANGES ", n)); } else { section(out, "CHANGES"); }
    // the short panel is a heading, the files and a blank row, so every other row can hold a file
    panel_list(n, desk::selected, if short { (rows - 2) * 4 } else { rows }, 2);
    if n == 0 { out.append("\x1b[2mNo file edits yet\x1b[0m\n"); }
    for i in panel_start..panel_start + panel_count {
        let on = i == desk::selected;
        var name: u8[>..] = []; edit_name(i, name);
        var l:    u8[>..] = []; if on { tint(l); mint(l); }
        l.append(if on { "❯ " } else { "  " });   // the tint alone is lost without colour
        amber(l); l.append("M ");
        if on { mint(l); } else { ink(l); }
        l.append(name);
        var r: u8[>..] = []; delta_text(r, desk::edits[i].plus, desk::edits[i].minus);
        panel_row(out, l, r, width);
    }
    if short { return; }

    // Tests and the session line come last, but are laid out first: the diff gets the rows they leave.
    var tail: u8[>..] = [];
    if airy { tail.push('\n'); }
    section(tail, "TESTS");
    if busy && tlane::testing && tlane::what.len > 0 {
        theme::spin(::clock(), tail); tail.append("\x1b[0m "); sanitize(tlane::what, tail); tail.push('\n');
    } else if desk::tests.len == 0 { tail.append("\x1b[2mNo test runs yet\x1b[0m\n"); }
    each_split(desk::tests, '\n') {
        if it.len > 3 {   // a three-byte mark, then the command
            if starts_with(it, "✓") { green(tail); } else { red(tail); }
            tail.append(it[0..3]); ink(tail); tail.append(it[3..]); tail.append("\x1b[0m\n");
        }
    };
    if airy { tail.push('\n'); }
    // Cost and context are in the footer.
    let secs = if session_t0 > 0.0 { (::clock() - session_t0) as i64 } else { 0 };
    muted(tail); mmss(tail, secs); tail.append(str(" · ", kfmt(live.input_tokens + live.output_tokens), " tokens\x1b[0m\n"));

    if n > 0 {
        let above = count(out) { c => c == '\n' };
        let below = count(tail) { c => c == '\n' };
        let room: i64 = rows - above - below - (if airy { 2 } else { 1 });   // without the heading and its blank row
        var lines: u8[>..] = [];
        var total: i64     = 0;
        each_split(desk::edits[desk::selected].preview, '\n') { if it.len > 0 { total++; } };
        let fit: i64 = if total > room { room - 1 } else { total };   // the last row says how much is hidden
        if fit > 0 {
            if airy { out.push('\n'); }
            var name: u8[>..] = []; edit_name(desk::selected, name);
            section(out, str("DIFF · ", name));
            var k: i64 = 0;
            each_split(desk::edits[desk::selected].preview, '\n') {
                // drop only the two-space prefix of ui::tool_end, not the indentation of the code
                if it.len > 0 && k < fit { lines.append(if starts_with(it, "  ") { it[2..] } else { it[..] }); lines.push('\n'); k++; }
            };
            diff::numbered(lines, width, out);
            if total > fit { muted(out); out.append(str("… ", total - fit, " more rows\x1b[0m\n")); }
        }
    }
    out.append(tail);
}
// ---------- Swarm dashboard ----------
var task_secs: i64 = 0;   // length of the running or last turn
fn mmss(out: u8[>..]&, secs: i64) {
    let m = secs / 60; let s = secs % 60;
    out.append(str(if m < 10 { "0" } else { "" }, m, if s < 10 { ":0" } else { ":" }, s));
}
// The last message you sent, on one line. Slash commands are not tasks.
fn task_text(out: u8[>..]&) {
    var i: i64 = tr.len - 2;
    while i >= 0 {
        if tr[i] == 1 && tr[i + 1] == K_USER && (i + 2 >= tr.len || tr[i + 2] != '/') {
            var j = i + 2; while j < tr.len && tr[j] != 1 { j++; }
            var t: u8[>..] = []; sanitize(tr[i + 2..j], t);
            for c in t { out.push(if c < 32 { ' ' } else { c }); }
            return;
        }
        i--;
    }
}
// Plain text cut and padded to w columns, the last one always blank.
fn cell(out: u8[>..]&, s: const u8[:], w: i64) {
    var l: u8[>..] = []; trunc(l, s, max(w - 1, 0));
    out.append(l); spaces(out, w - cols(l));
}
fn red(f: u8[>..]&) { theme::token(theme::ERROR, f); }
fn amber(f: u8[>..]&) { theme::token(theme::WARNING, f); }
fn rule(f: u8[>..]&) { theme::token(theme::BORDER, f); }
fn box_edge(out: u8[>..]&, w: i64, top: bool) {
    rule(out); out.append(if top { "╭" } else { "╰" }); rep(out, "─", w - 2); out.append(if top { "╮" } else { "╯" }); out.append(RESET);
}
fn box_row(out: u8[>..]&, line: const u8[:], w: i64) {
    var l: u8[>..] = []; trunc(l, line, w - 4);
    rule(out); out.append("│ "); out.append(RESET); out.append(l); out.append(RESET);
    spaces(out, w - 4 - cols(l)); rule(out); out.append(" │"); out.append(RESET);
}
fn agent_row(out: u8[>..]&, line: const u8[:], i: i64, width: i64, full: bool) {
    let st, rest, _a = split_once(line, '\t');
    let desc, tail, _b = split_once(rest, '\t');
    let secs, more, _c = split_once(tail, '\t');
    let cost, tools, _events = tlane::extras(more);
    let on = i == desk::agent;
    if on { tint(out); mint(out); } else { ink(out); }
    out.append(str(if on { "❯" } else { " " }, if i < 9 { "0" } else { "" }, i + 1, "  "));
    var label: u8[>..] = []; sanitize(desc, label);
    cell(out, label, width - (if full { 36 } else { 16 }));
    if st == "ok" { green(out); out.append("✓ Complete "); }
    else if st == "err" { red(out); out.append("✗ Failed   "); }
    else if st == "stop" { muted(out); out.append("■ Stopped  "); }
    else if st == "run" { theme::spin(::clock(), out); out.append(" Running  "); }
    else { muted(out); out.append("○ Queued   "); }
    if full {
        if on { mint(out); } else { ink(out); }
        let sn, _sok = parse_int(secs);
        var time: u8[>..] = []; mmss(time, sn); cell(out, time, 6);
        // a child reports its cost when it ends
        var money: u8[>..] = [];
        let c, hc = parse_flt(cost);
        if hc && (st == "ok" || st == "err") { money.append("$"); format_flt(money, c, 3); } else { money.append("–"); }
        cell(out, money, 9);
        spaces(out, 5 - tools.len); out.append(tools);
    }
    out.append("\x1b[0m\n");
}
// The selected agent's recent tool calls, one per line, or its state changes when it made none.
fn selected_events(acts: u8[>..]&) {
    var i = 0;
    each_split(desk::agents, '\n') {
        if it.len > 0 {
            if i == desk::agent {
                let _st, rest, _a = split_once(it, '\t');
                let _desc, tail, _b = split_once(rest, '\t');
                let _secs, more, _c = split_once(tail, '\t');
                let _cost, _tools, events = tlane::extras(more);
                var clean: u8[>..] = []; sanitize(events, clean);
                for c in clean { acts.push(if c == 0x1f { '\n' } else { c }); }
            }
            i++;
        }
    };
    if acts.len == 0 && desk::agent < desk::logs.len { sanitize(desk::logs[desk::agent].events, acts); }
}
// The latest of them in one row, for windows without room for the activity box.
fn agent_line(out: u8[>..]&, width: i64) {
    var acts: u8[>..] = []; selected_events(acts);
    var last: u8[>..] = [];
    each_split(acts, '\n') { if it.len > 0 { last.clear(); last.append(it); } };
    let _time, rest, _t = split_once(last, ' ');
    let op, msg, _o = split_once(rest, ' ');
    var l: u8[>..] = []; muted(l);
    l.append(str("└ ", if desk::agent < 9 { "0" } else { "" }, desk::agent + 1, "  "));
    if op.len > 0 { blue(l); cap_name(l, op); l.append("  "); }
    ink(l); l.append(msg);
    trunc_dots(out, l, width); out.append("\x1b[0m\n");
}
// Rows for the agents table, and whether the activity and checklist boxes fit below it. fixed: the rows above the table.
// Without the boxes the table takes what is left, except for agent_line and a blank row. With them it grows past its
// usual size only when the boxes have their full height.
fn table_rows(n: i64, rows: i64, fixed: i64, width: i64) -> i64, bool {
    let small = min(n, max(1, min(6, rows / 4)));
    let wide = width >= 80;
    let room = rows - fixed - small - 4;
    let boxes = (if wide { room } else { (room - 2) / 2 }) >= 2;
    if !boxes { return max(min(n, rows - fixed - 2), 1), false; }
    return max(small, min(n, rows - fixed - 4 - (if wide { 9 } else { 20 }))), true;
}
// Body of the activity box: the selected agent's recent tool calls, or its state changes when it made none.
// Without agents, what the main agent is doing.
fn activity(out: u8[>..]&, n: i64, max_rows: i64) {
    if n == 0 {
        section(out, "MAIN AGENT · ACTIVITY"); ink(out);
        if busy && tlane::verb.len > 0 { sanitize(str(tlane::verb, " ", tlane::what), out); }
        else if busy { out.append(if tlane::answering { "Answering" } else { "Thinking" }); }
        else if tlane::done.len > 0 { out.append(tlane::done); }
        else { out.append("Ready"); }
        out.push('\n');
        return;
    }
    section(out, str("AGENT ", if desk::agent < 9 { "0" } else { "" }, desk::agent + 1, " · ACTIVITY"));
    var acts: u8[>..] = []; selected_events(acts);
    let lines = diff::lines_of(acts);
    for k in max(lines.len - max_rows, 0)..lines.len {
        let time, rest, _t = split_once(lines[k], ' ');
        let op, msg, _o = split_once(rest, ' ');
        muted(out); cell(out, time, 10);
        if op.len > 0 { blue(out); var name: u8[>..] = []; cap_name(name, op); out.append(name); spaces(out, max(7 - cols(name), 1)); }
        ink(out); out.append(msg); out.append("\x1b[0m\n");
    }
}
// Body of the checklist box. When it does not fit, finished tasks at the top go first.
fn checklist(out: u8[>..]&, total: i64, max_rows: i64) {
    section(out, "CHECKLIST");
    if total == 0 { out.append("\x1b[2mNo tasks this turn\x1b[0m\n"); return; }
    var tasks: u8[>..] = []; sanitize(todo, tasks);
    var lead = 0; var open = false;
    each_split(tasks, '\n') { if it.len > 4 && it[0] == '[' { if it[1] != 'x' { open = true; } if !open { lead++; } } };
    let skip = min(max(total - max_rows, 0), lead);
    var k = 0;
    each_split(tasks, '\n') {
        if it.len > 4 && it[0] == '[' {
            if k >= skip {
                if it[1] == 'x' { green(out); out.append("✓ "); }
                else if it[1] == '~' && busy { theme::spin(::clock(), out); out.append(" "); }
                else if it[1] == '~' { mint(out); out.append("◐ "); }   // left open when the turn ended: nothing is running
                else { muted(out); out.append("○ "); }
                ink(out); out.append(it[4..]); out.append("\x1b[0m\n");
            }
            k++;
        }
    };
}
// The dashboard from docs/tui-preview.html: task, steps, agents table, then activity and checklist side by side.
fn swarm_panel(out: u8[>..]&, width: i64, rows: i64) {
    let run, ok, err, wait = tlane::counts(desk::agents);
    let stopped = tlane::stopped(desk::agents);   // cancelled by the user, not failed
    let n = run + ok + err + wait + stopped;
    var total = 0; var completed = 0;
    each_split(todo, '\n') { if it.len > 4 && it[0] == '[' { total++; if it[1] == 'x' { completed++; } } };
    let airy = rows >= 14;

    if busy { task_secs = (::clock() - turn_t0) as i64; }
    var l:    u8[>..] = []; mint(l); l.append("\x1b[1mTASK\x1b[22m  ");
    var task: u8[>..] = []; task_text(task);
    if task.len > 0 { ink(l); l.append(task); } else { muted(l); l.append("No subagents yet · ask for parallel work to start some"); }
    // When not all agents fit, the steps and the column titles give their rows to the table.
    // Without agents there is no table: only the task and the steps.
    var first = if n == 0 { 3 } else if airy { 6 } else { 5 };
    var table, boxes = table_rows(n, rows, first - 1, width);
    let tight = !boxes && n > table;
    if tight { first = 3; table = max(min(n, rows - 4), 1); }
    var r: u8[>..] = []; muted(r);
    if tight && total > 0 { r.append(str(completed, " / ", total, "  ")); }
    if task.len > 0 { mmss(r, task_secs); }
    panel_row(out, l, r, width);

    if n == 0 && total == 0 {   // nothing to count or list yet: no empty bar and table
        panel_count = 0;
        if task.len > 0 { muted(out); out.append("No subagents yet\x1b[0m\n"); }
        out.push('\n');
        return;
    }

    // steps come from the todo list, or from the agents when there is none
    if !tight {
        let steps = if total > 0 { total } else { n };
        let made = if total > 0 { completed } else { ok + err };
        let count_text = str(made, " / ", steps);
        let bar = max(width - 9 - cols(count_text), 4);
        let filled = if steps > 0 { bar * made / steps } else { 0 };
        muted(out); out.append("Steps  "); mint(out); rep(out, "━", filled); rule(out); rep(out, "╌", bar - filled);   // two shapes, so it reads without colour
        ink(out); out.append("  "); out.append(count_text); out.append("\x1b[0m\n");
        if airy && n > 0 { out.push('\n'); }
    }

    panel_list(n, desk::agent, rows, first, table);
    var title: u8[>..] = []; title.append("AGENTS");
    if run > 0 { title.append(str(" · ", run, " running")); }
    if ok > 0 { title.append(str(" · ", ok, " done")); }
    if err > 0 {   // with their numbers: a failed agent may be outside the visible rows
        title.append(" · "); red(title); title.append(str(err, " failed ("));
        var k = 0; var named = 0;
        each_split(desk::agents, '\n') {
            if it.len > 0 {
                k++;
                if starts_with(it, "err\t") {
                    if named < 3 { title.append(str(if named > 0 { ", " } else { "" }, if k < 10 { "0" } else { "" }, k)); }
                    named++;
                }
            }
        };
        title.append(if named > 3 { ", …)" } else { ")" }); muted(title);
    }
    if wait > 0 { title.append(str(" · ", wait, " queued")); }
    if stopped > 0 { title.append(str(" · ", stopped, " stopped")); }
    if n > panel_count { title.append(str(" · ", panel_start + 1, "-", panel_start + panel_count, " of ", n)); }
    if n > 0 {
        section(out, title);
        let full = width >= 60;
        if !tight {
            muted(out); out.append(" ID  "); cell(out, "Agent", width - (if full { 36 } else { 16 })); out.append("State      ");
            if full { out.append("Time  Cost     Tools"); }
            out.append("\x1b[0m\n");
        }
        var i = 0;
        each_split(desk::agents, '\n') {
            if it.len > 0 {
                if i >= panel_start && i < panel_start + panel_count { agent_row(out, it, i, width, full); }
                i++;
            }
        };
    }
    if !boxes && n > 0 { agent_line(out, width); }
    out.push('\n');

    // what is left after the table, the blank rows around the boxes and their borders
    let room = rows - (first - 1 + panel_count) - 4;
    let wide = width >= 80;
    let cap = min(if wide { room } else { (room - 2) / 2 }, 9);
    if cap < 2 || (n == 0 && total == 0) { return; }
    var left:  u8[>..] = []; activity(left, n, cap - 1);
    var right: u8[>..] = []; checklist(right, total, cap - 1);
    let la = diff::lines_of(left); let lb = diff::lines_of(right);
    if wide {
        let lw = (width - 2) * 63 / 100; let rw = width - 2 - lw;
        box_edge(out, lw, true); out.append("  "); box_edge(out, rw, true); out.push('\n');
        for k in 0..min(max(la.len, lb.len), cap) {
            box_row(out, if k < la.len { la[k] } else { "" }, lw); out.append("  ");
            box_row(out, if k < lb.len { lb[k] } else { "" }, rw); out.push('\n');
        }
        box_edge(out, lw, false); out.append("  "); box_edge(out, rw, false); out.push('\n');
    } else {
        box_edge(out, width, true); out.push('\n');
        for k in 0..min(la.len, cap) { box_row(out, la[k], width); out.push('\n'); }
        box_edge(out, width, false); out.push('\n');
        box_edge(out, width, true); out.push('\n');
        for k in 0..min(lb.len, cap) { box_row(out, lb[k], width); out.push('\n'); }
        box_edge(out, width, false); out.push('\n');
    }
    out.push('\n');
}
fn draw_board(f: u8[>..]&, board: const u8[:], w: i64, rows: i64) {
    var row = 0;
    each_split(board, '\n') {
        if row < rows { row++; goto(f, row + panel_head, 1); f.append("  "); trunc(f, it, w - 3); f.append("\x1b[0m\x1b[K"); }
    };
}
fn draw_panel(f: u8[>..]&, left: i64, w: i64, rows: i64) {
    var lines: u8[>..] = [];
    let width = w - left - 3;
    edits_panel(lines, width, rows);
    var row = 0;
    each_split(lines, '\n') {
        if row < rows {
            row++; goto(f, row + panel_head, left + 1); rule(f); f.append("│\x1b[0m "); trunc(f, it, width); f.append(RESET);
            if left == 0 { f.append("\x1b[K"); }
        }
    };
    while row < rows { row++; goto(f, row + panel_head, left + 1); rule(f); f.append("│\x1b[0m \x1b[K"); }
}

// Focus palette from docs/tui-preview.html, with indexed fallbacks for tmux.
var branch: u8[>..];
fn surface(f: u8[>..]&) { theme::token(theme::SURFACE, f, true); }
fn tint(f: u8[>..]&) { theme::token(theme::SELECTION, f, true); }
fn ink(f: u8[>..]&) { theme::token(theme::TEXT, f); }
fn muted(f: u8[>..]&) { theme::token(theme::MUTED, f); }
// The accent of the current view: mint in Focus, mist in Minimal, lavender in Swarm.
fn mint(f: u8[>..]&) {
    if look::workspace == look::MINIMAL { theme::token(theme::ACCENT_MINIMAL, f); }
    else if look::workspace == look::SWARM { theme::token(theme::ACCENT_SWARM, f); }
    else { theme::token(theme::ACCENT_FOCUS, f); }
}
fn green(f: u8[>..]&) { theme::token(theme::SUCCESS, f); }
fn blue(f: u8[>..]&) { theme::token(theme::INFO, f); }
fn focus_header(f: u8[>..]&, w: i64) {
    var l: u8[>..] = []; var r: u8[>..] = [];
    mint(l); l.append("  \x1b[1mjgoose\x1b[22m"); muted(l); l.append("  /  "); ink(l);
    var path:  u8[>..] = []; sanitize(bn_cwd, path);
    var clean: u8[>..] = []; for c in path { if c >= 32 { clean.push(c); } }
    var b:     u8[>..] = [];
    if branch.len > 0 {
        muted(b); b.append("  ·  "); blue(b); b.append("⎇ ");
        var br: u8[>..] = []; sanitize(branch, br);
        for c in br { if c >= 32 { b.push(c); } }
    }
    // A state only when it matters: an idle window shows none.
    if busy && pk_on { amber(r); r.append("● needs an answer"); }
    else if busy { mint(r); r.append("● working"); }
    else if turn_failed { red(r); r.append("● failed"); }
    goto(f, 1, 1); theme::token(theme::RAISED, f, true);
    let room = w - cols(r) - 2;
    trunc_path(l, clean, max(room - 1 - cols(l) - cols(b), 16)); l.append(b);
    var left: u8[>..] = []; trunc_dots(left, l, room - 1);
    f.append(left); spaces(f, room - cols(left)); f.append(r); f.append("  "); f.append(RESET);
}
// The colour of the permission mode: amber when edits run without asking, blue for plan, else the accent of the view.
fn mode_paint(f: u8[>..]&) {
    if mode == 1 { amber(f); } else if mode == 2 { blue(f); } else { mint(f); }
}
// The colour of the context meter: amber from 50%, red from 80%.
fn meter_paint(f: u8[>..]&, pct: i64) {
    if pct >= 80 { red(f); } else if pct >= 50 { amber(f); } else { mint(f); }
}
// Ten cells and the percentage. Used and free cells differ in shape, so the meter also reads without colour.
fn meter(f: u8[>..]&, pct: i64) {
    let n = clamp((pct + 5) / 10, 0, 10);
    meter_paint(f, pct); rep(f, "━", n);
    rule(f); rep(f, "╌", 10 - n);
    if pct >= 50 { meter_paint(f, pct); } else { muted(f); }
    f.append(str(if pct >= 80 { " !" } else { " " }, pct, "%"));
}
// The keys that matter now in the current workspace. The panels need a window of 18 rows (see draw).
fn footer_hint(r: u8[>..]&) {
    let tall = sys::term_size() / 65536 >= 18;
    if file_popup() { r.append("tab insert file"); return; }
    if look::workspace == look::SWARM && panel_count > 0 {
        r.append(if busy { "↑↓ agent · esc interrupt" } else { "ctrl+n/p agent · ctrl+o details · ctrl+b hide" }); return;
    }
    if busy { r.append("esc interrupt"); return; }
    if look::workspace == look::QUIET { r.append("ctrl+o details · / commands"); return; }
    let shown = desk::panel_visible();
    if tall && shown && look::workspace == look::MINIMAL && desk::edits.len > 0 { r.append("ctrl+n/p file · "); }
    r.append("ctrl+o details");   // the prompt itself mentions the commands
    if !tall || (shown && look::workspace == look::MINIMAL && edits_empty()) { return; }
    r.append(if shown { " · ctrl+b hide" } else if look::workspace == look::MINIMAL { " · ctrl+b edits" } else { " · ctrl+b agents" });
}
fn focus_footer(f: u8[>..]&, w: i64, pct: i64) {
    var l: u8[>..] = []; var r: u8[>..] = [];
    surface(l); l.append("  "); tint(l); mode_paint(l);
    l.append(if mode == 1 { " accept edits " } else if mode == 2 { " plan " } else { " normal " });
    var cost: u8[>..] = []; format_flt(cost, live.cost_usd, 3);
    surface(l); muted(l); l.append("  ");
    if sig::state == sig::ON { l.append("signal  "); }   // the phone can send prompts
    let fit = w - cols(l) - cols(cost) - 6;   // what the cost and the margins leave for the model
    trunc_dots(l, short_model(), max(6, min(fit, max(w / 3, 24))));
    // A note on the right needs its own room: the context meter gives way first, then the cost.
    let aside = if note.len > 0 { min(cols(note), w - 4) + 4 } else { 0 };
    let paid = live.cost_usd > 0.0;   // a zero cost says nothing
    let cost_w = if paid { cols(cost) + 4 } else { 0 };
    if w - cols(l) >= max(42, 27 + cost_w + aside) { l.append("   context "); meter(l, pct); }
    else if w - cols(l) >= 14 + aside {   // narrow: the number alone
        l.append("   "); if pct >= 50 { meter_paint(l, pct); }
        l.append(str("ctx ", if pct >= 80 { "!" } else { "" }, pct, "%"));
    }
    muted(l);
    if paid && (aside == 0 || w - cols(l) >= cost_w + aside) { l.append(str("   $", cost)); }
    if note.len > 0 { amber(r); trunc(r, note, w - 4); }
    else {
        muted(r); footer_hint(r);
        if busy && cols(l) + cols(r) + 6 > w { r.clear(); muted(r); r.append("esc interrupt"); }   // the short hint
        while cols(l) + cols(r) + 6 > w {   // too narrow: the last key goes first
            let k = rfind(r, " · ");
            guard k > 0 else { break; }
            r.resize(k);
        }
    }
    if note.len == 0 && cols(l) + cols(r) + 6 > w { r.clear(); }
    let room = w - cols(r) - 2;
    var left: u8[>..] = []; trunc_dots(left, l, max(if r.len > 0 { room - 2 } else { room }, 1));
    f.append(left); spaces(f, room - cols(left)); f.append(r); f.append("  "); f.append(RESET);
}
// Shown above the composer until the first message: what the prompt understands besides plain text.
fn start_key(l: u8[>..]&, key: const u8[:], about: const u8[:], width: i64) {
    mint(l); l.append(key); muted(l); spaces(l, width - cols(key)); l.append(about);
}
let START_ROWS: i64 = 4;
fn start_block(f: u8[>..]&, bottom: i64, w: i64) {
    var l: u8[>..] = [];
    ink(l); l.append("\x1b[1mWhat are we working on?\x1b[22m\n\n");
    start_key(l, "@", "attach a file", 3); spaces(l, 8); start_key(l, "!", "run a shell command", 9); l.push('\n');
    start_key(l, "#", "save a memory", 3); spaces(l, 8); start_key(l, "/resume", "past sessions", 9);
    var row = bottom - START_ROWS + 1;
    each_split(l, '\n') {
        goto(f, row, 1);
        if look::workspace == look::QUIET { surface(f); }
        f.append("  "); trunc(f, it, w - 3); f.append(RESET);
        row++;
    };
}
fn focus_edge(f: u8[>..]&, w: i64, top: bool) {
    surface(f); f.append("  "); mode_paint(f); f.append(if top { "╭" } else { "╰" });
    rep(f, "─", w - 6); f.append(if top { "╮" } else { "╯" }); f.append("  "); f.append(RESET);
}

fn draw() {
    guard active;
    last_draw = ::clock();
    reveal();
    let sz = sys::term_size();
    if sz != last_size { last_size = sz; full_clear = true; }
    let h = max(sz / 65536, 8); let w = max(sz % 65536, 30);
    var f: u8[>..] = [];
    f.append("\x1b[?2026h\x1b[?25l");   // synchronized update: the terminal shows the frame at once
    if full_clear { f.append("\x1b[2J"); full_clear = false; }

    // composer rows (inner width cw)
    let focus = look::workspace == look::QUIET;
    let framed = focus || look::workspace == look::SWARM;   // Minimal keeps a bare prompt line
    let cw = if framed { w - 12 } else { w - 6 };
    var rs: i64[>..] = []; var re: i64[>..] = [];
    var col = 0; var start = 0; var crow = 0; var ccol = 0;
    for i in 0..inp.len {
        let c = inp[i];
        let ww = if c == '\n' || is_cont(c) { 0 } else { cw_at(inp, i) };
        if c != '\n' && !is_cont(c) && col + ww > cw && col > 0 { rs.push(start); re.push(i); start = i; col = 0; }
        if i == cur { crow = rs.len; ccol = col; }
        if c == '\n' { rs.push(start); re.push(i); start = i + 1; col = 0; }
        else { col += ww; }
    }
    if cur >= inp.len { crow = rs.len; ccol = col; }
    rs.push(start); re.push(inp.len);
    let nrows = rs.len;
    let shown = max(min(nrows, h / 3), 1);
    let top = clamp(crow - shown + 1, 0, nrows - shown);
    // Open tasks of the running turn, between the box and the footer. Finished ones leave the list.
    var tl: u8[>..] = []; var ntodo = 0; var open = 0;
    let panel = look::workspace >= look::MINIMAL && desk::panel_visible() && h >= 18 && (look::workspace != look::MINIMAL || !edits_empty());
    if !panel { panel_count = 0; }
    let mission = panel && look::workspace == look::SWARM;
    if busy && !pk_on && !mission {
        let room = min(6, h / 5);
        each_split(todo, '\n') { if it.len > 4 && it[0..3] != "[x]" { open++; } };
        let show = if open > room { room - 1 } else { open };
        each_split(todo, '\n') {
            if it.len > 4 && it[0..3] != "[x]" && ntodo < show {
                tl.append(if it[0..3] == "[~]" { "\x1b[1;33m  ◐ " } else { "\x1b[0m  ☐ " });
                trunc(tl, it[4..], w - 6); tl.append("\x1b[0m\n"); ntodo++;
            }
        };
        if show < open { tl.append(str("\x1b[2m  + ", open - show, " more\x1b[0m\n")); ntodo++; }
    }
    let foot_gap = if h >= 20 && !pk_on { 1 } else { 0 };   // blank row above the footer; short windows keep the row for chat
    let box_bot = h - 1 - foot_gap - ntodo;
    let box_top = box_bot - (if pk_on { pk_height(h, w) } else { shown }) - 1;
    // subagent dashboard rows sit above the box, under the status line
    var dl: u8[>..] = [];
    let ndash = if !mission && lanes.len > 0 { min(tlane::dash(lanes, w, ::clock(), dl), max(min(box_top - 4, h - 12), 0)) } else { 0 };
    let nqueue = if queued.len > 0 && !pk_on { 1 } else { 0 };   // row for queued messages, directly above the box
    let dash_top = box_top - nqueue - ndash;
    let preview = pk_on && pk_preview;
    let nstatus = if busy && !pk_on && theme::shape == 0 { tlane::status_h(h, dash_top) } else { 1 };
    let status_row = dash_top - nstatus;
    let available = max(status_row - 1, 1);
    panel_left = if panel && !mission && w >= 96 { w - clamp(w / 3, 34, 54) } else { 0 };
    panel_top = if panel && !mission && panel_left == 0 { min(clamp(desk::edits.len, 1, 6) + 2, available / 2) } else { 0 };
    panel_head = if look::workspace != 0 { 1 } else { 0 };
    // The Swarm dashboard spans the window and is as tall as its content; the chat keeps at least a third below it.
    var board: u8[>..] = [];
    if mission {
        let budget = max(available - panel_head - max(available / 3, 3), 0);
        swarm_panel(board, w - 4, budget);
        let board_rows = count(board) { c => c == '\n' };
        panel_top = min(board_rows, budget);
    }
    if panel_head > 0 { focus_header(f, w); panel_top += panel_head; }
    let t_rows = max(available - panel_top, 0);

    // transcript
    layout(if panel_left > 0 { panel_left } else { w });
    let total = vo.len;
    // A scrolled view stays on the same lines while new output arrives below it.
    if scroll > 0 && total > last_total && last_total > 0 { scroll += total - last_total; }
    last_total = total;
    scroll = clamp(scroll, 0, max(total - t_rows, 0));
    let first = max(total - t_rows - scroll, 0);
    d_first = first; d_rows = t_rows;
    for r in 0..t_rows {
        goto(f, 1 + r + panel_top, 1);
        if focus && (first + r >= total || (sel_on && in_sel(first + r))) { surface(f); spaces(f, w); f.append(RESET); goto(f, 1 + r + panel_top, 1); }
        let li = first + r;
        if li < total {
            if sel_on && in_sel(li) { sel_row(li, f); }
            else { let e = if li + 1 < total { vo[li + 1] } else { vl.len }; f.append(vl[vo[li]..e]); }
        }
        if !focus { f.append("\x1b[K"); }
    }

    // Only the banner so far: nothing was said yet. Short windows keep the space.
    if framed && !pk_on && last_kind == K_BANNER && t_rows >= START_ROWS + 4 { start_block(f, panel_top + t_rows, w); }

    if mission { draw_board(f, board, w, panel_top - panel_head); }
    else if panel { draw_panel(f, panel_left, w, (if panel_left == 0 { panel_top } else { available }) - panel_head); }

    // status / spinner line
    goto(f, status_row, 1);
    let empty_status = focus && !busy && !pk_on && scroll == 0 && tlane::done.len == 0;
    if empty_status {
        surface(f); spaces(f, w); f.append(RESET);
    } else if busy && pk_on {
        theme::paint(theme::ASKS, f); f.append("  ? Waiting for your answer\x1b[0m");
    } else if busy || preview {
        draw_step(f, status_row, nstatus, w);
    } else if scroll > 0 {
        f.append(str("\x1b[2m  ↑ scrolled ", scroll, " lines · PgDn/wheel down, or End on an empty prompt, to return\x1b[0m"));
    } else if tlane::done.len > 0 {
        f.append("  ");
        if tlane::event_ok { theme::paint(theme::DONE, f); f.append("✓ "); }
        else if tlane::ended == tlane::FAILED { theme::paint(theme::FAILED, f); f.append("✗ "); } else { f.append("\x1b[2m■ "); }
        f.append(tlane::done); f.append(RESET);
    }
    if !empty_status { f.append("\x1b[K"); }

    // dashboard rows
    var di = 0;
    each_split(dl, '\n') { if di < ndash { goto(f, dash_top + di, 1); f.append(it); f.append("\x1b[K"); di++; } };

    // queued messages: the first one, and how many there are
    if nqueue > 0 {
        let nmsg = count(queued) { c => c == 0 };
        var q: u8[>..] = [];
        if nmsg > 1 { q.append(str("⧗ ", nmsg, " queued: ")); } else { q.append("⧗ queued: "); }
        for c in queued { if c == 0 { break; } q.push(if c == '\n' { ' ' } else { c }); }
        goto(f, box_top - 1, 1);
        if framed { surface(f); }
        f.append("  "); amber(f); trunc_dots(f, q, w - 4);
        f.append("\x1b[K"); f.append(RESET);
    }

    // blank row between the input box (or the task rows) and the footer
    if foot_gap > 0 {
        goto(f, h - 1, 1);
        if framed { surface(f); spaces(f, w); f.append(RESET); } else { f.append("\x1b[K"); }
    }

    // task rows
    var ti = 0;
    each_split(tl, '\n') { if ti < ntodo { goto(f, box_bot + 1 + ti, 1); f.append(it); f.append("\x1b[K"); ti++; } };

    if pk_on {
        // clear the composer area, then draw the picker over it
        for r in box_top..h + 1 { goto(f, r, 1); f.append("\x1b[K"); }
        draw_picker(f, h, w);
        f.append("\x1b[?25l\x1b[?2026l");
        put_frame(f);
        return;
    }

    // popup above the box
    var m: u8[>..] = [];
    let nm = matches(m);
    if nm > 0 {
        pop_sel = clamp(pop_sel, 0, nm - 1);
        let info = if t_rows >= 3 { 1 } else { 0 };   // last row: position and keys
        let ph = min(nm, min(8, t_rows - info));
        let inset = if framed { 3 } else { 1 };   // puts the names under the text typed in the composer
        let ptop = clamp(pop_sel - ph + 1, 0, nm - ph);
        var i = 0;
        let files_mode = file_popup();
        each_split(m, '\n') {
            if it.len > 0 && i >= ptop && i < ptop + ph {
                let name, desc, _f = split_once(it, '\t');
                goto(f, box_top - info - ph + (i - ptop), 1);
                if focus { surface(f); }
                spaces(f, inset);
                var bg: u8[>..] = []; theme::token(if i == pop_sel { theme::SELECTION } else { theme::RAISED }, bg, true);
                f.append(bg);
                if i == pop_sel { accent(f); f.append("\x1b[1m"); } else { ink(f); }
                var row: u8[>..] = []; row.append(if i == pop_sel { " ❯ " } else { "   " });
                if files_mode { row.append("@"); }
                row.append(name);
                if !files_mode { var p = 16 - cols(name); while p > 0 { row.push(' '); p--; } row.append(RESET); row.append(bg); muted(row); row.append("  "); row.append(desc); }
                var rb: u8[>..] = []; trunc(rb, row, w - 2 * inset);
                f.append(rb); spaces(f, w - 2 * inset - vcols(rb)); f.append(RESET);
                if focus { surface(f); }
                spaces(f, inset); f.append(RESET);
            }
            i++;
        };
        if info > 0 {
            // During a turn the arrows and Tab do not reach the popup, so only the position is shown.
            var keys: u8[>..] = []; keys.append(str("   ", pop_sel + 1, "/", nm));
            if !busy { keys.append(if files_mode { " · ↑↓ select · Tab insert" } else { " · ↑↓ select · Tab complete · Enter run" }); }
            goto(f, box_top - 1, 1);
            if focus { surface(f); }
            spaces(f, inset);
            theme::token(theme::RAISED, f, true); muted(f);
            var kb: u8[>..] = []; trunc(kb, keys, w - 2 * inset);
            f.append(kb); spaces(f, w - 2 * inset - cols(kb)); f.append(RESET);
            if focus { surface(f); }
            spaces(f, inset); f.append(RESET);
        }
    }

    // box
    let bc = if mode == 2 { "\x1b[36m" } else if mode == 1 { "\x1b[35m" } else { "\x1b[38;5;244m" };
    let ls = look::style();
    let boxed = ls == look::CLASSIC || ls == look::CARDS;
    goto(f, box_top, 1);
    if framed { focus_edge(f, w, true); }
    else if boxed { f.append(bc); f.append("╭"); rep(f, "─", w - 2); f.append("╮\x1b[0m"); }
    else if ls == look::AIRY { f.append(bc); rep(f, "─", w); f.append(RESET); }
    f.append("\x1b[K");
    for r in 0..shown {
        let ri = top + r;
        goto(f, box_top + 1 + r, 1);
        if framed {
            surface(f); f.append("  "); mode_paint(f); f.append("│"); theme::token(theme::INPUT, f, true);
            f.append(if ri == 0 { " ❯ " } else { "   " });
            var content: u8[>..] = [];
            if inp.len == 0 { muted(f); trunc(content, if busy { "Enter queues a message for after this turn" } else { "Ask a question or type / for commands" }, cw); }
            else { ink(f); content.append(inp[rs[ri]..re[ri]]); }
            f.append(content); spaces(f, cw - cols(content)); muted(f); f.append(if ri == nrows - 1 { " ↵ " } else { "   " });
            surface(f); mode_paint(f); f.append("│  "); f.append(RESET); continue;
        }
        if boxed { f.append(bc); f.append("│\x1b[0m "); } else { f.append("  "); }
        if ri == 0 {
            if boxed { f.append("\x1b[1m❯\x1b[0m "); }
            else if ls == look::FOCUS { f.append("\x1b[2m❯\x1b[0m "); }
            else { if look::workspace != 0 { mode_paint(f); } else { accent(f); } f.append(if ls == look::COMPACT && look::workspace == 0 { "›" } else { "❯" }); f.append("\x1b[0m "); }
        } else { f.append("  "); }
        if inp.len == 0 {
            var ph: u8[>..] = []; trunc(ph, if busy { "Enter queues a message for after this turn" } else { PLACEHOLDER }, cw);
            f.append("\x1b[2m"); f.append(ph); f.append(RESET); spaces(f, cw - cols(ph));
        } else {
            let seg = inp[rs[ri]..re[ri]];
            f.append(seg); spaces(f, cw - cols(seg));
        }
        if boxed { f.append(" "); f.append(bc); f.append("│\x1b[0m"); } else { f.append("\x1b[K"); }
    }
    goto(f, box_bot, 1);
    if framed { focus_edge(f, w, false); }
    else if boxed { f.append(bc); f.append("╰"); rep(f, "─", w - 2); f.append("╯\x1b[0m"); }
    else if ls == look::AIRY { f.append(bc); rep(f, "─", w); f.append(RESET); }
    f.append("\x1b[K");

    // footer
    goto(f, h, 1);
    let pct = ctx_pct();
    if look::workspace != 0 { focus_footer(f, w, pct); }
    else {
        var ft: u8[>..] = [];
        ft.append("  ");
        mode_badge(ft);
        if model_label.len > 0 {   // the model in use, without the provider and vendor prefixes
            ft.append("\x1b[2m · \x1b[0m"); theme::paint(theme::FILE, ft); trunc_dots(ft, short_model(), max(w / 2 - 12, 12)); ft.append(RESET);
        }
        else { ft.append("\x1b[2m (shift+tab to cycle)\x1b[0m"); }
        let pc = if pct >= 80 { "\x1b[31m" } else if pct >= 50 { "\x1b[33m" } else { "\x1b[2m" };
        var right: u8[>..] = [];
        if note.len > 0 { right.append("\x1b[33m"); right.append(note); right.append("\x1b[0m"); }
        else {
            right.append(pc); right.append(str("◔ ", pct, "% ctx")); right.append("\x1b[0;2m · ");
            if sig::state == sig::ON { right.append("signal · "); }
            if live.cost_usd > 0.0 { var c: u8[>..] = []; format_flt(c, live.cost_usd, 3); right.append(str("$", c, " · ")); }
            let hint = if busy { "esc interrupt" }
                       else if file_popup() { "tab insert file" }
                       else { "? / for commands · ctrl+r history" };
            // narrow terminals drop the key hint first, keeping context use and cost; focus shows only the essentials
            if look::style() == look::FOCUS && !busy { right.append("/ commands"); }
            else if w - vcols(ft) - vcols(right) - cols(hint) - 2 > 0 { right.append(hint); } else { right.append("/ commands"); }
            right.append(RESET);
        }
        let gap = w - vcols(ft) - vcols(right) - 2;
        trunc(f, ft, w - 1); f.append(RESET);
        if gap > 0 { spaces(f, gap); f.append(right); }
        f.append("\x1b[K");
    }
    goto(f, box_top + 1 + crow - top, (if framed { 7 } else { 5 }) + ccol);
    // Hidden while a picker is open, and while a turn streams above an empty composer, so per-frame redraws
    // do not make it flicker. Someone typing the next message during a turn needs to see it.
    if (!busy || inp.len > 0) && !pk_on { f.append("\x1b[?25h"); }
    f.append("\x1b[?2026l");
    put_frame(f);
}

// Hint text (shortcuts) for /help.
fn hint() -> const u8[:] { return "Enter send · Alt+Enter/Ctrl+J newline · PgUp/PgDn, wheel, Shift+↑↓ scroll · / commands · @ files · Ctrl+R history · Shift+Tab mode · Esc cancel · Ctrl+D quit"; }

// Redraw at most ~30 times a second (streaming).
var last_size: i32 = 0;
fn draw_soon() { if ::clock() - last_draw >= 0.033 || sys::term_size() != last_size { draw(); } }

// ---------- terminal ----------

fn enter() {
    sys::term_raw(1);
    sys::term_write("\x1b[?1049h\x1b[?2004h\x1b[2J\x1b[6 q");   // 6 q: steady (non-blinking) bar cursor
    // Wheel and drag reports (SGR encoding): the wheel scrolls, a drag selects and copies.
    // The terminal's own selection still works with Shift (Option in iTerm2) + drag.
    var mv: u8[>..] = [];
    if ::env("JGOOSE_MOUSE", mv) && (mv == "0" || mv == "off") { mouse = false; }
    if mouse { sys::term_write("\x1b[?1002h\x1b[?1006h"); }
    var ct: u8[>..] = [];
    truecolor = ::env("COLORTERM", ct) && (ct == "truecolor" || ct == "24bit");
    theme::truecolor = truecolor;
    var nc: u8[>..] = []; no_color = ::env("NO_COLOR", nc) && nc.len > 0;
    if session_t0 == 0.0 { session_t0 = ::clock(); }
    active = true; full_clear = true; last_total = 0;
    // Nothing waits for the answer: it arrives as input (see terminal_reply), and a terminal without one stays dark.
    if !theme::chosen && !no_color && !asked_background { asked_background = true; sys::term_write("\x1b]11;?\x1b\\"); }
}
var asked_background: bool = false;

// Reads an OSC message to its end (BEL or Esc \) and takes the background colour from it.
fn terminal_reply() {
    var s: u8[>..] = [];
    loop {
        let c = sys::read_byte(ESC_WAIT);
        guard c >= 0 && s.len < 256 else { return; }
        if c == 7 { break; }
        if c == 27 { sys::read_byte(ESC_WAIT); break; }
        s.push(c as u8);
    }
    let bg = theme::background(s);
    guard bg >= 0 else { return; }
    theme::term_light = bg == 1;
    if theme::chosen || look::workspace == 0 || theme::light == theme::term_light { return; }
    theme::light = theme::term_light;
    lc_dirty = true; full_clear = true; draw();
}
fn leave() {
    guard active;
    active = false;
    if mouse { sys::term_write("\x1b[?1006l\x1b[?1002l"); }
    sys::term_write("\x1b[?2004l\x1b[0m\x1b[0 q\x1b[?25h\x1b[?1049l");   // 0 q: terminal default cursor
    sys::term_raw(0);
}

// How long a byte may follow Esc and still belong to the same key: over ssh or tmux an arrow or wheel sequence can
// arrive in two pieces, and a too short wait reads its first byte as Esc, which cancels the turn.
let ESC_WAIT: i32 = 100;

// Decodes one key, waiting up to timeout_ms.
fn read_key(timeout_ms: i32) -> i32 {
    if pasting { return paste_step(timeout_ms); }
    let b = sys::read_byte(timeout_ms);
    if b == -2 { return KEY_EOF; }
    guard b >= 0 else { return KEY_NONE; }
    guard b == 27 else { return b; }
    let b2 = sys::read_byte(ESC_WAIT);
    if b2 < 0 { return KEY_ESC; }
    if b2 == 13 || b2 == 10 { return KEY_ALT_ENTER; }
    if b2 == 'O' {
        let b3 = sys::read_byte(30);
        if b3 == 'H' { return KEY_HOME; } if b3 == 'F' { return KEY_END; }
        return KEY_NONE;
    }
    if b2 == ']' { terminal_reply(); return KEY_NONE; }
    guard b2 == '[' else { return KEY_NONE; }
    var param = 0; var p0 = -1; var fin = 0;
    let b3 = sys::read_byte(30);
    guard b3 >= 0 else { return KEY_NONE; }
    if b3 == '<' {   // CSI < btn ; x ; y (M press/drag | m release)
        var nums: i64[>..] = []; var n: i64 = 0;
        loop {
            let c = sys::read_byte(30);
            guard c >= 0 else { return KEY_NONE; }
            if c >= '0' && c <= '9' { n = n * 10 + (c - '0'); continue; }
            nums.push(n); n = 0;
            if c == ';' { continue; }
            guard (c == 'M' || c == 'm') && nums.len == 3 else { return KEY_NONE; }
            mouse_btn = nums[0]; mouse_x = nums[1]; mouse_y = nums[2]; mouse_up = c == 'm';
            if (mouse_btn & 64) != 0 && !mouse_up {
                let w = mouse_btn & 3;
                if w == 0 { return KEY_WHEEL_UP; } if w == 1 { return KEY_WHEEL_DOWN; }
                return KEY_NONE;
            }
            return KEY_MOUSE;
        }
    } else if b3 >= '0' && b3 <= '9' { param = b3 - '0'; } else if b3 == ';' { p0 = 0; } else { fin = b3; }
    while fin == 0 {
        let c = sys::read_byte(30);
        guard c >= 0 else { return KEY_NONE; }
        if c >= '0' && c <= '9' { param = param * 10 + (c - '0'); continue; }
        if c == ';' { if p0 < 0 { p0 = param; } param = 0; continue; }
        fin = c;
    }
    if (fin == 'A' || fin == 'B') && p0 == 1 && param == 2 { return if fin == 'A' { KEY_SHIFT_UP } else { KEY_SHIFT_DOWN }; }
    if fin == 'A' { return KEY_UP; } if fin == 'B' { return KEY_DOWN; }
    if fin == 'C' { return KEY_RIGHT; } if fin == 'D' { return KEY_LEFT; }
    if fin == 'H' { return KEY_HOME; } if fin == 'F' { return KEY_END; }
    if fin == 'Z' { return KEY_SHIFT_TAB; }
    if fin == 'u' && p0 == 13 { return KEY_ALT_ENTER; }  // CSI 13;2u shift+enter
    if fin == '~' {
        if param == 1 || param == 7 { return KEY_HOME; } if param == 4 || param == 8 { return KEY_END; }
        if param == 3 { return KEY_DEL; } if param == 5 { return KEY_PGUP; } if param == 6 { return KEY_PGDN; }
        if param == 200 { paste_open(); return paste_step(0); }
    }
    return KEY_NONE;
}

// Enter during a turn: keeps the message until the turn ends. Slash commands stay in the composer, because they can
// replace the conversation or the model.
fn queue_input() {
    let t = trim(inp);
    guard t.len > 0;
    note.clear();
    if t[0] == '/' { note.append("Commands can't be queued"); return; }
    queued.append(t); queued.push(0);
    clear_input();
}

// Drains pending keys during a turn. True when the user asked to cancel.
fn poll_cancel() -> bool {
    var cancel = false;
    loop {
        let k = read_key(0);
        guard k != KEY_NONE else { break; }
        if (k == KEY_ESC || k == 3) && !pasting { cancel = true; break; }
        if k == KEY_EOF { break; }
        if k == KEY_SHIFT_TAB { cycle_mode(); continue; }
        if k == 13 && !pasting && busy {
            if file_popup() && accept_popup() { continue; }
            queue_input(); continue;
        }
        edit_key(k);
    }
    draw_soon();
    return cancel;
}
