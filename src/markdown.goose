// Markdown -> ANSI terminal lines. OWNER: rich-render lane. Keep signatures stable.
namespace md;
import std;
import src.md_highlight;
import src.theme;

let RESET = "\x1b[0m";
let BOLD_ON = "\x1b[1m"; let BOLD_OFF = "\x1b[22m";
let ITAL_ON = "\x1b[3m"; let ITAL_OFF = "\x1b[23m";
let CODE_ON = "\x1b[38;5;216m"; let CODE_OFF = "\x1b[39m";
let LINK_ON = "\x1b[4;38;5;75m"; let LINK_OFF = "\x1b[24;39m";
let DIM_ON = "\x1b[2m"; let DIM_OFF = "\x1b[22m";
let BAR = "\x1b[38;5;242m";
let CODE_BG = "\x1b[48;5;235m";

// How code blocks are drawn (set by the chat layout, see src/look.goose): a box as wide as the text (0),
// a box as wide as the code (1), plain indented code under a dim language name (2), or a bar on the left (3).
var code_mode: i64 = 0;
// Underline headings with a thin rule.
var head_rule: bool = false;
// Text on the reply card: the colours of the theme's REPLY tokens and the markdown style of pi. Goes with code_mode 2.
var card: bool = false;

// On the card one escape with the attributes (such as "1;4;") and the colour of a token, else `plain`.
// One escape, because wrap() drops one for every escape that ends a style.
fn style(out: u8[>..]&, attrs: const u8[:], token: i64, plain: const u8[:]) {
    if !card { out.append(plain); return; }
    var t: u8[>..] = []; theme::token(token, t);
    out.append("\x1b["); out.append(attrs); out.append(t[2..]);
}
fn bar(out: u8[>..]&) { style(out, "", theme::REPLY_MUTED, BAR); }

// ---------- columns ----------

// Length of the ANSI escape starting at s[i] (s[i] == ESC), or 0.
fn esc_len(s: const u8[:], i: i64) -> i64 {
    if i + 1 >= s.len { return 1; }
    if s[i + 1] != '[' { return 2; }
    var j = i + 2;
    while j < s.len && !(s[j] >= 0x40 && s[j] <= 0x7E) { j++; }
    return min(j + 1, s.len) - i;
}

// Symbols below U+1F300 that terminals draw as emoji, two columns wide, without a variation selector.
// Text symbols between them, such as the check mark U+2713, stay one column wide.
fn wide_symbol(cp: i64) -> bool {
    guard cp >= 0x231A && cp <= 0x2B55 else { return false; }
    return cp <= 0x231B || (cp >= 0x23E9 && cp <= 0x23EC) || cp == 0x23F0 || cp == 0x23F3 || cp == 0x25FD || cp == 0x25FE ||
           cp == 0x2614 || cp == 0x2615 || (cp >= 0x2648 && cp <= 0x2653) || cp == 0x267F || cp == 0x2693 || cp == 0x26A1 ||
           cp == 0x26AA || cp == 0x26AB || cp == 0x26BD || cp == 0x26BE || cp == 0x26C4 || cp == 0x26C5 || cp == 0x26CE ||
           cp == 0x26D4 || cp == 0x26EA || cp == 0x26F2 || cp == 0x26F3 || cp == 0x26F5 || cp == 0x26FA || cp == 0x26FD ||
           cp == 0x2705 || cp == 0x270A || cp == 0x270B || cp == 0x2728 || cp == 0x274C || cp == 0x274E ||
           (cp >= 0x2753 && cp <= 0x2755) || cp == 0x2757 || (cp >= 0x2795 && cp <= 0x2797) || cp == 0x27B0 || cp == 0x27BF ||
           cp == 0x2B1B || cp == 0x2B1C || cp == 0x2B50 || cp == 0x2B55;
}

// Byte length and column width of the UTF-8 character at s[i].
fn char_at(s: const u8[:], i: i64) -> i64, i64 {
    let c = s[i];
    if c < 0x80 { return 1, if c == '\t' { 4 } else if c < 0x20 { 0 } else { 1 }; }
    var n = 1; var cp = 0;
    if (c & 0xE0) == 0xC0 { n = 2; cp = c & 0x1F; }
    else if (c & 0xF0) == 0xE0 { n = 3; cp = c & 0x0F; }
    else if (c & 0xF8) == 0xF0 { n = 4; cp = c & 0x07; }
    else { return 1, 1; }
    if i + n > s.len { return s.len - i, 1; }
    for k in 1..n { cp = cp * 64 + ((s[i + k] & 0x3F)); }
    var w = 1;
    if (cp >= 0x1100 && cp <= 0x115F) || (cp >= 0x2E80 && cp <= 0xA4CF) || (cp >= 0xAC00 && cp <= 0xD7A3) ||
       (cp >= 0xF900 && cp <= 0xFAFF) || (cp >= 0xFF00 && cp <= 0xFF60) || (cp >= 0xFFE0 && cp <= 0xFFE6) ||
       (cp >= 0x1F300 && cp <= 0x1FAFF) || (cp >= 0x20000 && cp <= 0x3FFFD) || wide_symbol(cp) { w = 2; }
    if (cp >= 0x0300 && cp <= 0x036F) || cp == 0x200B || cp == 0x200D || (cp >= 0xFE00 && cp <= 0xFE0F) { w = 0; }
    return n, w;
}

// Visible columns of s, skipping ANSI escapes.
fn vis_width(s: const u8[:]) -> i64 {
    var w = 0; var i = 0;
    while i < s.len {
        if s[i] == 0x1b { i += esc_len(s, i); continue; }
        let n, cw = char_at(s, i);
        w += cw; i += n;
    }
    return w;
}

// Copies s up to `width` visible columns (escapes kept, tabs expanded); "…" if cut.
fn truncate(s: const u8[:], width: i64, out: u8[>..]&) {
    if vis_width(s) <= width { expand_tabs(s, out); return; }
    var col = 0; var i = 0;
    while i < s.len {
        if s[i] == 0x1b { let n = esc_len(s, i); out.append(s[i..i + n]); i += n; continue; }
        let n, cw = char_at(s, i);
        if col + cw > width - 1 { break; }
        if s[i] == '\t' { out.append("    "); } else { out.append(s[i..i + n]); }
        col += cw; i += n;
    }
    if width >= 1 { out.append("…"); }
}

fn expand_tabs(s: const u8[:], out: u8[>..]&) {
    for c in s { if c == '\t' { out.append("    "); } else { out.push(c); } }
}

// ---------- wrapping ----------

// Wraps styled text `s` into lines of at most `width` columns. Each line starts with p1 (first) or
// p2 (continuations) and re-applies the styles active at the break. Soft mode breaks at spaces
// (collapsing runs of them), hard mode keeps every byte and breaks anywhere. `fill` pads each line
// with spaces to `width` (for backgrounds). Escapes are never split.
fn wrap(s: const u8[:], width: i64, p1: const u8[:], p2: const u8[:], hard: bool, fill: bool, out: u8[>..]&) {
    var active: u8[>..]   = [];  // SGR escapes in effect, re-applied after a break
    var starts: i64[>..<] = [];   // where each still-open escape begins in active
    var col = 0;
    let w1 = vis_width(p1);
    let w2 = vis_width(p2);
    var avail = max(width - w1, 1);
    var pw = w1;
    out.append(p1);
    fn track(e: const u8[:]) {
        guard e.len >= 3 && e[e.len - 1] == 'm' else { return; }
        if e == "\x1b[0m" || e == "\x1b[m" { active.clear(); starts.clear(); return; }
        var off = true;
        each_split(e[2..e.len - 1], ';') { if !(it == "22" || it == "23" || it == "24" || it == "29" || it == "39" || it == "49") { off = false; } };
        if off && starts.len > 0 { active.resize(starts.pop()); return; }
        starts.push(active.len); active.append(e);
    }
    fn end_line() {
        if fill { for k in max(width - pw - col, 0) { out.push(' '); } }
        out.append(RESET); out.push('\n');
    }
    fn new_line() {
        end_line();
        out.append(p2); out.append(active);
        col = 0; avail = max(width - w2, 1); pw = w2;
    }
    // emits a run of bytes, breaking inside it where it would overflow
    fn emit(t: const u8[:]) {
        var i = 0;
        while i < t.len {
            if t[i] == 0x1b { let n = esc_len(t, i); let e = t[i..i + n]; out.append(e); track(e); i += n; continue; }
            let n, cw = char_at(t, i);
            if col + cw > avail && col > 0 { new_line(); }
            if t[i] == '\t' { out.append("    "); } else { out.append(t[i..i + n]); }
            col += cw; i += n;
        }
    }
    if hard { emit(s); end_line(); return; }
    var i = 0;
    while i < s.len {
        while i < s.len && (s[i] == ' ' || s[i] == '\t') { i++; }
        guard i < s.len else { break; }
        var j = i;
        while j < s.len && s[j] != ' ' && s[j] != '\t' { j++; }
        let word = s[i..j];
        let ww = vis_width(word);
        if ww == 0 { emit(word); i = j; continue; }
        if col > 0 {
            if col + 1 + ww > avail { new_line(); } else { out.push(' '); col++; }
        }
        emit(word);
        i = j;
    }
    end_line();
}

// ---------- inline spans ----------

// Renders inline markdown of `s` into out. `base` is the surrounding style, re-applied after spans
// that reset it. Unclosed markers are kept literally (safe while streaming).
fn inline(s: const u8[:], base: const u8[:], out: u8[>..]&) {
    var i = 0;
    var bold = false; var ital = false;
    fn closes(from: i64, m: const u8[:]) -> bool { return find(s[from..], m) >= 0; }
    while i < s.len {
        let c = s[i];
        if c == '\\' && i + 1 < s.len && !ascii::is_alnum(s[i + 1]) && s[i + 1] != ' ' { out.push(s[i + 1]); i += 2; continue; }
        if c == '`' {
            var t = 1;
            while i + t < s.len && s[i + t] == '`' { t++; }
            let fence = s[i..i + t];
            let k = find(s[i + t..], fence);
            if k >= 0 {
                var body = s[i + t..i + t + k];
                if body.len >= 2 && body[0] == ' ' && body[body.len - 1] == ' ' { body = body[1..body.len - 1]; }
                style(out, "", theme::REPLY_CODE, CODE_ON); out.append(body); out.append(CODE_OFF); out.append(base);
                i += t + k + t; continue;
            }
            out.append(fence); i += t; continue;
        }
        if (c == '*' || c == '_') && i + 1 < s.len && s[i + 1] == c {
            let m = s[i..i + 2];
            if bold { out.append(BOLD_OFF); out.append(base); bold = false; i += 2; continue; }
            if i + 2 < s.len && s[i + 2] != ' ' && closes(i + 2, m) { out.append(BOLD_ON); bold = true; i += 2; continue; }
            out.append(m); i += 2; continue;
        }
        if c == '*' || (c == '_' && (i == 0 || !ascii::is_alnum(s[i - 1]))) {
            if ital && (c == '*' || i + 1 >= s.len || !ascii::is_alnum(s[i + 1])) { out.append(ITAL_OFF); out.append(base); ital = false; i++; continue; }
            if !ital && i + 1 < s.len && s[i + 1] != ' ' && closes(i + 1, s[i..i + 1]) { out.append(ITAL_ON); ital = true; i++; continue; }
            out.push(c); i++; continue;
        }
        if c == '~' && i + 1 < s.len && s[i + 1] == '~' {
            let k = find(s[i + 2..], "~~");
            if k > 0 { out.append("\x1b[9m"); out.append(s[i + 2..i + 2 + k]); out.append("\x1b[29m"); i += k + 4; continue; }
        }
        if c == '[' {
            let close = find(s[i..], "](");
            if close > 0 {
                let ue = find(s[i + close + 2..], ")");
                if ue >= 0 {
                    let label = s[i + 1..i + close];
                    let url = s[i + close + 2..i + close + 2 + ue];
                    style(out, "4;", theme::REPLY_LINK, LINK_ON); out.append(label); out.append(LINK_OFF);
                    if url != label {
                        style(out, "", theme::REPLY_MUTED, DIM_ON); out.append(" ("); out.append(url); out.append(")");
                        out.append(if card { CODE_OFF } else { DIM_OFF });
                    }
                    out.append(base);
                    i += close + 3 + ue; continue;
                }
            }
        }
        out.push(c); i++;
    }
    if bold { out.append(BOLD_OFF); }
    if ital { out.append(ITAL_OFF); }
}

// ---------- block helpers ----------

fn indent_of(l: const u8[:]) -> i64 {
    var n = 0;
    for c in l { if c == ' ' { n++; } else if c == '\t' { n += 4; } else { break; } }
    return n;
}

fn is_hr(t: const u8[:]) -> bool {
    guard t.len >= 3 else { return false; }
    let c = t[0];
    guard c == '-' || c == '*' || c == '_' else { return false; }
    var n = 0;
    for x in t { if x == c { n++; } else if x != ' ' { return false; } }
    return n >= 3;
}

// Heading level 1..6 of a trimmed line, else 0.
fn heading_level(t: const u8[:]) -> i64 {
    var n = 0;
    while n < t.len && t[n] == '#' { n++; }
    if n >= 1 && n <= 6 && (n == t.len || t[n] == ' ') { return n; }
    return 0;
}

// List marker length (including the following space) and whether it is ordered; 0 if none.
fn list_marker(t: const u8[:]) -> i64, bool {
    if t.len >= 2 && (t[0] == '-' || t[0] == '*' || t[0] == '+') && t[1] == ' ' { return 2, false; }
    var n = 0;
    while n < t.len && n < 9 && ascii::is_digit(t[n]) { n++; }
    if n > 0 && n + 1 < t.len && (t[n] == '.' || t[n] == ')') && t[n + 1] == ' ' { return n + 2, true; }
    return 0, false;
}

fn is_table_sep(t: const u8[:]) -> bool {
    guard t.len >= 3 && t[0] == '|' else { return false; }
    var dash = false;
    for c in t { if c == '-' { dash = true; } else if c != '|' && c != ':' && c != ' ' { return false; } }
    return dash;
}

// Cells of a "| a | b |" row as trimmed slices.
fn table_cells(t: const u8[:], cells: const u8[:][>..]&) {
    var body = trim(t);
    if body.len > 0 && body[0] == '|' { body = body[1..]; }
    if body.len > 0 && body[body.len - 1] == '|' { body = body[..body.len - 1]; }
    each_split(body, '|') { cells.push(trim(it)); };
}

fn render_table(rows: const u8[:][:], width: i64, out: u8[>..]&) {
    // collect cells row-major, padded to ncols
    var ncols = 0;
    for r in rows { if !is_table_sep(r) { var c: const u8[:][>..] = []; table_cells(r, c); ncols = max(ncols, c.len); } }
    guard ncols > 0 else { return; }
    var cells: const u8[:][>..] = [];
    var nrows = 0;
    for r in rows {
        if is_table_sep(r) { continue; }
        var c: const u8[:][>..] = [];
        table_cells(r, c);
        for k in ncols { cells.push(if k < c.len { c[k] } else { "" }); }
        nrows++;
    }
    var widths: i64[>..] = [];
    widths.resize(ncols, 1);
    for ri in nrows {
        for k in ncols {
            var tmp: u8[>..] = [];
            inline(cells[ri * ncols + k], "", tmp);
            widths[k] = max(widths[k], vis_width(tmp));
        }
    }
    // shrink the widest columns until the row fits: cols + " │ " separators
    let budget = width - 3 * (ncols - 1);
    loop {
        var total = 0;
        for w in widths { total += w; }
        guard total > budget else { break; }
        let wi = max_by(widths) { it };
        guard widths[wi] > 3 else { break; }
        widths[wi]--;
    }
    for ri in nrows {
        let base = if ri == 0 { BOLD_ON } else { "" };
        // Every cell wraps to its column. The lines of all cells of the row are in buf: line i is buf[starts[i]..ends[i]],
        // and the lines of cell k are first[k]..first[k + 1].
        var buf:    u8[>..]  = [];
        var starts: i64[>..] = [];
        var ends:   i64[>..] = [];
        var first:  i64[>..] = [];
        for k in ncols {
            var tmp: u8[>..] = [];
            tmp.append(base);
            inline(cells[ri * ncols + k], base, tmp);
            first.push(starts.len);
            let at = buf.len;
            wrap(tmp, widths[k], "", "", vis_width(tmp) <= widths[k], false, buf);   // a cell that fits keeps its spaces
            var s = at;
            for j in at..buf.len { if buf[j] == '\n' { starts.push(s); ends.push(j); s = j + 1; } }
        }
        first.push(starts.len);
        var height: i64 = 1;
        for k in ncols { height = max(height, first[k + 1] - first[k]); }
        for r in height {
            var line: u8[>..] = [];
            for k in ncols {
                if k > 0 { bar(line); line.append(" │ "); line.append(RESET); }
                var part: u8[>..] = [];
                let li = first[k] + r;
                if li < first[k + 1] { part.append(buf[starts[li]..ends[li]]); }
                line.append(part);
                line.append(RESET);
                if k + 1 < ncols { for p in widths[k] - vis_width(part) { line.push(' '); } }
            }
            // only a table with too many columns for the window is still cut here
            var fit: u8[>..] = [];
            truncate(line, width, fit);
            out.append(fit); out.append(RESET); out.push('\n');
        }
        if ri == 0 {
            bar(out);
            var used = 0;
            for k in ncols {
                if k > 0 { out.append("─┼─"); used += 3; }
                for p in widths[k] { if used < width { out.append("─"); used++; } }
            }
            out.append(RESET); out.push('\n');
        }
    }
}

// ---------- render ----------

// Renders markdown `text` wrapped to `width` columns. Appends lines to out, each ending in '\n',
// with ANSI styling (no prefix/indent: the caller adds the transcript gutter).
// Must be safe on partial text (called repeatedly while streaming; unclosed ``` = still a code block).
fn render(text: const u8[:], width: i64, out: u8[>..]&) {
    let W = max(width, 8);
    // drop a UTF-8 sequence cut off at the end of a streaming chunk
    var tlen = text.len;
    var back = 0;
    while back < 3 && tlen - back - 1 >= 0 && (text[tlen - back - 1] & 0xC0) == 0x80 { back++; }
    if tlen - back - 1 >= 0 {
        let lead = text[tlen - back - 1];
        let need = if (lead & 0xE0) == 0xC0 { 2 } else if (lead & 0xF0) == 0xE0 { 3 } else if (lead & 0xF8) == 0xF0 { 4 } else { 1 };
        if need > back + 1 { tlen = tlen - back - 1; }
    }
    var lines: const u8[:][>..] = [];
    each_split(text[..tlen], '\n') { lines.push(it); };
    if lines.len > 0 && lines[lines.len - 1].len == 0 { lines.resize(lines.len - 1); }
    var in_code = false;
    var fence_ch: u8 = '`';
    var fence_n = 0;
    var lang: u8[>..] = [];
    var hst = hl::State { .. };
    var blank = true;          // previous output line was blank (collapse runs)
    var i = 0;
    var CW = W;                // width of the open code box

    fn code_top(l: const u8[:]) {
        if card { bar(out); truncate(str("```", l), CW, out); out.append(RESET); out.push('\n'); return; }
        if code_mode == 3 { return; }
        if code_mode == 2 {
            if l.len > 0 { out.append("  "); out.append(DIM_ON); truncate(l, max(CW - 2, 1), out); out.append(RESET); out.push('\n'); }
            return;
        }
        var t: u8[>..] = [];
        t.append(BAR); t.append("╭─");
        var used = 2;
        if l.len > 0 { t.append(" "); t.append(RESET); t.append(DIM_ON); t.append(l); t.append(RESET); t.append(BAR); t.append(" "); used += 2 + vis_width(l); }
        while used < CW { t.append("─"); used++; }
        t.append(RESET);
        truncate(t, CW, out); out.push('\n');
    }
    fn code_bottom() {
        if card { bar(out); out.append("```"); out.append(RESET); out.push('\n'); return; }
        if code_mode >= 2 { return; }
        out.append(BAR); out.append("╰");
        for k in CW - 1 { out.append("─"); }
        out.append(RESET); out.push('\n');
    }

    while i < lines.len {
        let raw = lines[i];
        let t = trim(raw);
        if in_code {
            // closing fence: same char, at least as long, nothing else
            var n = 0;
            while n < t.len && t[n] == fence_ch { n++; }
            if n >= fence_n && n == t.len && indent_of(raw) < 4 { code_bottom(); in_code = false; blank = false; i++; continue; }
            var h: u8[>..] = [];
            if code_mode < 2 { h.append(CODE_BG); }
            hl::line(raw, lang, hst, h);
            var p: u8[>..] = [];
            if code_mode == 2 { p.append("  "); }
            else if code_mode == 3 { p.append(BAR); p.append("│ "); p.append(RESET); }
            else { p.append(BAR); p.append("│"); p.append(RESET); p.append(CODE_BG); p.append(" "); }
            wrap(h, CW, p, p, true, code_mode < 2, out);
            i++; continue;
        }
        if t.len >= 3 && (starts_with(t, "```") || starts_with(t, "~~~")) && indent_of(raw) < 4 {
            fence_ch = t[0];
            fence_n = 0;
            while fence_n < t.len && t[fence_n] == fence_ch { fence_n++; }
            let info = trim(t[fence_n..]);
            var le = 0;
            while le < info.len && info[le] != ' ' && info[le] != '{' { le++; }
            lang.clear(); lang.append(info[..le]);
            hst = hl::State { .. };
            in_code = true;
            CW = W;
            if code_mode == 1 {   // as wide as the longest code line, or the language name
                var widest = vis_width(lang) + 4;
                var k = i + 1;
                while k < lines.len {
                    let kt = trim(lines[k]);
                    var n = 0;
                    while n < kt.len && kt[n] == fence_ch { n++; }
                    if n >= fence_n && n == kt.len && indent_of(lines[k]) < 4 { break; }
                    var x: u8[>..] = []; expand_tabs(lines[k], x);
                    widest = max(widest, vis_width(x));
                    k++;
                }
                CW = clamp(widest + 3, 8, W);
            }
            code_top(lang);
            blank = false; i++; continue;
        }
        if t.len == 0 {
            if !blank { out.push('\n'); blank = true; }
            i++; continue;
        }
        blank = false;
        let hlev = heading_level(t);
        if hlev > 0 {
            let body = trim(t[hlev..]);
            var b = body;
            while b.len > 0 && b[b.len - 1] == '#' { b = trim_end(b[..b.len - 1]); }
            var st: u8[>..] = [];
            style(st, if hlev == 1 { "1;4;" } else { "1;" }, theme::REPLY_ACCENT,
                  if hlev == 1 { "\x1b[1;4;38;5;213m" } else if hlev == 2 { "\x1b[1;38;5;117m" } else if hlev == 3 { "\x1b[1;38;5;222m" } else { "\x1b[1;38;5;250m" });
            var s: u8[>..] = [];
            s.append(st);
            if card && hlev >= 3 { s.append(t[..hlev]); s.push(' '); }   // the lower levels share one style, so they keep their marks
            inline(b, st, s);
            wrap(s, W, "", "", false, false, out);
            if head_rule {
                out.append(BAR);
                for k in min(vis_width(s), W) { out.append("─"); }
                out.append(RESET); out.push('\n');
            }
            i++; continue;
        }
        if is_hr(t) {
            bar(out);
            for k in if card { min(W, 80) } else { W } { out.append("─"); }
            out.append(RESET); out.push('\n');
            i++; continue;
        }
        if t[0] == '>' {
            var q = t; var depth = 0;
            while q.len > 0 && q[0] == '>' { depth++; q = trim_start(q[1..]); }
            var p: u8[>..] = [];
            for d in depth { bar(p); p.append(if card { "│ " } else { "▌ " }); p.append(RESET); }
            var st: u8[>..] = []; style(st, "3;", theme::REPLY_MUTED, "\x1b[3;38;5;250m");
            var s:  u8[>..] = [];
            s.append(st);
            inline(q, st, s);
            wrap(s, W, p, p, false, false, out);
            i++; continue;
        }
        if t[0] == '|' {
            // a table needs a separator row as its second line; while streaming, a lone header row
            // is shown as a table too once the next line starts with '|'
            var j = i;
            while j < lines.len && trim(lines[j]).len > 0 && trim(lines[j])[0] == '|' { j++; }
            if j - i >= 2 && is_table_sep(trim(lines[i + 1])) {
                var rows: const u8[:][>..] = [];
                for k in i..j { rows.push(trim(lines[k])); }
                render_table(rows, W, out);
                i = j; continue;
            }
        }
        let mlen, ordered = list_marker(t);
        if mlen > 0 {
            let ind = min(indent_of(raw), W / 2);
            var body = t[mlen..];
            var p1: u8[>..] = [];
            for k in ind { p1.push(' '); }
            var mark_w = 2;
            fn mark(m: const u8[:]) { style(p1, "", theme::REPLY_ACCENT, "\x1b[38;5;117m"); p1.append(m); p1.append(RESET); }
            if ordered { mark(t[..mlen - 1]); p1.push(' '); mark_w = mlen; }
            else if starts_with(body, "[ ] ") { mark("☐ "); body = body[4..]; }
            else if starts_with(body, "[x] ") || starts_with(body, "[X] ") { p1.append("\x1b[38;5;114m☑ "); p1.append(RESET); body = body[4..]; }
            else { mark(if (ind / 2) % 2 == 0 { "•" } else { "◦" }); p1.push(' '); }
            var p2: u8[>..] = [];
            for k in ind + mark_w { p2.push(' '); }
            var s: u8[>..] = [];
            inline(body, "", s);
            wrap(s, W, p1, p2, false, false, out);
            i++; continue;
        }
        // paragraph line (indented continuation of a list item keeps its indent)
        let ind = min(indent_of(raw), W / 2);
        var p: u8[>..] = [];
        for k in ind { p.push(' '); }
        var s: u8[>..] = [];
        inline(t, "", s);
        wrap(s, W, p, p, false, false, out);
        i++;
    }
    if in_code { code_bottom(); }
}
