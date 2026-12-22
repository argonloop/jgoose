// Unit tests for src/markdown.goose, src/md_highlight.goose, src/diff.goose.
import std;
import os;
import src.markdown;
import src.md_highlight;
import src.diff;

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

fn main() {
    // ---- md::esc_len ----
    check(md::esc_len("\x1b[31mX", 0) == 5, "esc_len CSI");
    check(md::esc_len("\x1b", 0) == 1, "esc_len lone ESC");
    check(md::esc_len("\x1b7x", 0) == 2, "esc_len 2-byte");
    check(md::esc_len("a\x1b[12", 1) == 4, "esc_len unterminated clamps");
    // ---- md::char_at ----
    { let n, w = md::char_at("a", 0); check(n == 1 && w == 1, "char_at ascii"); }
    { let n, w = md::char_at("\t", 0); check(n == 1 && w == 4, "char_at tab"); }
    { let n, w = md::char_at("\x07", 0); check(n == 1 && w == 0, "char_at control"); }
    { let n, w = md::char_at("é", 0); check(n == 2 && w == 1, "char_at 2-byte"); }
    { let n, w = md::char_at("日", 0); check(n == 3 && w == 2, "char_at CJK"); }
    { let n, w = md::char_at("🦆", 0); check(n == 4 && w == 2, "char_at emoji"); }
    for m in ["✅", "❌", "⭐", "⚡"] { check(md::vis_width(m) == 2, str("emoji symbol is two columns wide: ", m)); }
    for m in ["✓", "✗", "❯", "■", "⧗"] { check(md::vis_width(m) == 1, str("text symbol is one column wide: ", m)); }
    { let n, w = md::char_at("\xcc\x81", 0); check(n == 2 && w == 0, "char_at combining"); }
    { let n, w = md::char_at("\xe6\x97", 0); check(n == 2 && w == 1, "char_at truncated seq"); }
    { let n, w = md::char_at("\x80", 0); check(n == 1 && w == 1, "char_at stray continuation"); }
    // ---- md::vis_width ----
    check(md::vis_width("") == 0 && md::vis_width("abc") == 3, "vis_width ascii");
    check(md::vis_width("\x1b[1mab\x1b[0m日") == 4, "vis_width skips escapes");
    // ---- md::truncate / expand_tabs ----
    { var o: u8[>..] = []; md::truncate("a\tb", 10, o); check(o[..] == "a    b", "truncate fits expands tabs"); }
    { var o: u8[>..] = []; md::truncate("abcdef", 4, o); check(o[..] == "abc…", "truncate cut adds ellipsis"); }
    { var o: u8[>..] = []; md::truncate("日本語", 4, o); check(o[..] == "日…", "truncate wide char not split"); }
    { var o: u8[>..] = []; md::truncate("\x1b[1mabcdef", 3, o); check(o[..] == "\x1b[1mab…", "truncate keeps escapes"); }
    { var o: u8[>..] = []; md::truncate("abc", 0, o); check(o.len == 0, "truncate width 0"); }
    { var o: u8[>..] = []; md::expand_tabs("\tx\t", o); check(o[..] == "    x    ", "expand_tabs"); }
    // ---- md::wrap ----
    { var o: u8[>..] = []; md::wrap("aa bb cc", 5, "", "", false, false, o); check(strip(o)[..] == "aa bb\ncc\n", "wrap soft"); }
    { var o: u8[>..] = []; md::wrap("aa   bb", 20, "> ", "  ", false, false, o); check(strip(o)[..] == "> aa bb\n", "wrap collapses spaces + prefix"); }
    { var o: u8[>..] = []; md::wrap("abcdefgh", 3, "", "", true, false, o); check(strip(o)[..] == "abc\ndef\ngh\n", "wrap hard"); }
    { var o: u8[>..] = []; md::wrap("ab", 5, "", "", true, true, o); check(strip(o)[..] == "ab   \n", "wrap fill pads"); }
    { var o: u8[>..] = []; md::wrap("abcdefghij", 4, "", "", false, false, o); check(strip(o)[..] == "abcd\nefgh\nij\n", "wrap long word breaks"); }
    { var o: u8[>..] = []; md::wrap("\x1b[1maa bb\x1b[22m", 3, "", "", false, false, o);
        var l2: u8[>..] = []; var k = 0; each_split(o, '\n') { if k == 1 { l2.append(it); } k++; };
        check(starts_with(l2, "\x1b[1m"), "wrap re-applies active style"); }
    { var o: u8[>..] = []; md::wrap("", 5, "", "", false, false, o); check(strip(o)[..] == "\n", "wrap empty"); }
    // ---- md::inline ----
    { var o: u8[>..] = []; md::inline("**b**", "", o); check(o[..] == "\x1b[1mb\x1b[22m", "inline bold"); }
    { var o: u8[>..] = []; md::inline("*i*", "", o); check(o[..] == "\x1b[3mi\x1b[23m", "inline italic"); }
    { var o: u8[>..] = []; md::inline("snake_case_name", "", o); check(o[..] == "snake_case_name", "inline intraword _ literal"); }
    { var o: u8[>..] = []; md::inline("`a*b`", "", o); check(strip(o)[..] == "a*b" && find(o, "\x1b[38;5;216m") >= 0, "inline code"); }
    { var o: u8[>..] = []; md::inline("`` a`b ``", "", o); check(strip(o)[..] == "a`b", "inline double backtick code"); }
    { var o: u8[>..] = []; md::inline("`open", "", o); check(o[..] == "`open", "inline unclosed code literal"); }
    { var o: u8[>..] = []; md::inline("**open", "", o); check(o[..] == "**open", "inline unclosed bold literal"); }
    { var o: u8[>..] = []; md::inline("\\*x\\*", "", o); check(o[..] == "*x*", "inline escapes"); }
    { var o: u8[>..] = []; md::inline("~~s~~", "", o); check(o[..] == "\x1b[9ms\x1b[29m", "inline strike"); }
    { var o: u8[>..] = []; md::inline("[t](http://u)", "", o); check(strip(o)[..] == "t (http://u)", "inline link"); }
    { var o: u8[>..] = []; md::inline("[http://u](http://u)", "", o); check(strip(o)[..] == "http://u", "inline link same label"); }
    { var o: u8[>..] = []; md::inline("a [b] c", "", o); check(o[..] == "a [b] c", "inline bracket literal"); }
    { var o: u8[>..] = []; md::inline("2 * 3", "", o); check(o[..] == "2 * 3", "inline lone star"); }
    // ---- block helpers ----
    check(md::indent_of("  \tx") == 6 && md::indent_of("x") == 0, "indent_of");
    check(md::is_hr("---") && md::is_hr("* * *") && !md::is_hr("--") && !md::is_hr("-a-"), "is_hr");
    check(md::heading_level("# a") == 1 && md::heading_level("###") == 3 && md::heading_level("#a") == 0 && md::heading_level("####### a") == 0, "heading_level");
    { let n, o = md::list_marker("- x"); check(n == 2 && !o, "list_marker bullet"); }
    { let n, o = md::list_marker("12. x"); check(n == 4 && o, "list_marker ordered"); }
    { let n, o = md::list_marker("3) x"); check(n == 3 && o, "list_marker paren"); }
    { let n, _o = md::list_marker("-x"); check(n == 0, "list_marker none"); }
    check(md::is_table_sep("|---|:-:|") && !md::is_table_sep("| a |") && !md::is_table_sep("|||"), "is_table_sep");
    { var c: const u8[:][>..] = []; md::table_cells("| a | b c |", c); check(c.len == 2 && c[0] == "a" && c[1] == "b c", "table_cells"); }
    { var o: u8[>..] = []; md::render_table(["| a | bb |", "|---|---|", "| ccc | d |"], 40, o);
        let s = strip(o);
        check(nlines(s) == 3 && starts_with(s, "a   │ bb\n") && find(s, "ccc │ d") >= 0, "render_table layout"); }
    { var o: u8[>..] = []; md::render_table(["| aaaaaaaaaa | bbbbbbbbbb |", "|-|-|"], 12, o); check(maxw(o) <= 12, "render_table fits width"); }
    { var o: u8[>..] = []; md::render_table(["| File | Reason |", "|---|---|", "| ui.goose | strips leading spaces |"], 20, o);
        let s = strip(o);
        check(nlines(s) == 5 && maxw(o) <= 20 && find(s, "…") < 0 && find(s, "ui.goose │ strips\n         │ leading\n         │ spaces\n") >= 0,
              str("render_table wraps long cells:\n", s)); }
    { var o: u8[>..] = []; md::render_table(["| Code | N |", "|---|---|", "| `a   b` | x |"], 40, o); check(find(strip(o), "a   b") >= 0, "a table cell that fits keeps the spaces in its code"); }
    { var o: u8[>..] = []; md::render_table(["| S | N |", "|---|---|", "| ✅ | a |", "| x | b |"], 40, o);
        let s = strip(o);
        check(find(s, "✅ │ a\n") >= 0 && find(s, "x  │ b\n") >= 0, str("render_table aligns emoji cells:\n", s)); }
    // ---- md::render ----
    { var o: u8[>..] = []; md::render("# Hi", 20, o); check(strip(o)[..] == "Hi\n", "render heading"); }
    { var o: u8[>..] = []; md::render("a\n\n\n\nb", 20, o); check(strip(o)[..] == "a\n\nb\n", "render collapses blanks"); }
    { var o: u8[>..] = []; md::render("- x\n- y", 20, o); check(strip(o)[..] == "• x\n• y\n", "render bullets"); }
    { var o: u8[>..] = []; md::render("1. x", 20, o); check(strip(o)[..] == "1. x\n", "render ordered"); }
    { var o: u8[>..] = []; md::render("- [ ] t\n- [x] d", 20, o); check(strip(o)[..] == "☐ t\n☑ d\n", "render tasks"); }
    { var o: u8[>..] = []; md::render("> q", 20, o); check(strip(o)[..] == "▌ q\n", "render quote"); }
    { var o: u8[>..] = []; md::render("---", 10, o); check(strip(o)[..] == "──────────\n", "render hr"); }
    { var o: u8[>..] = []; md::render("```py\nx = 1\n```\nafter", 20, o);
        let s = strip(o);
        check(nlines(s) == 4 && find(s, "py") >= 0 && find(s, "│ x = 1") >= 0 && find(s, "after") >= 0 && maxw(o) <= 20, "render code block"); }
    { var o: u8[>..] = []; md::render("```\nopen", 20, o); check(find(strip(o), "╰") >= 0, "render unclosed fence closes box"); }
    { var o: u8[>..] = []; md::render("~~~~\n```\n~~~~", 20, o); check(find(strip(o), "│ ```") >= 0, "render fence char must match"); }
    { var o: u8[>..] = []; md::render("ab\xe6\x97", 20, o); check(strip(o)[..] == "ab\n", "render drops cut UTF-8 tail"); }
    { var o: u8[>..] = []; md::render("é", 20, o); check(strip(o)[..] == "é\n", "render keeps complete UTF-8 tail"); }
    { var o: u8[>..] = []; md::render("| a |\n|---|\n| b |", 20, o); check(find(strip(o), "─") >= 0, "render table"); }
    { var o: u8[>..] = []; md::render("", 20, o); check(o.len == 0, "render empty"); }
    { var o: u8[>..] = []; md::render("word ", 2, o); check(maxw(o) <= 8, "render min width 8"); }

    // ---- hl ----
    check(hl::lang_id("Python") == hl::L_PY && hl::lang_id("tsx") == hl::L_JS && hl::lang_id("rs") == hl::L_RUST && hl::lang_id("golang") == hl::L_GO
        && hl::lang_id("bash") == hl::L_SH && hl::lang_id("json") == hl::L_JSON && hl::lang_id("goose") == hl::L_GOOSE && hl::lang_id("c++") == hl::L_C
        && hl::lang_id("") == hl::L_NONE && hl::lang_id("cobol") == hl::L_NONE, "lang_id");
    check(hl::is_kw(hl::L_PY, "def") && !hl::is_kw(hl::L_PY, "fn") && hl::is_kw(hl::L_RUST, "fn") && hl::is_kw(hl::L_JSON, "null") && !hl::is_kw(hl::L_NONE, "if"), "is_kw");
    check(hl::is_ident('a') && hl::is_ident('_') && hl::is_ident(0xC3) && !hl::is_ident('('), "is_ident");
    { var st = hl::State { .. }; var o: u8[>..] = []; hl::line("x = 1", "", st, o); check(o[..] == "x = 1", "hl none passthrough"); }
    { var st = hl::State { .. }; var o: u8[>..] = []; hl::line("def f(): # c", "py", st, o);
        check(strip(o)[..] == "def f(): # c" && starts_with(o, str(hl::KW, "def")) && find(o, str(hl::FN, "f")) >= 0 && find(o, str(hl::COM, "# c")) >= 0, "hl py kw/fn/comment"); }
    { var st = hl::State { .. }; var o: u8[>..] = []; hl::line("let s = \"a\\\"b\"; 42", "rs", st, o);
        check(find(o, str(hl::STR, "\"a\\\"b\"")) >= 0 && find(o, str(hl::NUM, "42")) >= 0, "hl string escape + number"); }
    { var st = hl::State { .. }; var o: u8[>..] = []; hl::line("x1 = Foo", "py", st, o); check(find(o, hl::NUM) < 0 && find(o, str(hl::TYP, "Foo")) >= 0, "hl digit in ident, type"); }
    { var st = hl::State { .. }; var o: u8[>..] = []; hl::line("{\"k\": true}", "json", st, o);
        check(find(o, str(hl::TYP, "\"k\"")) >= 0 && find(o, str(hl::KW, "true")) >= 0, "hl json key"); }
    { var st = hl::State { .. };
        var o: u8[>..] = []; hl::line("a /* b", "c", st, o); check(st.in_block, "hl block comment opens");
        var o2: u8[>..] = []; hl::line("c */ int", "c", st, o2); check(!st.in_block && starts_with(o2, str(hl::COM, "c */")) && find(o2, str(hl::KW, "int")) >= 0, "hl block comment closes"); }
    { var st = hl::State { .. };
        var o: u8[>..] = []; hl::line("s = \"\"\"doc", "py", st, o); check(st.in_triple, "hl triple opens");
        var o2: u8[>..] = []; hl::line("end\"\"\" x", "py", st, o2); check(!st.in_triple && starts_with(o2, str(hl::STR, "end\"\"\"")), "hl triple closes"); }
    { var st = hl::State { .. }; var o: u8[>..] = []; hl::line("echo $HOME ${X}", "sh", st, o);
        check(find(o, str(hl::TYP, "$HOME")) >= 0 && find(o, str(hl::TYP, "${X}")) >= 0, "hl sh vars"); }
    { var st = hl::State { .. }; var o: u8[>..] = []; hl::line("'a'", "rs", st, o); check(find(o, hl::STR) < 0, "hl rust lifetime quote not string"); }

    // ---- diff ----
    { let l = diff::lines_of("a\nb\n"); check(l.len == 2 && l[1] == "b", "lines_of trailing nl"); }
    { let l = diff::lines_of(""); check(l.len == 0, "lines_of empty"); }
    { let l = diff::lines_of("a\n\nb"); check(l.len == 3 && l[1] == "", "lines_of blank middle"); }
    { var ops: diff::Op[>..] = []; diff::script(["a", "b", "c"], ["a", "x", "c"], ops);
        var k: u8[>..] = []; for o in ops { k.push(o.k); }
        check(k[..] == "=-+=", "script replace middle"); }
    { var ops: diff::Op[>..] = []; diff::script(["a", "b", "c", "d"], ["b", "d", "e"], ops);
        var k: u8[>..] = []; for o in ops { k.push(o.k); }
        var n_eq = 0; for o in ops { if o.k == '=' { n_eq++; } }
        check(n_eq == 2 && ops.len == 5, "script LCS"); }
    { var ops: diff::Op[>..] = []; diff::script([], ["a"], ops); check(ops.len == 1 && ops[0].k == '+' && ops[0].b == 0, "script insert into empty"); }
    { var o: u8[>..] = []; diff::unified("a\nb\nc\n", "a\nB\nc\n", 1, o); check(o[..] == "@@ -1,3 +1,3 @@\n a\n-b\n+B\n c\n", "unified replace"); }
    { var o: u8[>..] = []; diff::unified("a\nb\n", "a\nb\n", 3, o); check(o.len == 0, "unified identical empty"); }
    { var o: u8[>..] = []; diff::unified("", "x\n", 3, o); check(o[..] == "@@ -0,0 +1,1 @@\n+x\n", "unified new file"); }
    { var o: u8[>..] = []; diff::unified("a\nb\n", "a\n", 0, o); check(o[..] == "@@ -2,1 +1,0 @@\n-b\n", "unified delete ctx 0"); }
    { var o: u8[>..] = []; diff::unified("1\n2\n3\n4\n5\n6\n7\n8\n9\n", "x\n2\n3\n4\n5\n6\n7\n8\ny\n", 1, o);
        check(count(o) { c => c == '@' } == 8, "unified two hunks"); }
    { var o: u8[>..] = []; diff::trunc_line("abcdef", 3, o); check(o[..] == "abc", "trunc_line"); }
    { var o: u8[>..] = []; diff::trunc_line("a\tb", 4, o); check(o[..] == "a", "trunc_line tab"); }
    { var o: u8[>..] = []; diff::trunc_line("日本語", 4, o); check(md::vis_width(o) <= 4, "trunc_line wide chars"); }
    { var o: u8[>..] = []; diff::colorize("+++ f\n@@ x\n+a\n-b\n c\n", 80, o);
        check(o[..] == "\x1b[1m+++ f\x1b[0m\n\x1b[36m@@ x\x1b[0m\n\x1b[32m+a\x1b[0m\n\x1b[31m-b\x1b[0m\n c\n", "colorize"); }
    // ---- diff::numbered ----
    { var o: u8[>..] = []; diff::numbered("@@ -9,2 +9,3 @@\n a\n-b\n+B\n+c\n", 40, o);
        let s = strip(o);
        check(s[..] == " 9  a\n10 -b\n10 +B\n11 +c\n", str("numbered: old and new line numbers, aligned:\n", s));
        check(find(o, "\x1b[31m-b") >= 0 && find(o, "\x1b[32m+B") >= 0, "numbered: removed and added lines are coloured"); }
    { var o: u8[>..] = []; diff::numbered("@@ -1,1 +1,1 @@\n-x\n+y\n@@ -8,1 +8,1 @@\n-p\n+q\n", 40, o);
        let s = strip(o);
        check(s[..] == " 1 -x\n 1 +y\n⋯\n 8 -p\n 8 +q\n", str("numbered: a later hunk starts with a separator:\n", s)); }
    { var o: u8[>..] = []; diff::numbered("@@ -1 +1 @@\n-x\n\\ No newline at end of file\n+y\n", 40, o);
        let s = strip(o);
        check(s[..] == "1 -x\n\\ No newline at end of file\n1 +y\n", str("numbered: a no-newline marker does not end the hunk:\n", s)); }
    { var o: u8[>..] = []; diff::numbered("@@ -1 +2 invalid\n+ item\n", 40, o);
        check(o[..] == "@@ -1 +2 invalid\n+ item\n", "numbered: an incomplete hunk header is ordinary text"); }
    { let a, b = diff::hunk_at("@@ -3,4 +5,6 @@ fn f()"); let c, d = diff::hunk_at("@@ -1, +2 @@"); check(a == 3 && b == 5 && c == -1 && d == -1, "hunk_at"); }
    { var o: u8[>..] = []; diff::numbered("-rw-r--r-- a\n+ item\n", 40, o);
        check(o[..] == "-rw-r--r-- a\n+ item\n", "numbered: output that is not a diff stays plain"); }
    { var o: u8[>..] = []; diff::numbered("created 3 bytes\n@@ -0,0 +1,1 @@\n+x\n... (9 lines, 80 bytes)\n", 40, o);
        let s = strip(o);
        check(s[..] == "created 3 bytes\n1 +x\n... (9 lines, 80 bytes)\n", str("numbered: text around the diff has no number:\n", s)); }
    { var o: u8[>..] = []; diff::numbered("@@ -1,1 +1,1 @@\n+a very long added line here\n", 12, o); check(maxw(o) <= 12, "numbered fits width"); }

    if fails == 0 { print("ALL PASS"); } else { print(fails, " FAILED"); exit(1); }
}
