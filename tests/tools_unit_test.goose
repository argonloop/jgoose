// Unit tests for tools.goose internals, tools_path.goose and sys::realpath.
import std;
import os;
import json;
import src.types;
import src.sys;
import src.tools;
import src.tools_path;

var fails = 0;
fn check(ok: bool, what: const u8[:]) { if !ok { print("FAIL ", what); fails++; } else { print("ok   ", what); } }

fn sh(cmd: const u8[:]) { var o: u8[>..] = []; sys::run(cmd, "", 10000, o); }

fn crlf(s: const u8[:]) -> u8[>..] { var o: u8[>..] = []; tools::to_crlf(s, o); return o; }
fn norm(s: const u8[:]) -> u8[>..] { var o: u8[>..] = []; tpath::norm(s, o); return o; }
fn html(s: const u8[:]) -> u8[>..] { var o: u8[>..] = []; tools::html_to_text(s, o); return o; }
fn todo(input: const u8[:], out: u8[>..]&) -> bool {
    out.clear();
    var doc: json::Node[>..] = []; var dec: u8[>..] = [];
    let root, _e = json::parse(input, doc, dec);
    return tools::t_todo(root, out);
}

fn main() {
    let D = "/tmp/jgoose-tools-test";
    sh(str("rm -rf ", D, " && mkdir -p ", D, "/w/sub/deep ", D, "/w/.git ", D, "/w/node_modules ", D, "/w/target ", D, "/home ", D, "/out"));
    sh(str("cd ", D, "/w && echo a > a.txt && echo b > sub/b.rs && echo c > sub/deep/c.rs && echo g > .git/x && echo n > node_modules/y && echo t > target/z"));
    sh(str("ln -s ", D, "/out ", D, "/w/escape && ln -s ", D, "/w/nope ", D, "/w/dangling && ln -s ", D, "/w/sub ", D, "/w/inlink"));

    // ---- to_crlf ----
    check(crlf("a\nb\r\nc\n") == "a\r\nb\r\nc\r\n", "to_crlf converts lone LF only");
    check(crlf("\n") == "\r\n", "to_crlf leading LF");
    check(crlf("") == "", "to_crlf empty");

    // ---- count_occ ----
    check(tools::count_occ("aaaa", "aa") == 2, "count_occ non-overlapping");
    check(tools::count_occ("abc", "x") == 0, "count_occ none");
    check(tools::count_occ("x.x.x", "x") == 3, "count_occ three");

    // ---- apply_edit ----
    var b: u8[>..] = []; var err: u8[>..] = [];
    b.append("one two one");
    check(tools::apply_edit(b, "two", "2", false, err) == 1 && b == "one 2 one", "apply_edit single");
    err.clear();
    check(tools::apply_edit(b, "one", "1", false, err) == 0 && find(err, "occurs 2 times") >= 0 && b == "one 2 one", "apply_edit ambiguous refused, buf untouched");
    err.clear();
    check(tools::apply_edit(b, "one", "1", true, err) == 2 && b == "1 2 1", "apply_edit replace_all count");
    err.clear();
    check(tools::apply_edit(b, "zzz", "y", false, err) == 0 && err == "old_string not found", "apply_edit not found");
    err.clear();
    check(tools::apply_edit(b, "", "y", false, err) == 0 && err == "old_string must not be empty", "apply_edit empty old");
    err.clear();
    check(tools::apply_edit(b, "1", "1", false, err) == 0 && err == "old_string and new_string are identical", "apply_edit identical");
    b.clear(); b.append("l1\r\nl2\r\nl3\r\n"); err.clear();
    check(tools::apply_edit(b, "l1\nl2", "A\nB", false, err) == 1 && b == "A\r\nB\r\nl3\r\n", "apply_edit CRLF adaptation");
    b.clear(); b.append("x\ny"); err.clear();
    check(tools::apply_edit(b, "x\ny", "", false, err) == 1 && b == "", "apply_edit delete all");
    // CRLF file + CRLF old_string + LF new_string: new text gets CRLF so the file never mixes endings
    b.clear(); b.append("l1\r\nl2\r\nl3\r\n"); err.clear();
    check(tools::apply_edit(b, "l1\r\nl2", "A\nB", false, err) == 1 && b == "A\r\nB\r\nl3\r\n", "apply_edit CRLF old normalizes LF new");
    b.clear(); b.append("l1\r\nl2\r\n"); err.clear();
    check(tools::apply_edit(b, "l1\r\n", "A\nB\n", false, err) == 1 && b == "A\r\nB\r\nl2\r\n", "apply_edit CRLF old, trailing LF new");

    // ---- truncate ----
    var t: u8[>..] = []; t.append("hdr");
    for i in 0..30010 { t.push('x'); }
    tools::truncate(t, 3);
    check(t.len == 3 + 30000 + 23 && ends_with(t, "\n... (output truncated)"), "truncate over limit");
    var t2: u8[>..] = []; t2.append("short"); tools::truncate(t2, 0);
    check(t2 == "short", "truncate under limit untouched");
    // A multi-byte character straddling the cut is dropped, never split
    check(tools::utf8_cut("ab\xc3\xa9cd", 0, 3) == 2 && tools::utf8_cut("ab\xc3\xa9cd", 0, 4) == 4, "utf8_cut avoids splitting a sequence");
    check(tools::utf8_cut("abc", 0, 3) == 3 && tools::utf8_cut("abc", 0, 9) == 3 && tools::utf8_cut("\xc3\xa9", 0, 0) == 0, "utf8_cut edge cases");
    var t3: u8[>..] = [];
    tools::truncate(t3, 0);
    // prefix of 2 bytes + 30000 bytes: make the 30000th byte the middle of a 2-byte char
    t3.append("xx");
    for i in 0..29999 { t3.push('a'); }
    t3.append("\xc3\xa9"); t3.push('z');
    tools::truncate(t3, 2);
    check(t3.len == 2 + 29999 + 23 && t3[2 + 29999 - 1] == 'a' && ends_with(t3, "\n... (output truncated)"), "truncate cuts before a split character");

    // ---- glob_match ----
    check(tools::glob_match("*.rs", "a.rs"), "glob *.rs");
    check(!tools::glob_match("*.rs", "d/a.rs"), "glob * does not cross /");
    check(tools::glob_match("src/**/*.g", "src/a.g"), "glob **/ zero dirs");
    check(tools::glob_match("src/**/*.g", "src/x/y/a.g"), "glob ** many dirs");
    check(tools::glob_match("a?c", "abc") && !tools::glob_match("a?c", "a/c"), "glob ?");
    check(tools::glob_match("**", "a/b/c"), "glob ** alone");
    check(tools::glob_match("foo**/bar", "foox/y/bar") && tools::glob_match("foo**/bar", "foobar")
          && !tools::glob_match("foo**/bar", "fooxbar"), "glob **/ requires a slash when it consumes bytes");
    check(!tools::glob_match("***/bar", "a/bbar") && tools::glob_match("***/bar", "a/b/bar"), "glob consecutive stars are paired from the left");
    check(tools::glob_match("*/*", "/") && !tools::glob_match("*", "/"), "glob empty components and slash boundary");
    check(tools::glob_match("*a*a*b", "aaab") && !tools::glob_match("*a*a*b", "aaac"), "glob multiple possible star lengths");
    check(!tools::glob_match("abc", "ab") && tools::glob_match("", ""), "glob literal/empty");

    // ---- basename / skip_dir / lower_eq ----
    check(tools::basename("a/b/c.txt") == "c.txt" && tools::basename("c") == "c" && tools::basename("a/") == "", "basename");
    check(tools::skip_dir(".git") && tools::skip_dir("target") && tools::skip_dir("node_modules") && !tools::skip_dir("src"), "skip_dir");
    check(tools::lower_eq("<SCRIPT>", 0, "<script") && tools::lower_eq("x<Br>", 1, "<br") && !tools::lower_eq("<b", 0, "<br") && !tools::lower_eq("abc", 0, "abd"), "lower_eq");

    // ---- walk_files ----
    // The walk opens its root without following a link, so it is given the physical path (/tmp is a link on macOS).
    var WR:   u8[>..] = []; sys::realpath(str(D, "/w"), WR);
    var seen: u8[>..] = []; var n = 0;
    tools::walk_files(WR) { full, rel =>
        n++; seen.append(rel); seen.push('\n');
        check(full == str(WR, "/", rel), str("walk full path ", rel));
    };
    check(find(seen, "a.txt\n") >= 0 && find(seen, "sub/b.rs\n") >= 0 && find(seen, "sub/deep/c.rs\n") >= 0, "walk_files finds nested files");
    check(find(seen, ".git") < 0 && find(seen, "node_modules") < 0 && find(seen, "target") < 0, "walk_files skips .git/target/node_modules");
    // A directory symlink to an ancestor must not make the walk loop forever.
    sh(str("ln -s ", D, "/w ", D, "/w/sub/loop"));
    var lnk: u8[>..] = []; var ln = 0;
    tools::walk_files(WR) { full, rel => ln++; if (ln < 5000) { lnk.append(rel); lnk.push('\n'); } };
    check(find(lnk, "sub/b.rs\n") >= 0 && find(lnk, "loop/") < 0 && ln < 100, "walk_files does not follow directory symlinks");
    sh(str("rm ", D, "/w/sub/loop"));
    var nm: i64 = 0; tools::walk_files(str(D, "/missing")) { f, r => nm++; };
    check(nm == 0, "walk_files missing root");

    // ---- html_to_text ----
    check(html("<p>Hello <b>World</b></p><script>var x=1;</script>&amp;&lt;&gt;") == "Hello World\n&<>", "html basic + script + entities");
    check(html("<!-- c -->a<STYLE>p{}</STYLE>b") == "ab", "html comment + uppercase style");
    check(html("<html><head><title>T</title></head><body>x</body></html>") == "x", "html head dropped");
    let hh = html("<header>Top</header><p>Body</p>"); check(hh == "Top\nBody\n", str("html <header> is not <head>: [", hh, "]"));
    check(html("<scripts>k</scripts>") == "k", "html <scripts> is not <script>");
    check(html("a\n\n   b") == "a b", "html whitespace squeezed");
    check(html("a<br><br><br><br>b") == "a\n\nb", "html at most one blank line");
    check(html("x &quot;q&quot; &#39;s&#39; &nbsp;y &bogus;") == "x \"q\" 's'  y &bogus;", "html more entities");

    // ---- todo ----
    var o: u8[>..] = [];
    check(todo("{\"action\":\"list\"}", o) && o == "(no todos)", "todo empty list");
    check(todo("{\"action\":\"add\",\"content\":\"first\"}", o) && o == "[ ] 1. first\n", "todo add");
    check(todo("{\"action\":\"add\",\"content\":\"second\",\"status\":\"in_progress\"}", o) && o == "[ ] 1. first\n[~] 2. second\n", "todo add with status");
    check(todo("{\"action\":\"update\",\"id\":1,\"status\":\"completed\",\"content\":\"FIRST\"}", o) && o == "[x] 1. FIRST\n[~] 2. second\n", "todo update");
    check(!todo("{\"action\":\"update\",\"id\":9,\"status\":\"completed\"}", o) && o == "no todo with id 9", "todo update unknown id");
    check(!todo("{\"action\":\"update\",\"status\":\"completed\"}", o) && o == "missing 'id'", "todo update missing id");
    check(!todo("{\"action\":\"add\",\"content\":\"x\",\"status\":\"done\"}", o) && o == "invalid status: done", "todo invalid status");
    check(!todo("{\"action\":\"add\"}", o) && o == "missing 'content'", "todo add missing content");
    check(!todo("{\"action\":\"zap\"}", o) && o == "unknown action: zap", "todo unknown action");
    check(!todo("{}", o) && o == "missing 'action'", "todo missing action");
    var tl: u8[>..] = []; tools::todo_lines(tl);
    check(tl == "[x] FIRST\n[~] second\n", "todo_lines");
    var lt: u8[>..] = []; tools::list_todos(lt);
    check(lt == "[x] 1. FIRST\n[~] 2. second\n", "list_todos");

    // ---- multiedit (via exec) ----
    var cfg = jc::Config { provider: [], model: [], api_key: [], base_url: [], max_tokens: 0, cwd: [], home: [], session_id: "u", auto_approve: true, mode: jc::MODE_NORMAL, verbose: false };
    cfg.cwd.append(str(D, "/w")); cfg.home.append(str(D, "/home"));
    ::write_file(str(D, "/w/m.txt"), "alpha beta gamma\n");
    var mo: u8[>..] = [];
    check(tools::exec(cfg, "multiedit", "{\"file_path\":\"m.txt\",\"edits\":[{\"old_string\":\"alpha\",\"new_string\":\"A\"},{\"old_string\":\"A beta\",\"new_string\":\"AB\"}]}", mo), str("multiedit sequential ok: ", mo));
    var md: u8[>..] = []; ::read_file(str(D, "/w/m.txt"), md);
    check(md == "AB gamma\n", "multiedit result");
    mo.clear();
    check(!tools::exec(cfg, "multiedit", "{\"file_path\":\"m.txt\",\"edits\":[{\"old_string\":\"AB\",\"new_string\":\"X\"},{\"old_string\":\"nope\",\"new_string\":\"Y\"}]}", mo)
          && starts_with(mo, "edit 2 failed: old_string not found"), str("multiedit atomic failure: ", mo));
    md.clear(); ::read_file(str(D, "/w/m.txt"), md);
    check(md == "AB gamma\n", "multiedit failure writes nothing");
    mo.clear();
    check(!tools::exec(cfg, "multiedit", "{\"file_path\":\"m.txt\",\"edits\":[]}", mo) && mo == "missing or empty 'edits'", "multiedit empty edits");
    mo.clear();
    check(!tools::exec(cfg, "multiedit", "{\"file_path\":\"m.txt\"}", mo) && mo == "missing 'edits'", "multiedit missing edits");
    mo.clear();
    check(!tools::exec(cfg, "multiedit", "{\"file_path\":\"m.txt\",\"edits\":[{\"old_string\":\"AB\"}]}", mo) && find(mo, "missing old_string/new_string") >= 0, "multiedit missing new_string");

    // ---- tpath::norm / resolve ----
    check(norm("/a/./b//c/../d") == "/a/b/d", "norm collapses");
    check(norm("/..") == "/" && norm("") == "/" && norm("/") == "/", "norm root cases");
    check(norm("/a/b/../../..") == "/", "norm above root");
    var r: u8[>..] = []; tpath::resolve("/w/x", "../y/z", r);
    check(r == "/w/y/z", "resolve relative");
    r.clear(); tpath::resolve("/w", "/abs/./p", r);
    check(r == "/abs/p", "resolve absolute");
    r.clear(); tpath::resolve("/w", "", r);
    check(r == "/w", "resolve empty is cwd");
    var home: u8[>..] = []; ::env("HOME", home);
    r.clear(); tpath::resolve("/w", "~/q", r);
    check(r == str(norm(home), "/q"), "resolve ~/");
    r.clear(); tpath::resolve("/w", "~x", r);
    check(r == "/w/~x", "resolve ~x is relative");

    // ---- sys::realpath / real_existing ----
    var real_d: u8[>..] = [];
    check(sys::realpath(D, real_d) && real_d[0] == '/' && ends_with(real_d, "/jgoose-tools-test"), str("realpath existing: ", real_d));
    var rp: u8[>..] = [];
    check(sys::realpath(str(D, "/w/inlink"), rp) && rp == str(real_d, "/w/sub"), "realpath resolves symlink");
    rp.clear();
    check(!sys::realpath(str(D, "/w/none"), rp), "realpath missing is false");
    rp.clear();
    check(!sys::realpath(str(D, "/w/dangling"), rp), "realpath dangling is false");
    rp.clear();
    check(tpath::real_existing(str(D, "/w/a.txt"), rp) && rp == str(real_d, "/w/a.txt"), "real_existing");

    // ---- canon / is_link / under ----
    var c: u8[>..] = [];
    check(tpath::canon(str(D, "/w/new/deeper.txt"), c) && c == str(real_d, "/w/new/deeper.txt"), str("canon nonexisting tail: ", c));
    c.clear();
    check(tpath::canon(str(D, "/w/escape/f"), c) && c == str(real_d, "/out/f"), "canon through symlink");
    c.clear();
    check(!tpath::canon(str(D, "/w/dangling/f"), c), "canon dangling refused");
    c.clear();
    check(tpath::canon("/", c) && c == "/", "canon root");
    c.clear();
    check(tpath::canon("/no-such-root-dir-jg/a", c) && c == "/no-such-root-dir-jg/a", "canon missing top level");
    check(tpath::is_link(str(D, "/w/dangling")) && !tpath::is_link(str(D, "/w/none")) && !tpath::is_link("rel"), "is_link");
    check(tpath::under("/a/b", "/a") && tpath::under("/a", "/a") && !tpath::under("/ab", "/a") && tpath::under("/x", "/"), "under");

    // ---- check_write ----
    var e: u8[>..] = [];
    check(tpath::check_write(cfg, str(D, "/w/ok.txt"), e), "check_write inside cwd");
    e.clear();
    check(tpath::check_write(cfg, str(D, "/w/newdir/x/y.txt"), e), "check_write new nested");
    e.clear();
    check(!tpath::check_write(cfg, str(D, "/out/x"), e) && find(e, "outside the working directory") >= 0, "check_write outside refused");
    e.clear();
    check(!tpath::check_write(cfg, str(D, "/w"), e), "check_write cwd itself refused");
    e.clear();
    check(!tpath::check_write(cfg, str(D, "/w/escape/x"), e) && find(e, "outside") >= 0, "check_write symlink escape refused");
    e.clear();
    check(!tpath::check_write(cfg, str(D, "/w/dangling"), e) && find(e, "cannot resolve") >= 0, "check_write dangling refused");
    e.clear();
    check(!tpath::check_write(cfg, str(D, "/w/.jgoose/hooks.json"), e) && find(e, "jgoose configuration") >= 0, "check_write project hooks refused");
    var cfg2 = copy(cfg); cfg2.home.clear(); cfg2.home.append(str(D, "/w/state"));
    e.clear();
    check(!tpath::check_write(cfg2, str(D, "/w/state/config"), e) && find(e, "jgoose configuration") >= 0, "check_write cfg.home refused");
    e.clear();
    check(tpath::check_write(cfg2, str(D, "/w/stateful.txt"), e), "check_write sibling of home prefix allowed");

    sh(str("rm -rf ", D));
    print(if fails == 0 { "ALL PASS" } else { "SOME FAILED" });
    if fails > 0 { exit(1); }
}
