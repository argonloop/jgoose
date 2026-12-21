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

var active:     bool = false;
var busy:       bool = false;
var pasting:    bool = false;
var full_clear: bool = true;
var tr:         u8[>..];  // segments: 0x01, kind, text...
var last_kind:  u8   = 0;
var scroll:     i64  = 0; // visual lines scrolled up from the bottom
var last_total: i64  = 0; // visual line count at the previous draw (keeps a scrolled view anchored)
var mouse:      bool = true; // wheel scrolling via SGR mouse reports (JGOOSE_MOUSE=0 turns it off)
var inp:        u8[>..];  // composer text
var cur:        i64 = 0;  // byte cursor in inp
var hdr:        u8[>..];  // header text (kept for callers; the banner replaces the old bar)
var cmds:       u8[>..];  // "name\tdesc\n" lines for autocomplete
var pop_sel:    i64 = 0;
var last_draw:  f64 = 0.0;
var note:       u8[>..];  // one-shot hint override
var vl:         u8[>..];  // rendered visual lines
var vo:         i64[>..]; // start offset of each visual line in vl
var vg:         i64[>..]; // gutter columns of each visual line (the prefix a copy leaves out)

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
var mode:       u8  = 0;  // jc::MODE_* mirror (0 normal, 1 accept edits, 2 plan)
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
var paste_at: i64 = 0;
var pastes:   u8[>..];    // collapsed pastes, each followed by 0x00
var npastes:  i64 = 0;

// modal picker (ui::choose, /resume, Ctrl+R)
var pk_on:      bool = false;
var pk_title:   u8[>..];
var pk_items:   u8[>..];
var pk_sep:     u8   = '\n';
var pk_filter:  bool = false;
var pk_q:       u8[>..];
var pk_sel:     i64 = 0;
var pk_preview: i32 = 0;   // the list is /themes colours (1) or shapes (2): the status line shows the highlighted one; /ui layouts (3): the chat does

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

// ---------- transcript ----------

fn clean_push(c: u8) { if c != 1 { tr.push(c); } }
var replaying: bool = false;   // the transcript is being rebuilt from a saved session (resume, rewind)
var run_t0:    f64[>..]; // start times of the tool rows still running, oldest first
fn add(kind: u8, text: const u8[:]) {
    if kind == K_RUN && !replaying { run_t0.push(::clock()); }
    tr.push(1); tr.push(kind); last_kind = kind;
    for c in text { clean_push(c); }
}
// Like add, but keeps ANSI escapes (trusted text such as the banner).
fn add_raw(kind: u8, text: const u8[:]) {
    tr.push(1); tr.push(kind); last_kind = kind;
    for c in text { if c != 1 { tr.push(c); } }
}
fn append(kind: u8, text: const u8[:]) {
    if last_kind != kind { tr.push(1); tr.push(kind); last_kind = kind; }
    if busy { stream_bytes += text.len; }
    for c in text { clean_push(c); }
}
fn clear_transcript() { tr.clear(); run_t0.clear(); last_kind = 0; scroll = 0; full_clear = true; lc_dirty = true; }

// "0.4s", "12s", "2m 5s"
fn fmt_dur(out: u8[>..]&, d: f64) {
    if d < 10.0 { format_flt(out, max(d, 0.0), 1); out.append("s"); }
    else if d < 60.0 { out.append(str(d as i64, "s")); }
    else { let n = d as i64; out.append(str(n / 60, "m ", n % 60, "s")); }
}
// Marks the oldest still-running tool row as finished, and adds how long it took as a third field.
fn finish_tool(ok: bool) {
    var i = 0;
    while i + 1 < tr.len {
        if tr[i] == 1 && tr[i + 1] == K_RUN {
            tr[i + 1] = if ok { K_OK } else { K_FAIL };
            if run_t0.len > 0 && !replaying {
                let d = ::clock() - run_t0[0];
                var rest: f64[>..] = [];
                for k in 1..run_t0.len { rest.push(run_t0[k]); }
                run_t0.clear(); for x in rest { run_t0.push(x); }
                var j = i + 2;
                while j < tr.len && tr[j] != 1 { j++; }
                var t: u8[>..] = []; t.append(tr[0..j]); t.push(0x1f); fmt_dur(t, d); t.append(tr[j..]);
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
fn set_paint(kind: u8) {
    pbg.clear(); pfg.clear();
    if kind == K_USER { tc(pbg, false, 40, 46, 60, 236); tc(pfg, true, 170, 200, 255, 153); }          // pastel blue
    else if kind == K_THINK { tc(pbg, false, 36, 38, 46, 235); tc(pfg, true, 150, 160, 185, 146); }    // misty blue
    else if is_tool(kind) { tc(pbg, false, 52, 44, 36, 236); tc(pfg, true, 255, 200, 155, 223); }     // pastel orange
    else if kind == K_INFO { tc(pbg, false, 44, 41, 36, 235); tc(pfg, true, 235, 210, 175, 187); }     // sand
    else if kind == K_ERR { tc(pbg, false, 58, 38, 40, 236); tc(pfg, true, 255, 160, 160, 217); }     // pastel red
}
// Soft replacements for the bright ANSI colours inside painted rows.
fn soft(q: const u8[:], out: u8[>..]&) -> bool {
    if q == "\x1b[32m" { tc(out, true, 166, 227, 161, 151); return true; }   // green
    if q == "\x1b[31m" { tc(out, true, 243, 139, 168, 217); return true; }   // red
    if q == "\x1b[33m" { tc(out, true, 249, 226, 175, 223); return true; }   // yellow
    if q == "\x1b[36m" { tc(out, true, 137, 220, 235, 152); return true; }   // cyan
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
fn accent(out: u8[>..]&) { theme::paint(theme::SPINNER, out); }
fn render_banner(text: const u8[:], width: i64) {
    let st = look::cur;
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
            l.append(if st == look::AIRY { "  " } else { "" }); accent(l); l.append("jgoose "); l.append(RESET);
            l.append(str("\x1b[1m", jc::VERSION, RESET));
            let dot = if st == look::AIRY { "\x1b[2m  ·  \x1b[0m" } else { "\x1b[2m · \x1b[0m" };
            l.append(str(dot, short_model(), dot, bn_cwd));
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
    let cut = ends.len > THINK_SENTENCES;
    var a: i64 = 0; var b: i64 = text.len;
    if cut && live { a = ends[ends.len - THINK_SENTENCES - 1]; out.append("… "); }
    else if cut { b = ends[THINK_SENTENCES - 1]; }
    var sp = false;   // whitespace runs (line breaks, paragraph gaps) become one space
    for c in trim(text[a..b]) {
        if c == '\n' || c == ' ' || c == '\r' { if !sp { out.push(' '); } sp = true; } else { out.push(c); sp = false; }
    }
    if cut && !live { out.append(" …"); }
}

// Rows a streaming reasoning summary always takes, so the transcript above it does not jump.
let THINK_ROWS: i64 = 3;
fn render_seg(kind: u8, text: const u8[:], width: i64, live: bool, prev: u8 = 0, next: u8 = 0) {
    pw = width;
    let st = look::cur;
    if st == look::CLASSIC { set_paint(kind); render_body(kind, text, width, live); }
    else {
        pbg.clear(); pfg.clear();
        md::code_mode = if st == look::CARDS { 1 } else if st == look::COMPACT { 3 } else { 2 };
        md::head_rule = st == look::AIRY || st == look::FOCUS;
        render_styled(kind, text, width, live, prev, next);
        md::code_mode = 0; md::head_rule = false;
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
    let st = look::cur;
    let ind = look::indent();
    var lead: u8[>..] = []; spaces(lead, ind);
    let tw = look::text_width(width);
    if kind == K_BANNER { render_banner(text, width); return; }
    if kind == K_THINK {
        var s: u8[>..]  = []; think_summary(text, live, s);
        var a: i64[>..] = []; var b: i64[>..] = [];
        wrap_spans(s, max(tw - ind - 3, 10), a, b);
        let k0 = if live { max(a.len - THINK_ROWS, 0) } else { 0 };
        var p1: u8[>..] = []; p1.append(lead); p1.append("\x1b[2m✻\x1b[0m ");
        var p2: u8[>..] = []; p2.append(lead); p2.append("  ");
        var n = 0;
        for k in k0..a.len { emit(if n == 0 { p1[..] } else { p2[..] }, "\x1b[2;3m", s[a[k]..b[k]]); n++; }
        if n == 0 { emit(p1, "", ""); n++; }
        if live { while n < THINK_ROWS { emit("", "", ""); n++; } }
        return;
    }
    if kind == K_USER {
        var p1: u8[>..] = []; var p2: u8[>..] = [];
        if st == look::AIRY { p1.append(lead); accent(p1); p1.append("┃"); p1.append(RESET); p1.append(" "); p2.append(p1); }
        else if st == look::COMPACT { accent(p1); p1.append("›"); p1.append(RESET); p1.append(" "); p2.append("  "); }
        else if st == look::CARDS { p1.append(" "); accent(p1); p1.append("you"); p1.append(RESET); p1.append("   "); spaces(p2, 7); }
        else { p1.append(lead); p2.append(lead); }
        var first = true;
        each_split(text, '\n') { wrap_with(it, tw, p1, p2, "\x1b[1m", first); first = false; };
        if first { emit(p1, "", ""); }
        return;
    }
    if kind == K_RUN || kind == K_OK || kind == K_FAIL {
        let name, rest, _f = split_once(text, 0x1f);
        let summ, dur, _g = split_once(rest, 0x1f);
        let mc = if kind == K_OK { "\x1b[32m" } else if kind == K_FAIL { "\x1b[31m" } else { "\x1b[33m" };
        var left:  u8[>..] = [];
        var right: u8[>..] = [];
        var tail:  u8[>..] = [];   // a duration that follows the summary (compact, focus): kept when the summary is cut
        if dur.len > 0 { right.append("\x1b[2m"); right.append(dur); right.append(RESET); }
        if st == look::AIRY {
            left.append(lead); left.append(mc); left.append(if kind == K_RUN { "○" } else { "●" }); left.append(RESET); left.append(" ");
            left.append("\x1b[1m"); cap_name(left, name); left.append(RESET); left.append("  "); left.append(summ);
        } else if st == look::COMPACT {
            left.append(lead); left.append(mc); left.append(if kind == K_OK { "✓" } else if kind == K_FAIL { "✗" } else { "○" }); left.append(RESET);
            left.append(" "); left.append(name); left.append(" \x1b[2m"); left.append(summ); left.append(RESET);
            if dur.len > 0 { tail.append(str("\x1b[2m · ", dur, RESET)); right.clear(); }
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
        if st == look::FOCUS && prev != K_FAIL { return; }
        if st == look::COMPACT {
            var sm: u8[>..] = []; preview_summary(text, sm);
            var p:  u8[>..] = []; p.append(lead); p.append("  ");
            var lt: u8[>..] = []; trunc(lt, sm, max(tw - cols(p) - 1, 10));
            emit(p, if prev == K_FAIL { "\x1b[31m" } else { "\x1b[2m" }, lt);
            return;
        }
        var o: u8[>..] = [];
        diff::colorize(text, max(tw - ind - 6, 10), o);
        var p: u8[>..] = [];
        let bc = if prev == K_FAIL { "\x1b[31m" } else if prev == K_RUN { "\x1b[33m" } else { "\x1b[2m" };
        if st == look::CARDS { p.append(lead); p.append(bc); p.append("│"); p.append(RESET); p.append(" "); }
        else { p.append(lead); p.append("  "); }
        each_split(trim_end(o), '\n') { emit(p, if it.len > 0 && it[0] == 27 { "" } else { "\x1b[2m" }, it); };
        if st == look::CARDS { var e: u8[>..] = []; e.append(lead); e.append(bc); e.append("╰─"); e.append(RESET); emit("", "", e); }
        return;
    }
    if kind == K_TEXT {
        var o: u8[>..] = [];
        let lw = if st == look::CARDS { 7 } else { ind };
        md::render(text, max(tw - lw - 1, 10), o);
        var p1: u8[>..] = []; var p2: u8[>..] = [];
        if st == look::CARDS { p1.append(" "); accent(p1); p1.append("goose"); p1.append(RESET); p1.append(" "); spaces(p2, 7); }
        else { p1.append(lead); p2.append(lead); }
        var first = true;
        each_split(trim_end(o), '\n') { emit(if first { p1[..] } else { p2[..] }, "", it); first = false; };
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
        let k0 = if live { max(a.len - THINK_ROWS, 0) } else { 0 };
        var n = 0;
        for k in k0..a.len { emit(if n == 0 { "\x1b[2m✻\x1b[0m " } else { "  " }, "\x1b[2;3m", s[a[k]..b[k]]); n++; }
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
    var p1 = "  "; var style = ""; var shaded = false;
    if kind == K_USER { p1 = "\x1b[2m❯\x1b[0m "; shaded = true; }
    else if kind == K_THINK { p1 = "\x1b[2m✻\x1b[0m "; style = "\x1b[2;3m"; }
    else if kind == K_INFO { style = "\x1b[36m"; }
    else if kind == K_ERR { p1 = "\x1b[31m!\x1b[0m "; style = "\x1b[31m"; }
    var first = true;
    each_split(text, '\n') { wrap_line(it, width, p1, "  ", style, first, shaded); first = false; };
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
    if kind == K_PREV && is_tool(prev) { return 0; }
    if kind == K_INFO && prev == K_INFO { return 0; }
    let st = look::cur;
    if st == look::COMPACT { return if kind == K_USER { 1 } else { 0 }; }
    if (st == look::AIRY || st == look::FOCUS) && kind == K_USER { return 2; }
    return 1;
}
fn layout(width: i64) {
    if lc_label[..] != model_label[..] { lc_dirty = true; lc_label.clear(); lc_label.append(model_label); }
    if look::cur != lc_style || theme::color != lc_color { lc_dirty = true; lc_style = look::cur; lc_color = theme::color; }
    if width != lc_w { lc_dirty = true; }
    if !lc_dirty && tr.len == lc_trlen { return; }
    var prev: u8 = 0;
    var i = 0;
    if lc_dirty || lc_at > tr.len {
        vl.clear(); vo.clear(); vg.clear();
    } else {
        vl.resize(lc_vl); vo.resize(lc_vo); vg.resize(lc_vo); prev = lc_prev; i = lc_at;
    }
    lc_dirty = false; lc_w = width;
    var clean: u8[>..] = [];
    while i < tr.len {
        let kind = tr[i + 1];
        var j = i + 2;
        while j < tr.len && tr[j] != 1 { j++; }
        if j >= tr.len { lc_at = i; lc_vl = vl.len; lc_vo = vo.len; lc_prev = prev; }
        clean.clear();
        if kind == K_BANNER { clean.append(tr[i + 2..j]); } else { sanitize(tr[i + 2..j], clean); }
        var body = clean[..];
        if kind == K_TEXT || kind == K_THINK { body = trim(body); }
        if body.len > 0 || kind == K_USER {
            var g = gap(prev, kind);
            while g > 0 { pbg.clear(); emit("", "", ""); g--; }
            var next: u8 = if j + 1 < tr.len { tr[j + 1] } else { 0 };
            if next == K_PREV {   // output of only blanks is not drawn, so it does not count
                var k = j + 2; var vis = false;
                while k < tr.len && tr[k] != 1 { let c = tr[k]; if c != ' ' && c != '\n' && c != '\t' && c != '\r' { vis = true; } k++; }
                if !vis { next = 0; }
            }
            render_seg(kind, body, width, busy && j >= tr.len, prev, next);
            prev = kind;
        }
        i = j;
    }
    lc_trlen = tr.len;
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

// Reads a bracketed paste literally up to ESC[201~ (no byte acts as a key), neutralizes
// control bytes, and inserts it with one splice (big pastes collapse to a tag).
fn paste_read() {
    pasting = true; paste_at = cur;
    var raw: u8[>..] = [];
    let END = "\x1b[201~";
    var m = 0;   // bytes of END matched so far
    loop {
        let b = sys::read_byte(if m > 0 { 100 } else { 2000 });
        guard b >= 0 else { break; }   // timeout/EOF: end of a broken paste
        if b == END[m] { m++; if m == END.len { break; } continue; }
        if m > 0 { raw.append(END[..m]); m = 0; if b == END[0] { m = 1; continue; } }
        raw.push(b as u8);
    }
    // \r\n and \r become \n
    var nl: u8[>..] = [];
    for k in 0..raw.len { let c = raw[k]; if c == 13 { if k + 1 < raw.len && raw[k + 1] == 10 { continue; } nl.push(10); } else { nl.push(c); } }
    var body: u8[>..] = [];
    sanitize(nl, body);
    var t: u8[>..] = [];
    for c in body { if c != 0x1f { t.push(c); } }
    pasting = false;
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
    guard j < inp.len && j < cur + 1 && j < inp.len && inp[j] == '@' else { return -1; }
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
fn pick(title: const u8[:], items: const u8[:], sep: u8, filter: bool, numbered: bool) -> i64 {
    pk_on = true; pk_title.clear(); pk_title.append(title);
    pk_items.clear(); pk_items.append(items); pk_sep = sep; pk_filter = filter; pk_q.clear();
    pk_sel = if pk_preview == 1 { theme::color } else if pk_preview == 2 { theme::shape } else if pk_preview == 3 { look::cur } else { 0 };
    var result = -1;
    // A question can open while the user is typing their next message. Keys already on their way must not answer it
    // (a typed '1' would approve a command), so they go to the composer until the keyboard is quiet for a moment.
    if numbered && pk_preview == 0 {
        draw();
        loop {
            let k = read_key(SETTLE_MS);
            guard k != KEY_NONE && k != KEY_EOF else { break; }
            if k == KEY_ESC || k == 3 { pk_on = false; draw(); return -1; }
            if k != 13 { edit_key(k); }
            draw_soon();
        }
    }
    loop {
        if pk_preview == 1 { theme::color = pk_sel; } else if pk_preview == 2 { theme::shape = pk_sel; } else if pk_preview == 3 { look::cur = pk_sel; }
        draw();
        var k = KEY_NONE;
        while k == KEY_NONE { k = read_key(if pk_preview > 0 { 60 } else { 200 }); if k == KEY_NONE { draw(); } }
        var idx: i64[>..] = []; var o: i64[>..] = []; var e: i64[>..] = [];
        pk_visible(idx, o, e);
        if k == KEY_EOF || k == KEY_ESC || k == 3 { break; }
        if k == KEY_UP || k == 16 || (k == 18 && filter) { pk_sel = max(pk_sel - 1, 0); continue; }
        if k == KEY_DOWN || k == 14 || k == 9 { pk_sel = min(pk_sel + 1, max(idx.len - 1, 0)); continue; }
        if k == 13 || k == 10 { if idx.len > 0 { result = idx[clamp(pk_sel, 0, idx.len - 1)]; } break; }
        if numbered && !filter && k >= '1' && k <= '9' { let n = (k - '1') as i64; if n < idx.len { result = idx[n]; break; } continue; }
        if filter {
            if k == 127 || k == 8 { if pk_q.len > 0 { pk_q.pop(); } pk_sel = 0; continue; }
            if k >= 32 && k < 256 && k != 127 { pk_q.push(k as u8); pk_sel = 0; continue; }
        }
    }
    pk_on = false;
    draw();
    return result;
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

// Inner rows of the picker box (list rows plus the search row).
fn pk_height(h: i64) -> i64 {
    var idx: i64[>..] = []; var o: i64[>..] = []; var e: i64[>..] = [];
    pk_visible(idx, o, e);
    return max(min(idx.len, min(10, h / 2)), 1) + (if pk_filter { 1 } else { 0 });
}

fn draw_picker(f: u8[>..]&, h: i64, w: i64) -> i64 {
    var idx: i64[>..] = []; var o: i64[>..] = []; var e: i64[>..] = [];
    pk_visible(idx, o, e);
    let n = idx.len;
    pk_sel = clamp(pk_sel, 0, max(n - 1, 0));
    let extra = if pk_filter { 1 } else { 0 };
    let rows = pk_height(h) - extra;
    let top_row = h - 2 - rows - extra;
    goto(f, top_row, 1);
    var t: u8[>..] = []; t.append("╭─ "); t.append("\x1b[1m"); trunc(t, pk_title, w - 8); t.append("\x1b[0;36m ");
    let tl = min(4 + cols(pk_title), w - 4);
    f.append("\x1b[36m"); f.append(t); rep(f, "─", w - tl - 1); f.append("╮\x1b[0m\x1b[K");
    var r = top_row + 1;
    if pk_filter {
        goto(f, r, 1);
        var q: u8[>..] = []; q.append("search: "); trunc(q, pk_q, w - 14); q.append("▏");
        f.append("\x1b[36m│\x1b[0m "); f.append(q); spaces(f, w - 4 - cols(q)); f.append(" \x1b[36m│\x1b[0m");
        r++;
    }
    let first = clamp(pk_sel - rows + 1, 0, max(n - rows, 0));
    for i in 0..rows {
        goto(f, r + i, 1);
        f.append("\x1b[36m│\x1b[0m");
        let vi = first + i;
        var line: u8[>..] = [];
        if vi < n {
            let it = pk_items[o[vi]..e[vi]];
            line.append(if vi == pk_sel { " ❯ " } else { "   " });
            if !pk_filter { line.append(str(vi + 1, ". ")); }
            let a, b, has = split_once(it, '\t');
            for c in a { if c == '\n' { line.append("⏎ "); } else { line.push(c); } }
            if has { line.append("  "); for c in b { line.push(if c == '\n' { ' ' } else { c }); } }
        } else if n == 0 { line.append("   (no matches)"); }
        var sl: u8[>..] = []; sanitize(line, sl);
        var lb: u8[>..] = []; trunc(lb, sl, w - 3);
        if vi == pk_sel && vi < n { f.append("\x1b[1;36m"); } else { f.append("\x1b[0m"); }
        f.append(lb); spaces(f, w - 2 - cols(lb)); f.append("\x1b[0;36m│\x1b[0m");
    }
    goto(f, r + rows, 1);
    f.append("\x1b[36m╰"); rep(f, "─", w - 2); f.append("╯\x1b[0m\x1b[K");
    goto(f, h, 1);
    f.append("\x1b[2m  ↑↓ select · Enter confirm · Esc cancel"); if !pk_filter { f.append(" · 1-9 pick"); } f.append("\x1b[0m\x1b[K");
    return top_row;
}

// The running turn in n rows from row: the square loader with the step, the numbers and the last result beside it.
// With another shape, or when n is 1, all of it is one line behind a one-column spinner.
fn draw_step(f: u8[>..]&, row: i64, n: i64, w: i64) {
    let t = ::clock();
    var step: u8[>..] = [];
    theme::paint(theme::STEP, step); step.append("\x1b[1m"); tlane::progress(todo, step);
    step.append(if tlane::verb.len > 0 { tlane::verb[..] } else if tlane::answering { "Answering" } else { "Thinking" }); step.append(RESET);
    if tlane::what.len > 0 {
        step.append(" "); if theme::color > 0 { theme::paint(theme::FILE, step); }
        sanitize(tlane::what, step); step.append(RESET);
    }
    let nums = str((t - turn_t0) as i64, "s · ↑ ", kfmt(if live.last_input_tokens > 0 { live.last_input_tokens } else { tok_in }),
                   " ↓ ", kfmt(max(live.output_tokens - tok_out, stream_bytes / 4)), " tokens");
    var last: u8[>..] = [];
    if pk_preview > 0 {
        theme::paint(theme::DONE, last); last.append("✓ done  "); theme::paint(theme::FAILED, last); last.append("✗ failed  ");
        theme::paint(theme::ASKS, last); last.append("? asks"); last.append(RESET);
    } else if tlane::has_event(t) {
        if tlane::event_ok { theme::paint(theme::DONE, last); last.append("✓ "); } else { theme::paint(theme::FAILED, last); last.append("✗ "); }
        sanitize(tlane::event, last); last.append(RESET);
    } else { last.append("\x1b[2mesc to stop\x1b[0m"); }
    if n == 1 || theme::shape > 0 {
        var tail: u8[>..] = []; tail.append("\x1b[2m · ");
        if pk_preview > 0 || tlane::has_event(t) { tail.append(RESET); tail.append(last); } else { tail.append(nums); tail.append(" · esc to stop\x1b[0m"); }
        for r in 0..n { goto(f, row + r, 1); f.append("\x1b[K"); }
        goto(f, row + n / 2, 1); f.append("  "); theme::spin(t, f); f.append("\x1b[0m ");
        let sw = min(vcols(step), max(w - 5 - vcols(tail), 10));
        trunc(f, step, sw); f.append(RESET); trunc(f, tail, max(w - 5 - sw, 0)); f.append(RESET);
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
    let row = mouse_y - 1; let col = max(mouse_x - 1, 0);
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
    guard sel_al != sel_bl || sel_ac != sel_bc;   // a plain click copies nothing
    sel_on = true;
    var t: u8[>..] = []; sel_text(t);
    sel_on = false;
    guard t.len > 0;
    note.clear();
    if clip::copy(t) { note.append(str("copied ", t.len, " characters")); } else { note.append("no clipboard available"); }
}

fn draw() {
    guard active;
    last_draw = ::clock();
    let sz = sys::term_size();
    if sz != last_size { last_size = sz; full_clear = true; }
    let h = max(sz / 65536, 8); let w = max(sz % 65536, 30);
    var f: u8[>..] = [];
    f.append("\x1b[?2026h\x1b[?25l");   // synchronized update: the terminal shows the frame at once
    if full_clear { f.append("\x1b[2J"); full_clear = false; }

    // composer rows (inner width cw)
    let cw = w - 6;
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
    if busy && !pk_on {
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
    let box_bot = h - 1 - ntodo;
    let box_top = box_bot - (if pk_on { pk_height(h) } else { shown }) - 1;
    // subagent dashboard rows sit above the box, under the status line
    var dl: u8[>..] = [];
    let ndash = if lanes.len > 0 { min(tlane::dash(lanes, w, ::clock(), dl), max(h - 12, 0)) } else { 0 };
    let dash_top = box_top - ndash;
    // The square loader takes three rows, or one in a small window. The /themes preview keeps three, so the rows stay put.
    let preview = pk_on && (pk_preview == 1 || pk_preview == 2);
    let nstatus = if preview || (busy && !pk_on && theme::shape == 0) { tlane::status_h(h, dash_top) } else { 1 };
    let status_row = dash_top - nstatus;
    let t_rows = max(status_row - 1, 1);   // transcript rows 1..status_row-1

    // transcript
    layout(w);
    let total = vo.len;
    // A scrolled view stays on the same lines while new output arrives below it.
    if scroll > 0 && total > last_total && last_total > 0 { scroll += total - last_total; }
    last_total = total;
    scroll = clamp(scroll, 0, max(total - t_rows, 0));
    let first = max(total - t_rows - scroll, 0);
    d_first = first; d_rows = t_rows;
    for r in 0..t_rows {
        goto(f, 1 + r, 1);
        let li = first + r;
        if li < total {
            if sel_on && in_sel(li) { sel_row(li, f); }
            else { let e = if li + 1 < total { vo[li + 1] } else { vl.len }; f.append(vl[vo[li]..e]); }
        }
        f.append("\x1b[K");
    }

    // status / spinner line
    goto(f, status_row, 1);
    if busy && pk_on {
        theme::paint(theme::ASKS, f); f.append("  ? Waiting for your answer\x1b[0m");
    } else if busy || preview {
        draw_step(f, status_row, nstatus, w);
    } else if scroll > 0 {
        f.append(str("\x1b[2m  ↑ scrolled ", scroll, " lines · PgDn/wheel down, or End on an empty prompt, to return\x1b[0m"));
    } else if tlane::done.len > 0 {
        f.append("  ");
        if tlane::event_ok { theme::paint(theme::DONE, f); f.append("✓ "); } else { f.append("\x1b[2m■ "); }
        f.append(tlane::done); f.append(RESET);
    }
    f.append("\x1b[K");

    // dashboard rows
    var di = 0;
    each_split(dl, '\n') { if di < ndash { goto(f, dash_top + di, 1); f.append(it); f.append("\x1b[K"); di++; } };

    // task rows
    var ti = 0;
    each_split(tl, '\n') { if ti < ntodo { goto(f, box_bot + 1 + ti, 1); f.append(it); f.append("\x1b[K"); ti++; } };

    if pk_on {
        // clear the composer area, then draw the picker over it
        for r in box_top..h + 1 { goto(f, r, 1); f.append("\x1b[K"); }
        draw_picker(f, h, w);
        f.append("\x1b[?25l\x1b[?2026l");
        sys::term_write(f);
        return;
    }

    // popup above the box
    var m: u8[>..] = [];
    let nm = matches(m);
    if nm > 0 {
        pop_sel = clamp(pop_sel, 0, nm - 1);
        let ph = min(nm, min(8, t_rows));
        let ptop = clamp(pop_sel - ph + 1, 0, nm - ph);
        var i = 0;
        let files_mode = file_popup();
        each_split(m, '\n') {
            if it.len > 0 && i >= ptop && i < ptop + ph {
                let name, desc, _f = split_once(it, '\t');
                goto(f, box_top - ph + (i - ptop), 1);
                f.append(if i == pop_sel { "\x1b[1;36;48;5;238m" } else { "\x1b[48;5;235m" });
                var row: u8[>..] = []; row.append(if i == pop_sel { " ❯ " } else { "   " });
                if files_mode { row.append("@"); }
                row.append(name);
                if !files_mode { var p = 16 - cols(name); while p > 0 { row.push(' '); p--; } row.append("\x1b[0;2;48;5;235m  "); row.append(desc); }
                var rb: u8[>..] = []; trunc(rb, row, w);
                f.append(rb); spaces(f, w - vcols(rb)); f.append(RESET);
            }
            i++;
        };
    }

    // box
    let bc = if mode == 2 { "\x1b[36m" } else if mode == 1 { "\x1b[35m" } else { "\x1b[38;5;244m" };
    let ls = look::cur;
    let boxed = ls == look::CLASSIC || ls == look::CARDS;
    goto(f, box_top, 1);
    if boxed { f.append(bc); f.append("╭"); rep(f, "─", w - 2); f.append("╮\x1b[0m"); }
    else if ls == look::AIRY { f.append(bc); rep(f, "─", w); f.append(RESET); }
    f.append("\x1b[K");
    for r in 0..shown {
        let ri = top + r;
        goto(f, box_top + 1 + r, 1);
        if boxed { f.append(bc); f.append("│\x1b[0m "); } else { f.append("  "); }
        if ri == 0 {
            if ls == look::CLASSIC || ls == look::CARDS { f.append("\x1b[1m❯\x1b[0m "); }
            else if ls == look::FOCUS { f.append("\x1b[2m❯\x1b[0m "); }
            else { accent(f); f.append(if ls == look::COMPACT { "›" } else { "❯" }); f.append("\x1b[0m "); }
        } else { f.append("  "); }
        if inp.len == 0 {
            var ph: u8[>..] = []; trunc(ph, PLACEHOLDER, cw);
            f.append("\x1b[2m"); f.append(ph); f.append(RESET); spaces(f, cw - cols(ph));
        } else {
            let seg = inp[rs[ri]..re[ri]];
            f.append(seg); spaces(f, cw - cols(seg));
        }
        if boxed { f.append(" "); f.append(bc); f.append("│\x1b[0m"); } else { f.append("\x1b[K"); }
    }
    goto(f, box_bot, 1);
    if boxed { f.append(bc); f.append("╰"); rep(f, "─", w - 2); f.append("╯\x1b[0m"); }
    else if ls == look::AIRY { f.append(bc); rep(f, "─", w); f.append(RESET); }
    f.append("\x1b[K");

    // footer
    goto(f, h, 1);
    var ft: u8[>..] = [];
    ft.append("  ");
    mode_badge(ft);
    if model_label.len > 0 {   // the model in use, without the provider and vendor prefixes
        ft.append("\x1b[2m · \x1b[0m"); theme::paint(theme::FILE, ft); trunc(ft, short_model(), max(w / 2 - 12, 12)); ft.append(RESET);
    }
    else { ft.append("\x1b[2m (shift+tab to cycle)\x1b[0m"); }
    let win = if ctx_win > 0 { ctx_win } else { 200000 };
    let pct = if live.last_input_tokens > 0 && ctx_win > 0 { live.last_input_tokens * 100 / ctx_win } else { ctx_tokens * 100 / win };
    let pc = if pct >= 80 { "\x1b[31m" } else if pct >= 50 { "\x1b[33m" } else { "\x1b[2m" };
    var right: u8[>..] = [];
    if note.len > 0 { right.append("\x1b[33m"); right.append(note); right.append("\x1b[0m"); }
    else {
        right.append(pc); right.append(str("◔ ", pct, "% ctx")); right.append("\x1b[0;2m · ");
        if live.cost_usd > 0.0 { var c: u8[>..] = []; format_flt(c, live.cost_usd, 3); right.append(str("$", c, " · ")); }
        let hint = if busy { "esc interrupt" } else if file_popup() { "tab insert file" } else { "? / for commands · ctrl+r history" };
        // narrow terminals drop the key hint first, keeping context use and cost; focus shows only the essentials
        if look::cur == look::FOCUS && !busy { right.append("/ commands"); }
        else if w - vcols(ft) - vcols(right) - cols(hint) - 2 > 0 { right.append(hint); } else { right.append("/ commands"); }
        right.append(RESET);
    }
    let gap = w - vcols(ft) - vcols(right) - 2;
    f.append(ft);
    if gap > 0 { spaces(f, gap); f.append(right); }
    f.append("\x1b[K");

    goto(f, box_top + 1 + crow - top, 5 + ccol);
    // Show the cursor only when the user can type: hidden while a turn streams or a picker is open,
    // so per-frame redraws do not make it flicker.
    if !busy && !pk_on { f.append("\x1b[?25h"); }
    f.append("\x1b[?2026l");
    sys::term_write(f);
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
    active = true; full_clear = true; last_total = 0;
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
        if param == 200 { paste_read(); return KEY_PASTED; }
    }
    return KEY_NONE;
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
        edit_key(k);
    }
    draw_soon();
    return cancel;
}
