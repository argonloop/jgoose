// Unit tests for src/tui_view.goose, src/tui_files.goose, src/tui_attach.goose and the pure helpers of src/tui.goose.
import std;
import os;
import base64;
import src.types;
import src.sys;
import src.markdown;
import src.tui_view;
import src.tui_files;
import src.tui_attach;
import src.tui;
import src.ui;
import src.look;
import src.theme;
import src.tui_workspace;

var fails = 0;
fn check(ok: bool, what: const u8[:]) { if !ok { print("FAIL ", what); fails++; } else { print("ok   ", what); } }
fn strip(s: const u8[:]) -> u8[>..] {
    var out: u8[>..] = [];
    var i = 0;
    while i < s.len { if s[i] == 0x1b { i += md::esc_len(s, i); } else { out.push(s[i]); i++; } }
    return out;
}
fn vline(i: i64, out: u8[>..]&) { let e = if i + 1 < tv::vo.len { tv::vo[i + 1] } else { tv::vl.len }; out.append(tv::vl[tv::vo[i]..e]); }
fn all_lines() -> u8[>..] { var o: u8[>..] = []; for i in 0..tv::vo.len { var l: u8[>..] = []; vline(i, l); o.append(trim_end(strip(l))); o.push('\n'); } return o; }

fn main() {
    let T = "/tmp/jgoose-text-tui-test";
    var o0: u8[>..] = []; sys::run(str("rm -rf ", T, " && mkdir -p ", T, "/src/sub ", T, "/node_modules ", T, "/.git"), "/tmp", 10000, o0);
    var cfg = jc::Config { provider: [], model: [], api_key: [], base_url: [], max_tokens: 0, cwd: T, home: [], session_id: "s1", auto_approve: false, mode: jc::MODE_NORMAL, verbose: false };

    // ---------- tv: text helpers ----------
    check(tv::is_cont(0x80) && !tv::is_cont('a') && !tv::is_cont(0xE6), "is_cont");
    check(tv::cols("a日") == 3 && tv::vcols("\x1b[1ma") == 1, "cols/vcols");
    check(tv::cw_at("日", 0) == 2 && tv::cw_at("日", 1) == 0 && tv::cw_at("a", 0) == 1, "cw_at");
    { var o: u8[>..] = []; tv::trunc(o, "ab日本", 3); check(o[..] == "ab", "trunc no split wide"); }
    { var o: u8[>..] = []; tv::trunc(o, "\x1b[1mabc", 2); check(o[..] == "\x1b[1mab", "trunc keeps escapes"); }
    { var o: u8[>..] = []; tv::sanitize("a\x1b[2Jb\x07\x7f\tc\n\x1fd", o); check(o[..] == "a[2Jb    c\n\x1fd", "sanitize C0/DEL/tab"); }
    { var o: u8[>..] = []; tv::sanitize("\xc2\x9bx\xc2\xa0\xff\xe6\x97", o); check(o[..] == "x\xc2\xa0\xEF\xBF\xBD\xEF\xBF\xBD\xEF\xBF\xBD", "sanitize C1/invalid UTF-8"); }
    { var o: u8[>..] = []; tv::sanitize("日本🦆", o); check(o[..] == "日本🦆", "sanitize keeps valid UTF-8"); }
    { var o: u8[>..] = []; tv::spaces(o, 3); tv::spaces(o, -1); tv::rep(o, "ab", 2); check(o[..] == "   abab", "spaces/rep"); }
    tv::set_header("H"); check(tv::hdr[..] == "H", "set_header");
    tv::set_cmds("/help\tshow help\n/quit\tquit\n/model\tpick\n"); check(tv::cmds.len > 0, "set_cmds");

    // ---------- tv: transcript ----------
    tv::clear_transcript();
    tv::add(tv::K_USER, "hi\x01there");
    check(tv::tr[..] == "\x01\x01hithere" && tv::last_kind == tv::K_USER, "add strips 0x01");
    tv::append(tv::K_TEXT, "a"); tv::append(tv::K_TEXT, "b");
    check(tv::tr[..] == "\x01\x01hithere\x01\x02ab", "append merges same kind");
    tv::add_raw(tv::K_BANNER, "\x1b[1mB");
    check(ends_with(tv::tr, "\x01\x0a\x1b[1mB"), "add_raw keeps escapes");
    tv::clear_transcript(); check(tv::tr.len == 0 && tv::last_kind == 0 && tv::scroll == 0, "clear_transcript");
    tv::add(tv::K_RUN, "bash\x1fls"); tv::add(tv::K_RUN, "read\x1ff");
    tv::finish_tool(true);
    check(tv::tr[1] == tv::K_OK && find(tv::tr, "\x01\x04read") >= 0, "finish_tool marks oldest running");
    tv::finish_tool(false); check(find(tv::tr, "\x01\x06read") >= 0, "finish_tool fail");
    tv::finish_tool(true); check(find(tv::tr, "\x01\x05bash") >= 0, "finish_tool no running is no-op");
    check(tv::is_tool(tv::K_RUN) && tv::is_tool(tv::K_PREV) && !tv::is_tool(tv::K_TEXT), "is_tool");

    // ---------- tv: rendering ----------
    tv::vl.clear(); tv::vo.clear();
    tv::emit("p", "", "x"); check(tv::vo.len == 1 && tv::vl[..] == "px\x1b[0m", "emit");
    tv::vl.clear(); tv::vo.clear();
    tv::pw = 10; tv::set_paint(tv::K_USER); tv::emit("p", "", "ab\x1b[0mc"); tv::pbg.clear(); tv::pfg.clear();
    check(tv::cols(tv::vl) == 10 && find(tv::vl, "\x1b[0m\x1b[48;5;236m") >= 0, "painted row: padded, background survives resets");
    check(tv::vg.len >= 1 && tv::vg[tv::vg.len - 1] == 1, "gutter width recorded");
    tv::vl.clear(); tv::vo.clear();
    tv::wrap_line("aaaa bbbb cccc dddd", 13, "> ", "  ", "", true, false);
    check(all_lines()[..] == "> aaaa bbbb\n  cccc dddd\n", "wrap_line word wrap");
    tv::vl.clear(); tv::vo.clear();
    tv::wrap_line("", 20, "> ", "  ", "", true, false); check(tv::vo.len == 1, "wrap_line empty");
    tv::vl.clear(); tv::vo.clear();
    tv::model_label.clear(); tv::model_label.append("prov · m");
    tv::render_banner("x\x02y", 30);
    { let s = all_lines(); check(tv::vo.len == 3 && find(s, "xprov · my") >= 0 && find(s, "╭") >= 0 && find(s, "╯") >= 0, "render_banner substitutes model"); }
    { var ok = true; for i in 0..tv::vo.len { var l: u8[>..] = []; vline(i, l); if tv::cols(l) != 1 + 28 { ok = false; } } check(ok, "render_banner rows aligned"); }
    tv::vl.clear(); tv::vo.clear();
    tv::render_seg(tv::K_OK, "bash\x1fls -la", 40, false); check(all_lines()[..] == "● bash(ls -la)\n", "render_seg tool row");
    tv::vl.clear(); tv::vo.clear();
    tv::render_seg(tv::K_PREV, "+a\n-b", 40, false); check(all_lines()[..] == "  ⎿ +a\n    -b\n", "render_seg preview");
    tv::vl.clear(); tv::vo.clear();
    tv::render_seg(tv::K_TEXT, "**hi**", 40, false); check(all_lines()[..] == "● hi\n", "render_seg markdown text");
    tv::vl.clear(); tv::vo.clear();
    tv::render_seg(tv::K_ERR, "bad\nworse", 40, false); check(all_lines()[..] == "! bad\n  worse\n", "render_seg error");
    tv::clear_transcript();
    tv::add(tv::K_INFO, "i1"); tv::add(tv::K_INFO, "i2"); tv::add(tv::K_RUN, "t\x1fs"); tv::add(tv::K_PREV, "x"); tv::add(tv::K_TEXT, "   ");
    tv::layout(40);
    check(all_lines()[..] == "  i1\n  i2\n\n○ t(s)\n  ⎿ x\n", "layout separators, skips empty text");
    tv::append(tv::K_TEXT, "more"); tv::layout(40);
    check(ends_with(all_lines(), "\n\n● more\n"), "layout incremental append");

    // ---------- tv: composer ----------
    tv::clear_input(); check(tv::inp.len == 0 && tv::cur == 0, "clear_input");
    tv::insert('a'); tv::insert('c'); tv::cur = 1; tv::insert('b'); check(tv::inp[..] == "abc" && tv::cur == 2, "insert");
    tv::splice(0, 1, "XY"); check(tv::inp[..] == "XYbc", "splice");
    tv::set_input("héllo"); check(tv::cur == 6, "set_input cursor at end");
    tv::insert_str("!"); check(tv::inp[..] == "héllo!" && tv::cur == 7, "insert_str");
    check(tv::prev_char(3) == 1 && tv::next_char(1) == 3 && tv::prev_char(0) == 0 && tv::next_char(7) == 7, "prev/next_char utf8");
    tv::del_range(1, 3); check(tv::inp[..] == "hllo!" && tv::cur == 5, "del_range shifts cursor");
    tv::set_input("ab\ncdef\ng"); check(tv::multiline(), "multiline");
    check(tv::line_start(5) == 3 && tv::line_end(5) == 7 && tv::line_start(0) == 0, "line_start/end");
    tv::cur = 6; check(tv::move_vert(-1) && tv::cur == 2, "move_vert up clamps col");
    check(!tv::move_vert(-1), "move_vert up at top");
    tv::cur = 6; check(tv::move_vert(1) && tv::cur == 9, "move_vert down clamps col");
    check(!tv::move_vert(1), "move_vert down at bottom");
    tv::mode = 0; tv::cycle_mode(); tv::cycle_mode(); check(tv::mode == 2, "cycle_mode"); tv::cycle_mode(); check(tv::mode == 0, "cycle_mode wraps");
    tv::set_input("ab cd");
    check(tv::edit_key('x') && tv::inp[..] == "ab cdx", "edit_key char");
    tv::edit_key(127); check(tv::inp[..] == "ab cd", "edit_key backspace");
    tv::edit_key(tv::KEY_LEFT); tv::edit_key(tv::KEY_DEL); check(tv::inp[..] == "ab c", "edit_key left+del");
    tv::edit_key(1); check(tv::cur == 0, "edit_key ctrl-a");
    tv::edit_key(5); check(tv::cur == 4, "edit_key ctrl-e");
    tv::edit_key(23); check(tv::inp[..] == "ab ", "edit_key ctrl-w");
    tv::edit_key(10); check(tv::inp[..] == "ab \n", "edit_key ctrl-j newline");
    tv::set_input("abc"); tv::cur = 1; tv::edit_key(11); check(tv::inp[..] == "a", "edit_key ctrl-k");
    tv::set_input("abc"); tv::edit_key(21); check(tv::inp.len == 0, "edit_key ctrl-u");
    check(!tv::edit_key(tv::KEY_UP), "edit_key unhandled");
    {
        let n0 = tv::tr.len;
        tv::add(tv::K_USER, "hi"); let n1 = tv::tr.len;
        tv::retry_line("⟳ Retrying in 2s · boom"); let n2 = tv::tr.len; tv::retry_line("⟳ Retrying in 4s · boom");
        check(tv::tr.len == n2 && find(tv::tr, "in 4s") > n1 && find(tv::tr, "in 2s") < 0, "a second retry replaces the first notice");
        tv::add(tv::K_INFO, "other"); tv::retry_line("⟳ Retrying in 8s · boom");
        check(find(tv::tr, "in 4s") >= 0 && find(tv::tr, "other") >= 0 && find(tv::tr, "in 8s") >= 0, "a notice after other rows is a new one");
        tv::tr.resize(n0); tv::last_kind = 0; tv::lc_dirty = true;
    }
    {   // Swarm: the arrows select an agent during a turn, and recall messages at an idle prompt
        let was = look::workspace; let n = tv::panel_count;
        look::workspace = look::SWARM; tv::panel_count = 2; tv::clear_input();
        check(!tv::edit_key(tv::KEY_UP), "Swarm: up at an idle prompt is left to the message history");
        tv::busy = true; check(tv::edit_key(tv::KEY_UP), "Swarm: up selects an agent during a turn"); tv::busy = false;
        look::workspace = was; tv::panel_count = n;
    }
    {
        var p: u8[>..] = []; tv::trunc_path(p, "~/dev/lab/clients/ledger", 30); check(p == "~/dev/lab/clients/ledger", "a short path stays whole");
        p.clear(); tv::trunc_path(p, "~/dev/lab/clients/ledger", 16); check(p == "~/dev/…/ledger", str("a long path loses its middle (", p, ")"));
        p.clear(); tv::trunc_path(p, "~/dev/lab/clients/ledger", 8); check(p == "…/ledger", str("the last folder stays (", p, ")"));
        p.clear(); tv::trunc_path(p, "/a-very-long-folder-name", 8); check(tv::cols(p) <= 8 && find(p, "a-very") >= 0, str("one long folder is cut (", p, ")"));
    }
    check(theme::background("11;rgb:ffff/ffff/ffff") == 1 && theme::background("11;rgb:1e1e/1e1e/1e1e") == 0, "terminal background: light and dark");
    check(theme::background("11;rgb:f/f/e") == 1 && theme::background("11;rgba:00/00/00/ff") == 0, "terminal background: short and rgba forms");
    check(theme::background("11;?") == -1 && theme::background("52;c;eA==") == -1 && theme::background("11;rgb:zz/00/00") == -1 && theme::background("11;rgb:ff/ff") == -1, "terminal background: other messages are ignored");
    tv::scroll = 0; tv::edit_key(tv::KEY_PGUP); check(tv::scroll >= 1, "edit_key pgup"); tv::edit_key(tv::KEY_PGDN); check(tv::scroll == 0, "edit_key pgdn");
    tv::edit_key(tv::KEY_WHEEL_UP); check(tv::scroll == 3, "wheel up scrolls 3 lines"); tv::edit_key(tv::KEY_SHIFT_DOWN); check(tv::scroll == 2, "shift+down scrolls 1 line");
    tv::edit_key(tv::KEY_WHEEL_DOWN); check(tv::scroll == 0, "wheel down stops at the bottom");
    tv::clear_input(); tv::edit_key(tv::KEY_HOME); check(tv::scroll > 1000, "Home on an empty prompt jumps to the top");
    tv::edit_key(tv::KEY_END); check(tv::scroll == 0, "End on an empty prompt returns to the bottom");
    tv::set_input("abc"); tv::edit_key(tv::KEY_HOME); check(tv::cur == 0 && tv::scroll == 0, "Home with text moves the cursor"); tv::clear_input();
    // drag selection -> copied text without gutters or padding
    tv::vl.clear(); tv::vo.clear(); tv::vg.clear();
    tv::emit("● ", "", "hello world"); tv::emit("  ", "", "second line");
    tv::sel_al = 0; tv::sel_ac = 8; tv::sel_bl = 1; tv::sel_bc = 7;
    var st: u8[>..] = []; tv::sel_text(st); check(st == "world\nsecond", str("sel_text (", st, ")"));
    tv::sel_al = 1; tv::sel_ac = 3; tv::sel_bl = 0; tv::sel_bc = 0;
    st.clear(); tv::sel_text(st); check(st == "hello world\nse", str("sel_text reversed drag, gutter skipped (", st, ")"));
    // streaming reasoning keeps a fixed height so the transcript does not jump
    tv::vl.clear(); tv::vo.clear(); tv::vg.clear();
    tv::render_seg(tv::K_THINK, "Short.", 40, true); check(tv::vo.len == tv::THINK_ROWS, "live reasoning padded to 3 rows");
    tv::vl.clear(); tv::vo.clear(); tv::vg.clear();
    tv::render_seg(tv::K_THINK, "One two three four five six seven. Eight nine ten eleven twelve thirteen. Fourteen fifteen sixteen seventeen eighteen. Nineteen twenty twenty-one twenty-two.", 30, true);
    check(tv::vo.len == tv::THINK_ROWS, "live reasoning capped to 3 rows");
    check(find(tv::vl, "\x1b[3m\x1b[38;5;241m") >= 0 && find(tv::vl, "\x1b[2;3m") < 0, "reasoning is italic grey like jcode, not dim");
    // reasoning summaries: at most 3 sentences in the flow
    var ts: u8[>..] = [];
    tv::think_summary("One. Two! Three? Four. Five.", false, ts); check(ts == "One. Two! Three? …", str("think final: first 3 sentences (", ts, ")"));
    ts.clear(); tv::think_summary("One. Two! Three? Four. Five is stream", true, ts); check(ts == "… Three? Four. Five is stream", str("think live: latest sentences (", ts, ")"));
    look::think_full = true;
    ts.clear(); tv::think_summary("One. Two! Three? Four. Five.", false, ts); check(ts == "One. Two! Three? Four. Five.", str("think full: every sentence (", ts, ")"));
    look::think_full = false;
    ts.clear(); tv::think_summary("Short. Two.", false, ts); check(ts == "Short. Two.", "think: short text unchanged");
    ts.clear(); tv::think_summary("v1.2 is out. a\n\nb. c. d.", false, ts); check(ts == "v1.2 is out. a b. …", str("think: decimals and paragraphs (", ts, ")"));
    // pastes
    tv::pastes.clear(); tv::npastes = 0; tv::pastes.append("L1\nL2"); tv::pastes.push(0); tv::npastes = 1;
    { var o: u8[>..] = []; tv::expand_pastes("x [Pasted text #1 +2 lines] y [Pasted text #2 +1 lines]", o);
        check(o[..] == "x L1\nL2 y [Pasted text #2 +1 lines]", "expand_pastes"); }
    // autocomplete
    tv::files_root.clear();
    tv::set_input("/m"); check(tv::popup_query(), "popup_query");
    { var m: u8[>..] = []; check(tv::matches(m) == 1 && m[..] == "/model\tpick\n", "matches commands"); }
    { var s: u8[>..] = []; check(tv::selected(s) && s[..] == "/model", "selected"); }
    check(tv::accept_popup() && tv::inp[..] == "/model", "accept_popup command");
    tv::set_input("/m x"); check(!tv::popup_query(), "popup_query off after space");
    tv::set_input("see @fo"); check(tv::at_token() == 4 && tv::file_popup(), "at_token");
    tv::set_input("see @fo bar"); tv::cur = 7; check(tv::at_token() == 4, "at_token mid text");
    tv::cur = 9; check(tv::at_token() == -1, "at_token not in token");
    tv::set_input("a@b"); check(tv::at_token() == -1, "at_token needs word start");
    // pickers
    check(tv::ci_contains("Hello", "LL") && !tv::ci_contains("ab", "abc") && tv::ci_contains("x", ""), "ci_contains");
    tv::pk_items.clear(); tv::pk_items.append("alpha\nbeta\n\ngamma"); tv::pk_sep = '\n'; tv::pk_filter = true; tv::pk_q.clear(); tv::pk_q.append("A");
    { var idx: i64[>..] = []; var of: i64[>..] = []; var en: i64[>..] = []; tv::pk_visible(idx, of, en);
        check(idx.len == 3 && idx[0] == 0 && idx[1] == 1 && idx[2] == 3 && tv::pk_items[of[2]..en[2]] == "gamma", "pk_visible filter keeps indices"); }
    check(tv::pk_height(40, 80) == 4, "pk_height");
    {   // an approval body wraps by column, keeps every character and adds its rows plus a blank one to the box
        tv::pk_body.clear(); tv::pk_body.append("abcdefghijklmnop");
        var bl: u8[>..] = [];
        check(tv::body_rows(16, bl) == 2 && bl[..] == "abcdefghij\nklmnop\n", "approval body wraps without losing text");
        check(tv::pk_height(40, 16) == 7, "pk_height with an approval body");
        tv::pk_body.clear();
    }
    tv::pk_filter = false; check(tv::pk_height(4, 80) == 2, "pk_height capped by h/2");
    { var f: u8[>..] = []; tv::goto(f, 3, 7); check(f[..] == "\x1b[3;7H", "goto"); }
    check(tv::kfmt(999)[..] == "999" && tv::kfmt(1234)[..] == "1.2k" && tv::kfmt(20000)[..] == "20.0k", "kfmt");
    { var b: u8[>..] = []; tv::mode = 2; tv::mode_badge(b); check(find(b, "plan mode") >= 0, "mode_badge plan"); tv::mode = 0; }
    check(tv::hint().len > 0, "hint");

    // ---------- tf ----------
    write_file(str(T, "/src/main_file.goose"), "x"); write_file(str(T, "/src/sub/util.goose"), "x");
    write_file(str(T, "/README.md"), "x"); write_file(str(T, "/node_modules/junk.js"), "x"); write_file(str(T, "/.git/HEAD"), "x");
    check(tf::skip_dir(".git") && tf::skip_dir("node_modules") && !tf::skip_dir("src"), "skip_dir");
    check(tf::lc('A') == 'a' && tf::lc('1') == '1', "lc");
    check(tf::score("src/main.go", "") == 1000 - 11 && tf::score("abc", "xyz") == -1 && tf::score("abc", "ac") > 0, "score basics");
    check(tf::score("src/main.go", "main") > tf::score("src/m_a_i_n.go", "main"), "score prefers contiguous");
    check(tf::score("README.md", "rm") > 0, "score case-insensitive");
    tf::load(T);
    check(count(tf::files) { c => c == '\n' } == 3 && find(tf::files, "junk") < 0 && find(tf::files, "HEAD") < 0, "load skips dirs");
    check(starts_with(tf::files, "README.md\n"), "load shallow first");
    { var o: u8[>..] = []; let n = tf::search("util", 5, o); check(n == 1 && o[..] == "src/sub/util.goose\n", "search one"); }
    { var o: u8[>..] = []; let n = tf::search("", 2, o); check(n == 2 && starts_with(o, "README.md\n"), "search limit + shortest first"); }
    { var o: u8[>..] = []; check(tf::search("zzz", 5, o) == 0 && o.len == 0, "search none"); }
    tv::files_root.clear(); tv::files_root.append(T);
    tv::set_input("@uti"); { var m: u8[>..] = []; check(tv::matches(m) == 1 && m[..] == "src/sub/util.goose\t\n", "matches files"); }
    check(tv::accept_popup() && tv::inp[..] == "@src/sub/util.goose ", "accept_popup file");
    tv::files_root.clear();

    // ---------- att ----------
    { var e: u8[>..] = []; att::lower_ext("a/B.PNG", e); check(e[..] == "png", "lower_ext"); }
    { var e: u8[>..] = []; att::lower_ext("dir.x/file", e); check(e.len == 0, "lower_ext none"); }
    check(att::media_type("x.JPG") == "image/jpeg" && att::media_type("y.webp") == "image/webp" && att::media_type("z.txt") == "", "media_type");
    { var o: u8[>..] = []; att::resolve(cfg, "a.txt", o); check(o[..] == str(T, "/a.txt"), "resolve relative"); }
    { var o: u8[>..] = []; att::resolve(cfg, "/abs", o); check(o[..] == "/abs", "resolve absolute"); }
    write_file(str(T, "/pic.png"), "PNGDATA");
    { var bs: jc::Block[>..] = []; var why: u8[>..] = [];
        check(att::image_block(str(T, "/pic.png"), bs, why) && bs.len == 1, "image_block ok");
        var b64: u8[>..] = []; base64::encode(b64, "PNGDATA");
        for b in bs { check(b.kind == jc::IMAGE && b.name == "image/png" && b.text == b64[..], "image_block fields"); } }
    { var bs: jc::Block[>..] = []; var why: u8[>..] = []; check(!att::image_block(str(T, "/README.md"), bs, why) && find(why, "not an image") >= 0, "image_block non-image"); }
    { var bs: jc::Block[>..] = []; var why: u8[>..] = []; check(!att::image_block(str(T, "/nope.png"), bs, why) && find(why, "cannot read") >= 0, "image_block missing"); }
    check(att::add_clip(str(T, "/pic.png"))[..] == "[Image #1]", "add_clip tag");
    write_file(str(T, "/notes.txt"), "NOTE BODY");
    { var notes: u8[>..] = [];
        let m = att::build(cfg, "read @notes.txt, @pic.png and [Image #1] @notes.txt @missing [Image #9]", notes);
        var nt = 0; var ni = 0; var txt: u8[>..] = [];
        for b in m.blocks { if b.kind == jc::TEXT { nt++; txt.append(b.text); } else if b.kind == jc::IMAGE { ni++; } }
        check(m.role == jc::USER && nt == 1 && ni == 2 && notes.len == 0, "build blocks");
        check(starts_with(txt, "read @notes.txt") && find(txt, "<file path=\"notes.txt\">\nNOTE BODY\n</file>") >= 0, "build file block");
        var c = 0; var at = 0; while true { let k = find(txt[at..], "<file path="); if k < 0 { break; } c++; at += k + 1; }
        check(c == 1, "build dedups repeated mention"); }
    { var notes: u8[>..] = []; write_file(str(T, "/fake.gif"), ""); let _m = att::build(cfg, "x @README.md", notes); check(notes.len == 0, "build no notes"); }

    // ---------- tui helpers ----------
    { let m = tui::user_msg("hey"); var ok = m.role == jc::USER; var n = 0; for b in m.blocks { n++; if b.kind != jc::TEXT || b.text != "hey" { ok = false; } } check(ok && n == 1, "user_msg"); }
    var home: u8[>..] = []; ::env("HOME", home);
    { var c2 = cfg; c2.cwd.clear(); c2.cwd.append(home); c2.cwd.append("/proj");
        var o: u8[>..] = []; tui::short_cwd(c2, o); check(o[..] == "~/proj", "short_cwd under home"); }
    { var c2 = cfg; c2.cwd.clear(); c2.cwd.append(home); c2.cwd.append("x/proj");
        var o: u8[>..] = []; tui::short_cwd(c2, o); check(o[..] == str(home, "x/proj"), "short_cwd sibling of home not abbreviated"); }
    { var o: u8[>..] = []; tui::short_cwd(cfg, o); check(o[..] == T, "short_cwd outside home"); }
    tv::clear_transcript(); tui::banner(cfg);
    check(tv::last_kind == tv::K_BANNER && find(tv::tr, "session s1") >= 0 && find(tv::tr, "\x02") >= 0, "banner");
    // history
    tui::hist.clear(); tui::hist_path.clear(); tui::hist_path.append(str(T, "/history")); tui::hist_idx = -1;
    tv::note.clear(); tui::hist_search(); check(tv::note[..] == "no history yet", "hist_search empty");
    tui::hist_push("one"); tui::hist_push("two"); tui::hist_push("two");
    check(tui::hist_count() == 2, "hist_push dedups consecutive");
    { var d: u8[>..] = []; read_file(str(T, "/history"), d); check(d[..] == "one\x00two\x00", "hist_push persists"); }
    { var e: u8[>..] = []; tui::hist_get(0, e); var e2: u8[>..] = []; tui::hist_get(5, e2); check(e[..] == "one" && e2.len == 0, "hist_get"); }
    tv::set_input("draft");
    tui::hist_nav(1); check(tv::inp[..] == "draft", "hist_nav newer from draft no-op");
    tui::hist_nav(-1); check(tv::inp[..] == "two", "hist_nav older");
    tui::hist_nav(-1); tui::hist_nav(-1); check(tv::inp[..] == "one", "hist_nav clamps oldest");
    tui::hist_nav(1); tui::hist_nav(1); check(tv::inp[..] == "draft" && tui::hist_idx == -1, "hist_nav back to draft");

    // ---------- /ui layouts ----------
    {   // replaying a saved session must not time its tools
        tv::clear_transcript(); tv::replaying = true;
        tv::add(tv::K_RUN, "bash\x1fls"); tv::finish_tool(true); tv::replaying = false;
        var n = 0; for c in tv::tr { if c == 0x1f { n++; } }
        check(n == 1, "a replayed tool row gets no duration");
    }
    {   // compact and focus keep the duration when the summary is long
        var long: u8[>..] = []; long.append("bash\x1f"); for k in 90 { long.push('x'); } long.append("\x1f0.4s");
        look::cur = look::COMPACT; tv::vl.clear(); tv::vo.clear(); tv::vg.clear();
        tv::render_seg(tv::K_OK, long, 100, false); check(ends_with(all_lines(), "0.4s\n"), "compact keeps the duration of a long tool row");
        look::cur = look::FOCUS; tv::vl.clear(); tv::vo.clear(); tv::vg.clear();
        tv::render_seg(tv::K_OK, long, 100, false); check(ends_with(all_lines(), "0.4s\n"), "focus keeps the duration of a long tool row");
        look::cur = look::CLASSIC;
    }
    {   // a card whose output is only blanks is not left open
        tv::clear_transcript(); look::cur = look::CARDS;
        tv::add(tv::K_RUN, "bash\x1fprintf"); tv::finish_tool(true); tv::add(tv::K_PREV, " \n ");
        tv::lc_dirty = true; tv::layout(100);
        let s = all_lines();
        check(find(s, "── bash") >= 0 && find(s, "╭─") < 0, "cards: no open frame for blank output");
        look::cur = look::CLASSIC; tv::clear_transcript(); tv::lc_dirty = true;
    }
    {   // only the project folder at the start of a path is cut
        tv::active = true; tv::files_root.clear(); tv::files_root.append("/a/b");
        var r1: u8[>..] = []; ui::rel("/a/b/cache/a/b/out.txt", r1);
        var r2: u8[>..] = []; ui::rel("cat /a/b/x.txt /a/bc/y", r2);
        var r3: u8[>..] = []; ui::rel("/outside/part+/a/b/f /x@/a/b/g é/a/b/h x=/a/b/i", r3);
        check(r3[..] == "/outside/part+/a/b/f /x@/a/b/g é/a/b/h x=i", str("project folder inside another path is kept: ", r3));
        tv::active = false; tv::files_root.clear();
        check(r1[..] == "cache/a/b/out.txt" && r2[..] == "cat x.txt /a/bc/y", str("project paths: ", r1, " | ", r2));
    }
    {   // a long path loses the project folder before it is cut, and tool output is shown as it is
        var root: u8[>..] = []; root.append("/r"); for k in 110 { root.push('x'); }
        tv::active = true; tv::files_root.clear(); tv::files_root.append(root);
        var sm: u8[>..] = []; ui::summarize_row(sm, str("{\"file_path\":\"", root, "/src/f.txt\"}"));
        tv::files_root.clear(); tv::files_root.append("/a/b");
        var ap: u8[>..] = []; ui::summarize(ap, "{\"command\":\"cd /tmp; rm /a/b/out.txt\"}");
        var ar: u8[>..] = []; ui::summarize_row(ar, "{\"command\":\"cd /tmp; rm /a/b/out.txt\"}");
        tv::files_root.clear(); tv::files_root.append(root);
        tv::clear_transcript();
        ui::tool_start("read", str("{\"file_path\":\"", root, "/c.ts\"}"));
        ui::tool_end("read", str("const root = \"", root, "/config\";"), false);
        ui::tool_start("write", "{}");
        ui::tool_end("write", str("created 3 bytes to ", root, "/x.txt"), false);
        ui::tool_start("edit", "{}");
        ui::tool_end("edit", "replaced 1 occurrence(s)\n@@ -1,3 +1,3 @@\n fn f() {\n-    old\n+    new\n     same\n", false);
        ui::tool_start("multiedit", "{\"file_path\":\"m1.txt\",\"edits\":[]}");
        ui::tool_end("multiedit", "applied 1 edit(s) to m1.txt", false);
        ui::tool_start("multiedit", "{\"file_path\":\"m2.txt\",\"edits\":[]}");
        ui::tool_end("multiedit", "applied 1 edit(s) to m2.txt", false);
        tv::active = false; tv::files_root.clear();
        print("");   // the calls above drew the window: start the results on a new line
        check(ap[..] == "cd /tmp; rm /a/b/out.txt", str("an approval question keeps the command as written: ", ap));
        check(ar[..] == "cd /tmp; rm out.txt", str("a tool row shortens the same command: ", ar));
        check(sm[..] == "src/f.txt", str("a long project path keeps its file name: ", sm));
        check(find(tv::tr, "const root = \"/rxxxxxxxxx") >= 0 && find(tv::tr, "const root = \"config") < 0, "tool output is not rewritten");
        check(find(tv::tr, "created 3 bytes to x.txt") >= 0, "the write status line is shortened");
        check(find(tv::tr, "\n fn f() {\n-    old\n+    new\n     same") >= 0, "diff context keeps its indentation");
        let ne = desk::edits.len;
        check(ne >= 2 && desk::edits[ne - 2].label[..] == "m1.txt" && desk::edits[ne - 1].label[..] == "m2.txt", "multiedits of two files are listed by file name");
        tv::clear_transcript();
    }
    {   // counts come from the whole output, also when the preview is cut and when a session is replayed
        var big: u8[>..] = []; big.append("created 9 bytes to big.txt\n@@ -0,0 +1,25 @@\n"); for k in 25 { big.append("+x\n"); }
        let was = look::workspace; tv::active = true; tv::replaying = true; tv::clear_transcript();
        ui::tool_start("write", "{\"file_path\":\"big.txt\"}"); ui::tool_end("write", big, false);
        ui::tool_start("bash", "{\"command\":\"git diff\"}"); ui::tool_end("bash", big, false);
        tv::replaying = false; tv::active = false;
        print("");   // as above: the calls drew the window
        check(find(tv::tr, "write\x1fbig.txt\x1f\x1f25 0") >= 0 && find(tv::tr, "git diff\x1f") < 0, "edit rows carry the counts of the whole diff, other tools none");
        for v in 1..3 {   // Focus and Minimal
            look::workspace = v; tv::lc_dirty = true; tv::layout(100);
            check(find(tv::vl, "+25") >= 0 && find(tv::vl, " −0") >= 0, str("a long edit shows its line counts in ", look::VIEWS[v]));
            if v == look::QUIET { check(find(tv::vl, "Write  ") >= 0, "a Focus edit row names the tool"); }
        }
        look::workspace = was; tv::clear_transcript();
    }
    {   // a long language name above plain code stays inside the width
        md::code_mode = 2;
        var src: u8[>..] = []; src.append("```"); for k in 40 { src.push('a'); } src.append("\nx\n```");
        var o:   u8[>..] = []; md::render(src, 20, o); md::code_mode = 0;
        var w = 0; each_split(o, '\n') { w = max(w, md::vis_width(it)); };
        check(w <= 20, str("language name fits the width (", w, ")"));
    }

    {   // Switching workspaces must not drop previews or the draft.
        tv::clear_transcript(); look::workspace = look::view_index("focus"); tv::set_input("draft");
        tv::add(tv::K_OK, "read\x1fa"); tv::add(tv::K_PREV, "hidden output");
        tv::add(tv::K_OK, "grep\x1fb"); tv::add(tv::K_PREV, "search output"); tv::layout(80);
        check(tv::links.len == 2 && find(tv::vl, "▶") >= 0, "Focus keeps separate disclosure rows");
        // the geometry a drawn frame would leave; earlier checks drew a longer transcript
        tv::mouse_x = 4; tv::mouse_y = tv::links[0].row + 1; tv::d_first = 0; tv::d_rows = 20; tv::mouse_btn = 0;
        tv::mouse_up = false; tv::mouse_event(); tv::mouse_up = true; tv::mouse_event(); tv::layout(80);
        check(find(tv::vl, "hidden output") >= 0 && find(tv::vl, "search output") < 0, "Focus click opens only the selected tool");
        tv::mouse_up = false; tv::mouse_event(); tv::mouse_up = true; tv::mouse_event(); tv::layout(80);
        tv::add(tv::K_FAIL, "bash\x1ftest"); tv::add(tv::K_PREV, "failed output"); tv::layout(80);
        check(find(tv::vl, "hidden output") < 0 && find(tv::vl, "failed output") >= 0, "Focus always shows failures");
        tv::edit_key(15); tv::layout(80);
        check(find(tv::vl, "hidden output") >= 0 && tv::inp == "draft", "Ctrl+O relayout preserves draft"); tv::edit_key(15);
        look::workspace = look::MINIMAL;
        for i in 35 { desk::record("edit", str("file", i), "@@ -1 +1 @@\n-old\n+new", true, false); }
        desk::record("write", "failed", "", false, false); tv::edit_key(16);
        check(desk::edits.len == 32 && desk::edits[desk::selected].label[..] == "file33", "recent edits are bounded and selectable");
        let plus, minus = desk::delta("- not a diff line\n@@ -1,2 +1,3 @@\n-old\n+new\n+more\n same\n");
        check(plus == 2 && minus == 1, "line counts come from the hunks only");
        for i in 2 { desk::record("edit", "file20", "@@ -1 +1 @@\n-old\n+new", true, false, plus, minus); }
        let last = desk::edits.len - 1;
        check(desk::edits.len == 32 && desk::selected == last && desk::edits[last].label[..] == "file20"
              && desk::edits[last].plus == 4 && desk::edits[last].minus == 2, "edits of one file share a row and add up");
        desk::record("bash", "go test", "", false, true);
        var panel: u8[>..] = []; tv::edits_panel(panel, 40, 25);
        check(find(panel, "✗") >= 0 && find(panel, " go test") >= 0 && find(panel, "\x1b[32m+new") >= 0, "Minimal test and diff previews");
        desk::record("edit", "indented", "  @@ -1,2 +1,2 @@\n       keep\n  -    a\n  +    b\n", true, false);
        panel.clear(); tv::edits_panel(panel, 40, 25);
        check(find(panel, "\x1b[2m1      keep") >= 0, "the sidebar diff numbers its lines and keeps their indentation");
        check(find(panel, "2 \x1b[0m\x1b[31m-    a") >= 0 && find(panel, "2 \x1b[0m\x1b[32m+    b") >= 0 && find(panel, "@@") < 0,
              "removed and added lines carry their numbers, without the hunk header");
        let diff_at = find(panel, "DIFF · indented"); let tests_at = find(panel, "TESTS"); let session_at = find(panel, " tokens");
        check(diff_at >= 0 && tests_at > diff_at && session_at > tests_at, "the sidebar shows the diff, then tests, then the session line");
        desk::record("edit", "src/tool/mod.goose", "", true, false); desk::record("edit", "src/provider/mod.goose", "", true, false);
        panel.clear(); tv::edits_panel(panel, 40, 25);
        check(find(panel, "tool/mod.goose") >= 0 && find(panel, "provider/mod.goose") >= 0 && find(panel, "src/") < 0,
              "changed files with the same name show their parent folder");
        check(find(panel, "❯ ") >= 0, "the selected file has a marker");
        check(!tv::edits_empty(), "the Minimal panel has something to show");
        check(find(panel, "CHANGES 32") >= 0 && find(panel, "WORKSPACE") < 0 && tv::panel_first == 2, "the sidebar starts with the changed files");
        look::workspace = look::SWARM;
        tv::todo.append("[x] one\n[ ] two\n");
        for rows in [12, 25] {
            panel.clear(); tv::swarm_panel(panel, 100, rows);
            check(find(panel, "AGENTS") < 0 && find(panel, "1 / 2") >= 0 && find(panel, "CHECKLIST") >= 0 && (count(panel) { c => c == '\n' }) <= rows, str("tasks without agents: steps and checklist, no empty table, ", rows, " rows"));
        }
        check(find(panel, "━") >= 0 && find(panel, "╌") >= 0, "the steps bar shows done and open steps with different shapes");
        tv::todo.clear();
        desk::publish("run\tfirst\t0\t0\nwait\tsecond\t0\t0\n"); tv::edit_key(14);
        desk::publish("ok\tfirst\t2\t0.01\nrun\tsecond\t1\t0\n"); desk::publish("");
        panel.clear(); tv::swarm_panel(panel, 40, 25);
        check(find(panel, "AGENT 02") >= 0 && find(panel, "Queued") >= 0 && find(panel, "Stopped") >= 0, "mission retains selected agent transitions after cancellation");
        check(find(panel, "■ Stopped") >= 0 && find(panel, "1 stopped") >= 0 && find(panel, "Failed") < 0 && find(panel, " failed") < 0,
              "a cancelled agent is stopped, not failed");
        desk::publish("run\tfirst\t3\t0\t2\t23:08:11 read a.txt\x1f23:08:12 bash make\n");
        panel.clear(); tv::swarm_panel(panel, 40, 25);
        check(find(panel, "Read") >= 0 && find(panel, "a.txt") >= 0 && find(panel, "Bash") >= 0 && find(panel, "23:08:12") >= 0,
              "Swarm lists the selected agent's tool calls");
        var many: u8[>..] = [];
        for i in 12 { many.append(str(if i == 8 { "err" } else if i == 5 { "ok" } else if i < 5 { "run" } else { "wait" }, "\tagent\t3\t0\t2\t23:08:11 read a.txt\n")); }
        desk::publish(many);
        panel.clear(); tv::swarm_panel(panel, 76, 11);   // what an 80x24 window leaves for the board
        check(find(panel, "1-7 of 12") >= 0 && find(panel, " 07  ") >= 0 && find(panel, " 08  ") < 0, "a small board gives its spare rows to the agents");
        check(find(panel, "Steps") < 0 && find(panel, "State") < 0 && tv::panel_first == 3, "and drops the steps and the column titles for them");
        check(find(panel, "AGENTS · 5 running · 1 done · ") >= 0 && find(panel, " · 5 queued · 1-7 of 12") >= 0, "the heading counts every state, then the visible range");
        check(find(panel, "1 failed (09)") >= 0, "a failed agent outside the visible rows is named");
        check(find(panel, "└ 01  ") >= 0 && find(panel, "Read") >= 0 && find(panel, "a.txt") >= 0, "a small board shows the selected agent's latest call");
        let small_rows = count(panel) { c => c == '\n' };
        check(small_rows <= 11, str("a small board fits its rows: ", small_rows));
        tv::todo.append("[x] one\n[ ] two\n"); panel.clear(); tv::swarm_panel(panel, 76, 11); tv::todo.clear();
        check(find(panel, "1 / 2") >= 0 && find(panel, "1-7 of 12") >= 0, "a small board keeps the checklist count");
        var over = 0;
        for rows in 6..41 { for width in [36, 76, 100] {
            panel.clear(); tv::swarm_panel(panel, width, rows);
            if (count(panel) { c => c == '\n' }) > rows { over++; }
        } }
        check(over == 0, str("12 agents fit a board of any size: ", over, " do not"));
        panel.clear(); tv::swarm_panel(panel, 100, 40);
        check(find(panel, " 12  ") >= 0 && find(panel, " of 12") < 0 && find(panel, "AGENT 01 · ACTIVITY") >= 0, "a tall board shows all agents and the activity box");
        let tall_rows = count(panel) { c => c == '\n' };
        check(tall_rows <= 40, str("a tall board fits its rows: ", tall_rows));
        tv::clear_transcript(); tv::clear_input(); look::workspace = 0;
        check(desk::agents.len == 0 && desk::edits.len == 0 && desk::tests.len == 0, "workspace data cleared with transcript");
        {   // two files whose labels are cut to the same text
            let cut = "a/very/long/name...";
            desk::record("edit", cut, "", true, false, 1, 0, "a/very/long/name_one"); desk::record("edit", cut, "", true, false, 2, 0, "a/very/long/name_two");
            desk::record("edit", cut, "", true, false, 4, 0, "a/very/long/name_one");
            check(desk::edits.len == 2 && desk::edits[1].plus == 5, "files with the same cut label stay apart, edits of one file add up");
            var n0: u8[>..] = []; tv::edit_name(0, n0); var n1: u8[>..] = []; tv::edit_name(1, n1);
            check(n0 == "name_two" && n1 == "name_one", "and are shown by their own names");
            desk::clear();
        }
        check(tv::edits_empty(), "the Minimal panel is empty without edits and test runs");
    }
    {   // the header shows a state only when it matters
        look::workspace = look::QUIET;
        tv::busy = false; tv::pk_on = false; tv::turn_failed = false;
        var idle: u8[>..] = []; tv::focus_header(idle, 100);
        tv::busy = true;
        var work: u8[>..] = []; tv::focus_header(work, 100);
        tv::pk_on = true;
        var asks: u8[>..] = []; tv::focus_header(asks, 100);
        tv::busy = false; tv::pk_on = false; tv::turn_failed = true;
        var bad: u8[>..] = []; tv::focus_header(bad, 100);
        tv::clear_transcript(); look::workspace = 0;
        check(find(idle, "jgoose") >= 0 && find(idle, "●") < 0, "an idle header shows no state");
        check(find(work, "● working") >= 0 && find(asks, "● needs an answer") >= 0 && find(bad, "● failed") >= 0, "header states: working, question, failed");
        check(!tv::turn_failed, "clearing the transcript clears the failed state");
    }
    {   // replies sit on a card: every row painted to the full width, one empty row above and below, also for partial text
        let was = theme::truecolor; theme::truecolor = true;
        let src = "# Top\n### Low\n- see `x` and [a link that is long enough to wrap](http://e.x/y) then more words\n> quoted\n```c\nint a = f(1); // ü\n```\nend";
        for v in 1..4 {
            look::workspace = v;
            var even = true;
            for n in 1..src.len + 1 {
                tv::clear_transcript(); tv::append(tv::K_TEXT, src[..n]); tv::layout(40);
                for i in 0..tv::vo.len {
                    var l: u8[>..] = []; vline(i, l);
                    if tv::cols(l) != 40 || !starts_with(l, "\x1b[48;2;31;42;32m\x1b[38;2;242;238;238m") { even = false; }
                    if (i == 0 || i == tv::vo.len - 1) && trim(strip(l)).len > 0 { even = false; }
                }
            }
            check(even, str("reply card is even for every partial reply in ", look::VIEWS[v]));
            let t = all_lines();
            check(find(t, "\n  Top\n  ### Low\n  • see x") >= 0 && find(t, "\n  │ quoted\n  ```c\n    int a = f(1); // ü\n  ```\n  end\n") >= 0, str("pi markdown in ", look::VIEWS[v], ": ", t));
            var f: u8[>..] = []; tv::on_surface(tv::vl, f);
            check(find(f, "\x1b[1;4;38;2;255;137;151mTop") >= 0 && find(f, "\x1b[38;2;201;168;124mx\x1b[38;2;242;238;238m") >= 0, "heading and inline code colours");
            check(find(f, "\x1b[24m\x1b[38;2;242;238;238m") >= 0 && find(f, "\x1b[23m\x1b[38;2;242;238;238m") >= 0 && find(f, "\x1b[39") < 0, "links and highlighted code go back to the card's text colour");
        }
        look::workspace = 0; tv::clear_transcript(); tv::append(tv::K_TEXT, "hi"); tv::layout(40);
        check(find(tv::vl, "\x1b[48;2;31;42;32m") >= 0 && tv::vo.len == 1 && !md::card, "older layouts: a background, but no empty card rows");
        // every row type has its own background, over the full width, in every workspace and in both themes
        let kinds = [tv::K_USER, tv::K_TEXT, tv::K_THINK, tv::K_RUN, tv::K_PREV, tv::K_INFO, tv::K_ERR];
        let was_light = theme::light;
        for th in 0..2 {
            theme::light = th == 1;
            var seen: u8[>..] = []; var own = true; var full = true;
            for k in kinds {
                var want: u8[>..] = []; theme::token(tv::row_token(k), want, true);
                if find(seen, want) >= 0 { own = false; }
                seen.append(want);
                for v in 0..4 {
                    look::workspace = v;
                    tv::vl.clear(); tv::vo.clear(); tv::vg.clear();
                    tv::render_seg(k, if k == tv::K_RUN { "bash\x1fls" } else { "some words that are long enough to need a second row" }, 40, false, tv::K_FAIL);
                    if tv::vo.len == 0 { full = false; }
                    for i in 0..tv::vo.len {
                        var l: u8[>..] = []; vline(i, l);
                        if tv::cols(l) != 40 || !starts_with(l, want) { full = false; }
                    }
                }
            }
            check(own, str("every row type has its own background, ", if th == 1 { "light" } else { "dark" }));
            check(full, str("row backgrounds fill the width in every workspace, ", if th == 1 { "light" } else { "dark" }));
        }
        theme::light = was_light; look::workspace = 0;
        var faint = true;   // the brown card used before was 62 away from the window colour, summed over red, green and blue
        for k in kinds {
            let c = theme::TOKEN_RGB[tv::row_token(k)]; let s = theme::TOKEN_RGB[theme::SURFACE];
            let dr = c / 65536 - s / 65536; let dg = c / 256 % 256 - s / 256 % 256; let db = c % 256 - s % 256;
            if max(dr, -dr) + max(dg, -dg) + max(db, -db) >= 62 { faint = false; }
        }
        check(faint, "dark row backgrounds are fainter than the old brown");
        tv::clear_transcript(); theme::truecolor = was;
    }
    {   // smooth streaming: the transcript has the whole text at once, the screen catches up step by step
        look::workspace = 0; tv::clear_transcript(); tv::busy = true; tv::pk_on = false;
        let full = "Ąžuolas 🪿 one two three four five six seven eight nine ten";
        tv::append(tv::K_TEXT, full);
        check(ends_with(tv::tr, full) && tv::hold == full.len, "streaming: the whole text is in the transcript, none of it is shown yet");
        var steps = 0; var whole = true; var moves = true;
        while tv::hold > 0 && steps < 1000 {
            let before = tv::hold;
            tv::reveal_t = ::clock() - 0.02;
            tv::reveal();
            if tv::hold >= before { moves = false; }
            if tv::hold > 0 && tv::is_cont(tv::tr[tv::tr.len - tv::hold]) { whole = false; }
            steps++;
        }
        check(tv::hold == 0 && moves && steps > 5, str("streaming: the text appears in several steps: ", steps));
        check(whole, "streaming: never stops inside a character");
        check(tv::reveal_step(10000, 0.033) > tv::reveal_step(100, 0.033) && tv::reveal_step(1, 0.0) == 1, "streaming: faster when more is waiting, never stuck");

        tv::hold = 3; tv::layout(80);
        let part = all_lines();
        tv::hold = 0; tv::layout(80);
        let done = all_lines();
        check(find(part, "nine") >= 0 && find(part, "ten") < 0 && find(done, "nine ten") >= 0, "streaming: only the revealed part is drawn");

        tv::append(tv::K_TEXT, " more"); tv::add(tv::K_INFO, "note");
        check(tv::hold == 0, "streaming: a new row shows everything before it");
        tv::append(tv::K_THINK, "some thinking"); tv::append(tv::K_TEXT, "ab");
        check(tv::hold == 2, "streaming: the answer shows all of the thinking before it");
        tv::pk_on = true; tv::reveal();
        check(tv::hold == 0, "streaming: a question shows everything");
        tv::pk_on = false; tv::append(tv::K_TEXT, "cd"); tv::busy = false; tv::reveal();
        check(tv::hold == 0, "streaming: the end of the turn shows everything");
        tv::append(tv::K_TEXT, "ef");
        check(tv::hold == 0, "streaming: text outside a turn is not held back");
        tv::clear_transcript();
    }
    {   // workspace frames bring their own colours: a keyword, a code background and raw ANSI red, on light and on dark
        let was = theme::truecolor; theme::truecolor = false; look::workspace = look::QUIET;
        let frame = "\x1b[38;5;176mfn\x1b[39;23m \x1b[48;5;235mx\x1b[0m \x1b[31mbad";
        theme::light = true;
        var lf: u8[>..] = []; tv::on_surface(frame, lf);
        theme::light = false;
        var df: u8[>..] = []; tv::on_surface(frame, df);
        var dm: u8[>..] = []; tv::on_surface("\x1b[2ma\x1b[22mb\x1b[0;2mc\x1b[0md \x1b[1me\x1b[22mf", dm);
        check(find(dm, "\x1b[2m") < 0 && find(dm, ";2m") < 0 && find(dm, "\x1b[38;5;247ma\x1b[22m\x1b[38;5;252mb") >= 0 && find(dm, "\x1b[38;5;247mc") >= 0 && find(dm, "e\x1b[22mf") >= 0,
              "dim text takes the secondary colour and ends in the normal one");
        var inp: u8[>..] = []; theme::token(theme::INPUT, inp, true); inp.append("y");
        var di:  u8[>..] = []; tv::on_surface(inp, di);
        theme::truecolor = true;
        var dt: u8[>..] = []; tv::on_surface(frame, dt);
        theme::truecolor = was; look::workspace = 0;
        check(starts_with(lf, "\x1b[48;5;231m\x1b[38;5;235m") && find(lf, "\x1b[38;5;90mfn\x1b[39;23m\x1b[38;5;235m") >= 0, "light frame: background, text and keyword");
        check(find(lf, "\x1b[48;5;255mx\x1b[0m\x1b[48;5;231m") >= 0 && find(lf, "\x1b[38;5;124mbad") >= 0, "light frame: code background, reset and error");
        check(starts_with(df, "\x1b[49m\x1b[38;5;252m") && find(df, "\x1b[38;5;176mfn") >= 0 && find(df, "\x1b[48;5;235mx") >= 0 && find(df, "\x1b[38;5;210mbad") >= 0,
              "dark frame: markdown colours stay, raw red becomes the error colour");
        check(find(di, "\x1b[49my") >= 0 && find(df, "\x1b[48;5;234m") < 0, "dark frame: window and composer use the terminal background");
        check(find(dt, "\x1b[48;2;43;40;36mx") >= 0, "dark frame, 24-bit: code background follows the theme");
    }
    var o9: u8[>..] = []; sys::run(str("rm -rf ", T), "/tmp", 10000, o9);
    if fails == 0 { print("ALL PASS"); } else { print(fails, " FAILED"); exit(1); }
}
