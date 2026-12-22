// Line diffs for edit/write tool output. OWNER: rich-render lane. Keep signatures stable.
namespace diff;
import std;
import src.markdown;

struct Op { k: u8, a: i64, b: i64 }   // k: '=', '-', '+'; a/b: old/new line index before this op

fn lines_of(s: const u8[:]) -> const u8[:][>..] {
    var r: const u8[:][>..] = [];
    if s.len == 0 { return r; }
    let body = if s[s.len - 1] == '\n' { s[..s.len - 1] } else { s };
    each_split(body, '\n') { r.push(it); };
    return r;
}

// Edit script old -> new: common prefix/suffix trimmed, LCS on the middle
// (falls back to delete-all/insert-all when the middle is too large for the table).
fn script(a: const u8[:][:], b: const u8[:][:], ops: Op[>..]&) {
    var p = 0;
    while p < a.len && p < b.len && a[p] == b[p] { p++; }
    var sa = a.len; var sb = b.len;
    while sa > p && sb > p && a[sa - 1] == b[sb - 1] { sa--; sb--; }
    for i in p { ops.push(Op { k: '=', a: i, b: i }); }
    let n = sa - p; let m = sb - p;
    if n > 0 && m > 0 && n * m <= 4000000 {
        // dp[i][j] = LCS length of a[p+i..sa] and b[p+j..sb]
        let w = m + 1;
        var dp: i32[>..] = [];
        dp.resize((n + 1) * w, 0);
        var i = n - 1;
        while i >= 0 {
            var j = m - 1;
            while j >= 0 {
                if a[p + i] == b[p + j] { dp[i * w + j] = dp[(i + 1) * w + j + 1] + 1; }
                else { dp[i * w + j] = max(dp[(i + 1) * w + j], dp[i * w + j + 1]); }
                j--;
            }
            i--;
        }
        var x = 0; var y = 0;
        while x < n || y < m {
            if x < n && y < m && a[p + x] == b[p + y] { ops.push(Op { k: '=', a: p + x, b: p + y }); x++; y++; }
            else if x < n && (y >= m || dp[(x + 1) * w + y] >= dp[x * w + y + 1]) { ops.push(Op { k: '-', a: p + x, b: p + y }); x++; }
            else { ops.push(Op { k: '+', a: p + x, b: p + y }); y++; }
        }
    } else {
        for i in n { ops.push(Op { k: '-', a: p + i, b: p }); }
        for j in m { ops.push(Op { k: '+', a: sa, b: p + j }); }
    }
    for i in a.len - sa { ops.push(Op { k: '=', a: sa + i, b: sb + i }); }
}

// Appends a compact unified diff of old -> new (with up to `context` lines of context, "@@" hunks,
// lines prefixed '+', '-', ' '), no ANSI. Used by tools to put the diff in their output.
fn unified(old: const u8[:], new: const u8[:], context: i64, out: u8[>..]&) {
    let a = lines_of(old);
    let b = lines_of(new);
    var ops: Op[>..] = [];
    script(a, b, ops);
    let ctx = max(context, 0);
    var i = 0;
    while i < ops.len {
        if ops[i].k == '=' { i++; continue; }
        // hunk: from i - ctx to the last change followed by > 2*ctx equal lines, + ctx
        let s = max(0, i - ctx);
        var e = i;      // one past the last change
        var j = i;
        while j < ops.len {
            if ops[j].k != '=' { e = j + 1; j++; continue; }
            if j - e >= 2 * ctx { break; }
            j++;
        }
        let end = min(ops.len, e + ctx);
        var ol = 0; var nl = 0;
        for k in s..end { if ops[k].k != '+' { ol++; } if ops[k].k != '-' { nl++; } }
        let os = if ol == 0 { ops[s].a } else { ops[s].a + 1 };
        let ns = if nl == 0 { ops[s].b } else { ops[s].b + 1 };
        format(out, "@@ -", os, ",", ol, " +", ns, ",", nl, " @@\n");
        for k in s..end {
            let o = ops[k];
            if o.k == '+' { out.push('+'); out.append(b[o.b]); }
            else if o.k == '-' { out.push('-'); out.append(a[o.a]); }
            else { out.push(' '); out.append(a[o.a]); }
            out.push('\n');
        }
        i = end;
    }
}

// Copies l cut to `width` display columns (tabs as 4, wide chars 2, never splits a character).
fn trunc_line(l: const u8[:], width: i64, out: u8[>..]&) {
    var col = 0;
    var i = 0;
    while i < l.len {
        let n, w = md::char_at(l, i);
        if col + w > width { break; }
        if l[i] == '\t' { out.append("    "); } else { out.append(l[i..i + n]); }
        col += w; i += n;
    }
}

// "a" or "a,b" at s[i]: the number a and where the text goes on, or -1, -1 when there is none.
fn span_at(s: const u8[:], i: i64) -> i64, i64 {
    var j: i64 = i; var n: i64 = 0;
    while j < s.len && j < i + 9 && s[j] >= '0' && s[j] <= '9' { n = n * 10 + (s[j] - '0'); j++; }
    if j == i { return -1, -1; }
    if j < s.len && s[j] == ',' {
        let from = j + 1; j = from;
        while j < s.len && s[j] >= '0' && s[j] <= '9' { j++; }
        if j == from { return -1, -1; }
    }
    return n, j;
}
// First old and new line number of a "@@ -a,b +c,d @@" header (",b" and ",d" are optional), or -1, -1 for any other line.
fn hunk_at(l: const u8[:]) -> i64, i64 {
    guard starts_with(l, "@@ -") else { return -1, -1; }
    let a, p = span_at(l, 4);
    guard a >= 0 && starts_with(l[p..], " +") else { return -1, -1; }
    let b, q = span_at(l, p + 2);
    guard b >= 0 && starts_with(l[q..], " @@") else { return -1, -1; }
    return a, b;
}

// Like colorize, with line numbers instead of the hunk headers: the old number for removed lines, the new one for the
// others. Only lines inside a hunk are numbered and coloured, so other output that starts with '-' or '+' stays plain.
// The first header is dropped, later ones become a "⋯" row.
fn numbered(text: const u8[:], width: i64, out: u8[>..]&) {
    let body = if text.len > 0 && text[text.len - 1] == '\n' { text[..text.len - 1] } else { text };
    // gutter: room for the largest number that can occur
    var most: i64 = 0; var rows: i64 = 0;
    each_split(body, '\n') { let a, b = hunk_at(it); most = max(most, max(a, b)); rows++; };
    let widest = str(most + rows);
    let gutter: i64 = widest.len;
    let w = max(width - gutter - 1, 1);
    var o: i64 = 0; var n: i64 = 0;   // next old and new line
    var inside = false; var seen = false;
    each_split(body, '\n') {
        let a, b = hunk_at(it);
        if a >= 0 {
            if seen { out.append("\x1b[2m⋯\x1b[0m\n"); }
            o = a; n = b; inside = true; seen = true;
        } else {
            let c: u8 = if it.len > 0 { it[0] } else { 0 };
            let marker = inside && c == '\\';   // "\ No newline at end of file" belongs to the hunk but is not a line
            if c != ' ' && c != '+' && c != '-' && !marker { inside = false; }   // the text after the diff
            if inside && !marker {
                let num = str(if c == '-' { o } else { n });
                out.append("\x1b[2m");
                var k = gutter - num.len;
                while k > 0 { out.push(' '); k--; }
                out.append(num); out.push(' ');
                if c == '+' { out.append("\x1b[0m\x1b[32m"); } else if c == '-' { out.append("\x1b[0m\x1b[31m"); }
                trunc_line(it, w, out);
                out.append("\x1b[0m\n");
                if c != '+' { o++; }
                if c != '-' { n++; }
            } else { trunc_line(it, max(width, 1), out); out.push('\n'); }
        }
    };
}

// Colorizes tool-output lines that look like a unified diff ('+' green, '-' red, '@@' cyan),
// truncating each to `width` columns. Appends lines ending in '\n'. Used by the TUI tool preview.
fn colorize(text: const u8[:], width: i64, out: u8[>..]&) {
    let w = max(width, 1);
    let body = if text.len > 0 && text[text.len - 1] == '\n' { text[..text.len - 1] } else { text };
    each_split(body, '\n') {
        let l = it;
        var style = "";
        if starts_with(l, "+++") || starts_with(l, "---") { style = "\x1b[1m"; }
        else if starts_with(l, "@@") { style = "\x1b[36m"; }
        else if starts_with(l, "+") { style = "\x1b[32m"; }
        else if starts_with(l, "-") { style = "\x1b[31m"; }
        out.append(style);
        trunc_line(l, w, out);
        if style.len > 0 { out.append("\x1b[0m"); }
        out.push('\n');
    };
}
