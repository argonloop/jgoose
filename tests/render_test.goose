import std;
import os;
import src.markdown;
import src.diff;
import src.tui_view;

var fails = 0;
fn check(ok: bool, what: const u8[:]) { if !ok { print("FAIL ", what); fails++; } else { print("ok   ", what); } }

// widest visible line of rendered output
fn max_width(s: const u8[:]) -> i64 {
    var w = 0;
    each_split(s, '\n') { w = max(w, md::vis_width(it)); };
    return w;
}
fn count_lines(s: const u8[:], pre: const u8[:]) -> i64 {
    var n = 0;
    each_split(s, '\n') { if starts_with(it, pre) { n++; } };
    return n;
}
fn strip(s: const u8[:], out: u8[>..]&) {
    var i = 0;
    while i < s.len { if s[i] == 0x1b { i += md::esc_len(s, i); } else { out.push(s[i]); i++; } }
}

let SAMPLE = """
# Title with `code`

Some **bold** text, *italic* text, a [link](https://example.com/a/very/long/path) and `inline code`. This sentence is deliberately long so that it has to wrap across several lines of the narrow terminal width used here. Ünïcödé wörds and 日本語のテキスト wrap too.

## Lists
- first item that is quite long and must wrap with a hanging indent under the bullet marker
- second
  - nested item
1. one
2. two with **bold** inside
- [ ] todo
- [x] done

> a quote that is long enough to wrap over more than one line of output text here

---

| Name | Value | Notes |
|------|------:|-------|
| alpha | 1 | short |
| beta | 22 | a much longer note that will not fit in the column |

```python
def hello(name):  # greet
    return "hi " + name * 42
```

```rust
fn main() { let x = 5; println!("{}", x); } // a very long rust line that has to be wrapped by the box renderer
```

```goose
fn f(a: i64) -> i64 { return a + 1; }
```

```json
{"key": [1, true, null]}
```

""";

fn main() {
    let W = 50;
    var out: u8[>..] = [];
    md::render(SAMPLE, W, out);
    ::write_stdout(out);
    var plain: u8[>..] = [];
    strip(out, plain);

    check(max_width(out) <= W, str("no line wider than ", W, " (max ", max_width(out), ")"));
    check(find(plain, "# Title") < 0 && find(plain, "Title with code") >= 0, "heading # and backticks stripped");
    check(find(out, "\x1b[1m") >= 0 && find(plain, "**") < 0, "bold rendered, ** removed");
    check(find(plain, "*italic*") < 0 && find(out, "\x1b[3m") >= 0, "italic rendered");
    check(find(plain, "link") >= 0 && find(plain, "(https://example.com") >= 0 && find(out, "\x1b[4;") >= 0, "link underlined + url");
    check(find(plain, "```") < 0, "fences removed");
    check(count_lines(plain, "╭─") == 4 && count_lines(plain, "╰─") == 4, "4 code boxes opened and closed");
    check(find(plain, "─ python ") >= 0 && find(plain, "─ rust ") >= 0, "language labels");
    check(find(out, "\x1b[38;5;176mdef") >= 0 && find(out, "\x1b[38;5;176mfn") >= 0, "keywords highlighted");
    check(find(out, "\x1b[3;38;5;244m# greet") >= 0, "python comment highlighted");
    check(find(out, "\x1b[38;5;215m42") >= 0, "number highlighted");
    check(find(out, "\x1b[48;5;235m") >= 0, "code background");
    check(find(plain, "• first") >= 0 && find(plain, "1. one") >= 0 && find(plain, "☐ todo") >= 0, "list markers");
    check(find(plain, "\n  a hanging indent") >= 0, "hanging indent");
    check(find(plain, "▌ a quote") >= 0 && count_lines(plain, "▌") >= 2, "quote bar on every wrapped line");
    check(find(plain, "─┼─") >= 0 && find(plain, "| Name") < 0, "table rendered");
    check(find(plain, "alpha │") >= 0 || find(plain, "alpha  ") >= 0, "table cells aligned");
    check(find(plain, "日本語") >= 0, "utf8 preserved");

    // every escape complete: no ESC at the end of a line without its final byte
    var bad = false;
    each_split(out, '\n') { if it.len > 0 && md::vis_width(it) < 0 { bad = true; } };
    check(!bad, "escapes intact");

    // streaming: unclosed fence is still a code block, every prefix renders without overflow
    var s1: u8[>..] = [];
    md::render("text\n```sh\necho $HOME\nls -la", W, s1);
    var p1: u8[>..] = []; strip(s1, p1);
    check(find(p1, "│ echo $HOME") >= 0 && find(p1, "╰") >= 0 && find(p1, "```") < 0, "unclosed fence = code block");
    var okp = true;
    var k = 0;
    while k <= SAMPLE.len {
        var o: u8[>..] = [];
        md::render(SAMPLE[..k], 30, o);
        if max_width(o) > 30 { okp = false; print("overflow at prefix ", k); each_split(o, '\n') { if md::vis_width(it) > 30 { print(md::vis_width(it), " ", it); } }; break; }
        k += 7;
    }
    check(okp, "every streaming prefix fits width 30");
    var tiny: u8[>..] = [];
    md::render("**unclosed bold and `tick", 20, tiny);
    var tp: u8[>..] = []; strip(tiny, tp);
    check(find(tp, "**unclosed") >= 0 && find(tp, "`tick") >= 0, "unclosed inline markers kept literal");

    // diffs
    let old = "a\nb\nc\nd\ne\nf\ng\nh\ni\nj\nk\nl\n";
    let new = "a\nB\nc\nd\ne\nf\ng\nh\ni\nJ\nJ2\nk\nl\nm\n";
    var d: u8[>..] = [];
    diff::unified(old, new, 2, d);
    ::write_stdout(d);
    var plus = 0; var minus = 0; var hunks = 0;
    each_split(d, '\n') { if starts_with(it, "@@") { hunks++; } else if starts_with(it, "+") { plus++; } else if starts_with(it, "-") { minus++; } };
    check(plus == 4 && minus == 2, str("+/- counts (", plus, "/", minus, ")"));
    check(hunks == 2, str("two hunks (", hunks, ")"));
    check(starts_with(d, "@@ -1,4 +1,4 @@\n a\n-b\n+B\n c\n d\n"), "first hunk exact");
    var same: u8[>..] = [];
    diff::unified("x\ny\n", "x\ny\n", 3, same);
    check(same.len == 0, "identical -> empty diff");
    var fresh: u8[>..] = [];
    diff::unified("", "one\ntwo\n", 3, fresh);
    check(fresh == "@@ -0,0 +1,2 @@\n+one\n+two\n", "new file diff");
    var c: u8[>..] = [];
    diff::colorize(str(d, "+a very long added line here\n"), 12, c);
    ::write_stdout(c);
    check(find(c, "\x1b[32m+B") >= 0 && find(c, "\x1b[31m-b") >= 0 && find(c, "\x1b[36m@@") >= 0, "colorize colors");
    check(max_width(c) <= 12, "colorize truncates to width");

    // F14: transcript layout cost with a big transcript (per-frame relayout)
    for n in 0..8000 {
        tv::add(tv::K_USER, str("question number ", n, " about something"));
        tv::add(tv::K_TEXT, "Some **bold** answer with `code` and a list:\n- one\n- two\n\n```sh\necho hi\n```\n");
    }
    let t0 = ::clock(); tv::layout(100); let t1 = ::clock();
    tv::append(tv::K_TEXT, " more"); tv::layout(100); let t2 = ::clock();
    tv::layout(100); let t3 = ::clock();
    print(str("layout full ", ((t1 - t0) * 1000.0) as i64, "ms, after append ", ((t2 - t1) * 1000.0) as i64, "ms, unchanged ", ((t3 - t2) * 1000.0) as i64, "ms, lines ", tv::vo.len));
    check(t3 - t2 < 0.002 && t2 - t1 < 0.005, "cached layout is cheap");
    var inc: u8[>..] = []; inc.append(tv::vl); let incn = tv::vo.len;
    tv::lc_dirty = true; tv::layout(100);
    check(inc[..] == tv::vl[..] && incn == tv::vo.len, "incremental layout == full relayout");
    tv::layout(25);
    check(tv::vo.len > incn, "resize relayouts at new width");

    // C1 / ESC neutralized, widths
    var sn: u8[>..] = [];
    tv::sanitize("a\x1b[2Jb\xc2\x9bc\x9bd\te\x07", sn);
    check(sn == "a[2Jbc\xEF\xBF\xBDd    e", str("sanitize controls (", sn, ")"));
    check(tv::cols("日本") == 4 && tv::cols("e\xcc\x81") == 1 && tv::cols("🦆x") == 3, "display widths");
    var tb: u8[>..] = []; tv::trunc(tb, "ab日本", 3);
    check(tb == "ab", "trunc never splits a wide char");
    tv::clear_transcript();
    tv::add(tv::K_INFO, "x\xc2\x85y\x1b]0;pwn\x07");
    tv::layout(80);
    check(find(tv::vl, "\xc2\x85") < 0 && find(tv::vl, "\x1b]") < 0, "transcript has no C1/OSC");
    tv::clear_transcript();
    tv::add(tv::K_USER, "日本語日本語日本語日本語日本語日本語");
    tv::layout(20);
    var wok = true;
    for li in 0..tv::vo.len { let e = if li + 1 < tv::vo.len { tv::vo[li + 1] } else { tv::vl.len }; if tv::cols(tv::vl[tv::vo[li]..e]) > 20 { wok = false; } }
    check(wok, "wide-char wrap fits width");

    // F15: 1MB splice
    var big: u8[>..] = []; for q in 0..1000000 { big.push(if q % 80 == 79 { '\n' } else { 'x' }); }
    let p0 = ::clock();
    tv::insert_str(big); tv::del_range(10, 999990);
    let p1 = ::clock();
    print(str("1MB insert+delete ", ((p1 - p0) * 1000.0) as i64, "ms"));
    check(tv::inp.len == 20 && p1 - p0 < 0.1, "bulk splice");

    if fails == 0 { print("ALL PASS"); } else { print(fails, " FAILED"); exit(1); }
}
