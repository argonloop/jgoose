// TUI state and rendering: transcript, composer, header, popup, key decoding.
// OWNER: tui-window lane. Imported by ui (routing) and tui (event loop); imports neither.
namespace tv;
import std;
import os;
import src.sys;

// Transcript segment kinds.
let K_USER: u8 = 1; let K_TEXT: u8 = 2; let K_THINK: u8 = 3;
let K_RUN: u8 = 4; let K_OK: u8 = 5; let K_FAIL: u8 = 6; let K_PREV: u8 = 7;
let K_INFO: u8 = 8; let K_ERR: u8 = 9;

// Keys above the byte range.
let KEY_NONE: i32 = -1; let KEY_EOF: i32 = -2;
let KEY_UP: i32 = 1000; let KEY_DOWN: i32 = 1001; let KEY_LEFT: i32 = 1002; let KEY_RIGHT: i32 = 1003;
let KEY_HOME: i32 = 1004; let KEY_END: i32 = 1005; let KEY_DEL: i32 = 1006;
let KEY_PGUP: i32 = 1007; let KEY_PGDN: i32 = 1008; let KEY_ESC: i32 = 1009; let KEY_ALT_ENTER: i32 = 1010;
let KEY_SHIFT_TAB: i32 = 1011;

let RESET = "\x1b[0m";

var active: bool = false;
var busy: bool = false;
var pasting: bool = false;
var full_clear: bool = true;
var tr: u8[>..];          // segments: 0x01, kind, text...
var last_kind: u8 = 0;
var scroll: i64 = 0;      // visual lines scrolled up from the bottom
var inp: u8[>..];         // composer text
var cur: i64 = 0;         // byte cursor in inp
var hdr: u8[>..];         // header text
var cmds: u8[>..];        // "name\tdesc\n" lines for autocomplete
var pop_sel: i64 = 0;
var last_draw: f64 = 0.0;
var spin: i64 = 0;
var note: u8[>..];         // one-shot hint override
var vl: u8[>..];          // rendered visual lines
var vo: i64[>..];         // start offset of each visual line in vl

fn is_cont(c: u8) -> bool { return (c & 0xC0) == 0x80; }
fn cols(s: const u8[:]) -> i64 { var n = 0; for c in s { if !is_cont(c) { n++; } } return n; }

// Append s cut to at most n columns.
fn trunc(out: u8[>..]&, s: const u8[:], n: i64) {
    var k = 0;
    for c in s { if !is_cont(c) { guard k < n else { break; } k++; } out.push(c); }
}

fn set_header(s: const u8[:]) { hdr.clear(); hdr.append(s); }
fn set_cmds(s: const u8[:]) { cmds.clear(); cmds.append(s); }

// ---------- transcript ----------

fn clean_push(c: u8) {
    if c == '\t' { tr.append("    "); }
    else if c == '\n' || c >= 32 || c >= 128 { if c != 127 { tr.push(c); } }
}
fn add(kind: u8, text: const u8[:]) {
    tr.push(1); tr.push(kind); last_kind = kind;
    for c in text { clean_push(c); }
}
fn append(kind: u8, text: const u8[:]) {
    if last_kind != kind { tr.push(1); tr.push(kind); last_kind = kind; }
    for c in text { clean_push(c); }
}
fn clear_transcript() { tr.clear(); last_kind = 0; scroll = 0; full_clear = true; }

// Marks the oldest still-running tool row as finished.
fn finish_tool(ok: bool) {
    var i = 0;
    while i + 1 < tr.len {
        if tr[i] == 1 && tr[i + 1] == K_RUN { tr[i + 1] = if ok { K_OK } else { K_FAIL }; return; }
        i++;
    }
}

fn is_tool(k: u8) -> bool { return k == K_RUN || k == K_OK || k == K_FAIL || k == K_PREV; }

fn emit(prefix: const u8[:], style: const u8[:], body: const u8[:]) {
    vo.push(vl.len); vl.append(prefix); vl.append(style); vl.append(body); vl.append(RESET);
}

// Word-wraps one logical line into visual lines of `width` columns after a 2-column prefix.
fn wrap_line(ln: const u8[:], width: i64, p1: const u8[:], p2: const u8[:], style: const u8[:], first: bool) {
    let avail = max(width - 2, 10);
    var first_row = first;
    if ln.len == 0 { emit(if first_row { p1 } else { p2 }, style, ""); return; }
    var pos = 0;
    while pos < ln.len {
        var i = pos; var c = 0; var sp = -1;
        while i < ln.len {
            if !is_cont(ln[i]) { guard c < avail else { break; } c++; }
            if ln[i] == ' ' { sp = i; }
            i++;
        }
        var end = i; var next = i;
        if i < ln.len && sp > pos { end = sp; next = sp + 1; }
        emit(if first_row { p1 } else { p2 }, style, ln[pos..end]);
        first_row = false;
        pos = next;
    }
}

fn render_seg(kind: u8, text: const u8[:], width: i64) {
    if kind == K_RUN || kind == K_OK || kind == K_FAIL {
        let mark = if kind == K_OK { "\x1b[32m✓\x1b[0m " } else if kind == K_FAIL { "\x1b[31m✗\x1b[0m " } else { "\x1b[33m⋯\x1b[0m " };
        let name, summ, _f = split_once(text, '\t');
        var b: u8[>..] = [];
        b.append("\x1b[1m"); trunc(b, name, width - 4); b.append("\x1b[0;2m  ");
        trunc(b, summ, max(width - 6 - cols(name), 0));
        emit(str("  ", mark), "", b);
        return;
    }
    if kind == K_PREV {
        each_split(text, '\n') { var b: u8[>..] = []; trunc(b, it, max(width - 6, 0)); emit("\x1b[2m    │ ", "\x1b[2m", b); };
        return;
    }
    var p1 = "  "; var style = "";
    if kind == K_USER { p1 = "\x1b[1;36m❯\x1b[0m "; style = "\x1b[1m"; }
    else if kind == K_THINK { style = "\x1b[2;3m"; }
    else if kind == K_INFO { style = "\x1b[36m"; }
    else if kind == K_ERR { p1 = "\x1b[31m!\x1b[0m "; style = "\x1b[31m"; }
    var first = true;
    each_split(text, '\n') { wrap_line(it, width, p1, "  ", style, first); first = false; };
}

fn layout(width: i64) {
    vl.clear(); vo.clear();
    var prev: u8 = 0;
    var i = 0;
    while i < tr.len {
        // tr[i] == 1, tr[i+1] == kind
        let kind = tr[i + 1];
        var j = i + 2;
        while j < tr.len && tr[j] != 1 { j++; }
        var body = tr[i + 2..j];
        // assistant text: drop leading/trailing blank lines
        if kind == K_TEXT || kind == K_THINK { body = trim(body); }
        if body.len > 0 || kind == K_USER {
            let sep = prev != 0 && !(is_tool(kind) && is_tool(prev)) && !(kind == K_INFO && prev == K_INFO);
            if sep { emit("", "", ""); }
            render_seg(kind, body, width);
            prev = kind;
        }
        i = j;
    }
}

// ---------- composer ----------

fn insert(c: u8) { insert_at(inp, cur, c); cur++; }
fn insert_str(s: const u8[:]) { for c in s { insert(c); } }
fn del_range(a: i64, b: i64) { var n = b - a; while n > 0 { remove_at(inp, a); n--; } if cur > a { cur = max(a, cur - (b - a)); } }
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
    if k == KEY_PGDN { scroll = max(scroll - page(), 0); return true; }
    if k == 12 { full_clear = true; return true; }
    return false;
}

// ---------- autocomplete ----------

// True when the composer holds a bare "/word" being typed.
fn popup_query() -> bool {
    guard inp.len > 0 && inp[0] == '/' else { return false; }
    for c in inp { if c == ' ' || c == '\n' { return false; } }
    return true;
}
// Fills out with matching "name\tdesc\n" lines.
fn matches(out: u8[>..]&) -> i64 {
    var n = 0;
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

// ---------- drawing ----------

fn goto(f: u8[>..]&, row: i64, col: i64) { f.append(str("\x1b[", row, ";", col, "H")); }

fn draw() {
    guard active;
    last_draw = ::clock();
    let sz = sys::term_size();
    let h = max(sz / 65536, 6); let w = max(sz % 65536, 20);
    var f: u8[>..] = [];
    f.append("\x1b[?25l");
    if full_clear { f.append("\x1b[2J"); full_clear = false; }

    // header
    goto(f, 1, 1); f.append("\x1b[7m ");
    var hb: u8[>..] = []; trunc(hb, hdr, w - 2); f.append(hb);
    var fill = w - 1 - cols(hb); while fill > 0 { f.push(0x20); fill--; }
    f.append(RESET);

    // composer rows
    let cw = w - 2;
    var rs: i64[>..] = []; var re: i64[>..] = [];
    var col = 0; var start = 0; var crow = 0; var ccol = 0;
    for i in 0..inp.len {
        let c = inp[i];
        if c != '\n' && !is_cont(c) && col >= cw { rs.push(start); re.push(i); start = i; col = 0; }
        if i == cur { crow = rs.len; ccol = col; }
        if c == '\n' { rs.push(start); re.push(i); start = i + 1; col = 0; }
        else if !is_cont(c) { col++; }
    }
    if cur >= inp.len { crow = rs.len; ccol = col; }
    rs.push(start); re.push(inp.len);
    let nrows = rs.len;
    let shown = min(nrows, min(8, h - 4));
    let top = clamp(crow - shown + 1, 0, nrows - shown);
    let comp_row = h - shown;          // first composer row; hint on row h
    let rule_row = comp_row - 1;
    let t_rows = rule_row - 2;         // transcript rows 2..rule_row-1

    // transcript
    layout(w);
    let total = vo.len;
    scroll = clamp(scroll, 0, max(total - t_rows, 0));
    let first = max(total - t_rows - scroll, 0);
    for r in 0..t_rows {
        goto(f, 2 + r, 1);
        let li = first + r;
        if li < total { let e = if li + 1 < total { vo[li + 1] } else { vl.len }; f.append(vl[vo[li]..e]); }
        f.append("\x1b[K");
    }

    // popup over the bottom of the transcript
    var m: u8[>..] = [];
    let nm = matches(m);
    if nm > 0 {
        pop_sel = clamp(pop_sel, 0, nm - 1);
        let ph = min(nm, min(8, t_rows));
        let ptop = clamp(pop_sel - ph + 1, 0, nm - ph);
        var i = 0;
        each_split(m, '\n') {
            if it.len > 0 && i >= ptop && i < ptop + ph {
                let name, desc, _f = split_once(it, '\t');
                goto(f, rule_row - ph + (i - ptop), 1);
                f.append(if i == pop_sel { "\x1b[7m" } else { "\x1b[48;5;236m" });
                var row: u8[>..] = []; row.append("  "); row.append(name);
                var p = 16 - cols(name); while p > 0 { row.push(' '); p--; }
                row.append("  "); row.append(desc);
                var rb: u8[>..] = []; trunc(rb, row, w);
                f.append(rb); var q = w - cols(rb); while q > 0 { f.push(' '); q--; }
                f.append(RESET);
            }
            i++;
        };
    }

    // rule with status
    goto(f, rule_row, 1);
    var rl: u8[>..] = [];
    if busy {
        let frames = ["⠋", "⠙", "⠹", "⠸", "⠼", "⠴", "⠦", "⠧", "⠇", "⠏"];
        spin = (::clock() * 10.0) as i64;
        rl.append(str("─ ", frames[spin % 10], " working · Esc to cancel "));
    } else if scroll > 0 {
        rl.append(str("─ scrolled ", scroll, " lines · PgDn to return "));
    } else { rl.append("─"); }
    var rb: u8[>..] = []; trunc(rb, rl, w);
    var rest = w - cols(rb);
    f.append("\x1b[2m"); f.append(rb); while rest > 0 { f.append("─"); rest--; } f.append(RESET);

    // composer
    for r in 0..shown {
        let ri = top + r;
        goto(f, comp_row + r, 1);
        if ri == 0 { f.append("\x1b[1;32m❯\x1b[0m "); } else { f.append("  "); }
        f.append(inp[rs[ri]..re[ri]]);
        f.append("\x1b[K");
    }
    goto(f, h, 1);
    var hn: u8[>..] = [];
    trunc(hn, if note.len > 0 { note[..] } else if busy { "Esc/Ctrl+C cancel · type ahead, send when the turn ends" } else { hint() }, w - 1);
    f.append("\x1b[2m "); f.append(hn); f.append("\x1b[0m\x1b[K");
    goto(f, crow - top + comp_row, 3 + ccol);
    f.append("\x1b[?25h");
    sys::term_write(f);
}

// Hint text shown as an info line on start.
fn hint() -> const u8[:] { return "Enter send · Alt+Enter/Ctrl+J newline · PgUp/PgDn scroll · / commands · Esc cancel · Ctrl+D quit"; }

// Redraw at most ~30 times a second (streaming).
fn draw_soon() { if ::clock() - last_draw >= 0.033 { draw(); } }

// ---------- terminal ----------

fn enter() {
    sys::term_raw(1);
    sys::term_write("\x1b[?1049h\x1b[?2004h\x1b[2J");
    active = true; full_clear = true;
}
fn leave() {
    guard active;
    active = false;
    sys::term_write("\x1b[?2004l\x1b[0m\x1b[?25h\x1b[?1049l");
    sys::term_raw(0);
}

// Decodes one key, waiting up to timeout_ms.
fn read_key(timeout_ms: i32) -> i32 {
    let b = sys::read_byte(timeout_ms);
    if b == -2 { return KEY_EOF; }
    guard b >= 0 else { return KEY_NONE; }
    guard b == 27 else { return b; }
    let b2 = sys::read_byte(30);
    if b2 < 0 { return KEY_ESC; }
    if b2 == 13 || b2 == 10 { return KEY_ALT_ENTER; }
    if b2 == 'O' {
        let b3 = sys::read_byte(30);
        if b3 == 'H' { return KEY_HOME; } if b3 == 'F' { return KEY_END; }
        return KEY_NONE;
    }
    guard b2 == '[' else { return KEY_NONE; }
    var param = 0; var p0 = -1; var fin = 0;
    loop {
        let c = sys::read_byte(30);
        guard c >= 0 else { return KEY_NONE; }
        if c >= '0' && c <= '9' { param = param * 10 + (c - '0'); continue; }
        if c == ';' { if p0 < 0 { p0 = param; } param = 0; continue; }
        fin = c; break;
    }
    if fin == 'A' { return KEY_UP; } if fin == 'B' { return KEY_DOWN; }
    if fin == 'C' { return KEY_RIGHT; } if fin == 'D' { return KEY_LEFT; }
    if fin == 'H' { return KEY_HOME; } if fin == 'F' { return KEY_END; }
    if fin == 'Z' { return KEY_SHIFT_TAB; }
    if fin == 'u' && p0 == 13 { return KEY_ALT_ENTER; }  // CSI 13;2u shift+enter
    if fin == '~' {
        if param == 1 || param == 7 { return KEY_HOME; } if param == 4 || param == 8 { return KEY_END; }
        if param == 3 { return KEY_DEL; } if param == 5 { return KEY_PGUP; } if param == 6 { return KEY_PGDN; }
        if param == 200 { pasting = true; } if param == 201 { pasting = false; }
    }
    return KEY_NONE;
}

// Drains pending keys during a turn. True when the user asked to cancel.
fn poll_cancel() -> bool {
    var cancel = false;
    loop {
        let k = read_key(0);
        guard k != KEY_NONE else { break; }
        if k == KEY_ESC || k == 3 { cancel = true; break; }
        if k == KEY_EOF { break; }
        edit_key(k);
    }
    draw_soon();
    return cancel;
}
