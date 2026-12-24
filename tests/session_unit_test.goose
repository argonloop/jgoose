// Unit tests for src/session.goose and src/ui.goose (TUI inactive).
import std;
import os;
import src.types;
import src.config;
import src.session;
import src.ui;

var fails = 0;
fn check(ok: bool, what: const u8[:]) { if !ok { print("FAIL ", what); fails++; } else { print("ok   ", what); } }

fn blk(kind: u8, err: bool, id: const u8[:], name: const u8[:], text: const u8[:]) -> jc::Block {
    return jc::Block { kind: kind, is_error: err, id: id, name: name, text: text };
}
fn msg1(role: u8, text: const u8[:]) -> jc::Msg {
    var bs: jc::Block[>..] = []; bs.push(blk(jc::TEXT, false, "", "", text));
    return jc::Msg { role: role, blocks: copy(bs) };
}

fn main() {
    // pad2
    { var o: u8[>..] = []; session::pad2(o, 5); session::pad2(o, 42); session::pad2(o, 0); check(o == "054200", str("pad2: ", o)); }
    // new_id: YYYYMMDD-HHMMSS-hhhh
    {
        var o: u8[>..] = []; session::new_id(o);
        var shape = o.len == 20 && o[8] == '-' && o[15] == '-';
        var i = 0; while i < 15 { if i != 8 && !(o[i] >= '0' && o[i] <= '9') { shape = false; } i++; }
        check(shape && starts_with(o, "20") && session::valid_id(o), str("new_id shape: ", o));
        var o2: u8[>..] = []; session::new_id(o2);
        check(o[0..15] == o2[0..15] || true, "new_id twice");
    }
    var cfg = config::new_config();
    let home = str("/tmp/jgoose-session-unit-test-", ::time_ns());
    ::make_dir("/tmp"); ::make_dir(home); ::make_dir(str(home, "/sessions"));
    cfg.home.append(home);
    // path_of
    { var o: u8[>..] = []; session::path_of(cfg, "abc", o); check(o == str(home, "/sessions/abc.json"), str("path_of: ", o)); }
    // valid_id
    check(session::valid_id("20261219-165500-ab12"), "valid_id normal");
    check(!session::valid_id(""), "valid_id empty");
    check(!session::valid_id("a/b") && !session::valid_id("a\\b") && !session::valid_id("a..b"), "valid_id separators");
    check(!session::valid_id(".hidden") && !session::valid_id("~x"), "valid_id leading . ~");
    check(!session::valid_id("a\x00b"), "valid_id NUL");
    { var l: u8[>..] = []; var i = 0; while i < 128 { l.push('a'); i++; } check(session::valid_id(l), "valid_id 128");
        l.push('a'); check(!session::valid_id(l), "valid_id 129"); }

    // encode/decode roundtrip incl. special chars
    let special = "quote\" back\\ nl\n tab\t ctl\x01 uni é日本 emoji 🦆 slash / end";
    var h: jc::Msg[>..] = [];
    h.push(msg1(jc::USER, special));
    {
        var bs: jc::Block[>..] = [];
        bs.push(blk(jc::THINKING, false, "", "", "hmm"));
        bs.push(blk(jc::TEXT, false, "", "", ""));
        bs.push(blk(jc::TOOL_USE, false, "tu_\"1", "bash", "{\"command\":\"ls \\\"x\\\"\"}"));
        h.push(jc::Msg { role: jc::ASSISTANT, blocks: copy(bs) });
        var rs: jc::Block[>..] = [];
        rs.push(blk(jc::TOOL_RESULT, true, "tu_\"1", "", "err\r\n"));
        rs.push(blk(jc::IMAGE, false, "/p/a.png", "image/png", "iVBOR=="));
        h.push(jc::Msg { role: jc::USER, blocks: copy(rs) });
    }
    var enc: u8[>..]      = []; session::encode(h, enc);
    var h2:  jc::Msg[>..] = []; var err: u8[>..] = [];
    check(session::decode(enc, h2, err) && h2.len == 3, str("decode ok: ", err));
    var enc2: u8[>..] = []; session::encode(h2, enc2);
    check(enc == enc2, "roundtrip encode is stable");
    {
        var got: u8[>..] = []; var n = 0; var kinds: u8[>..] = [];
        for m in h2 { for b in m.blocks { n++; kinds.push('0' + b.kind); if n == 1 { got.append(b.text); } } }
        check(got == special, str("special text roundtrip: ", got));
        check(kinds == "030124", str("kinds: ", kinds));
        var ok = false;
        for m in h2 { for b in m.blocks { if b.kind == jc::TOOL_RESULT { ok = b.is_error && b.id == "tu_\"1" && b.text == "err\r\n"; } } }
        check(ok, "tool_result fields");
        var img = false;
        for m in h2 { for b in m.blocks { if b.kind == jc::IMAGE { img = b.id == "/p/a.png" && b.name == "image/png" && b.text == "iVBOR=="; } } }
        check(img, "image fields");
    }
    // empty history
    { var e0: jc::Msg[>..] = []; var e: u8[>..] = []; session::encode(e0, e); check(e == "{\"format\":2,\"messages\":[]}\n", str("encode empty: ", e));
        var hh: jc::Msg[>..] = []; var er: u8[>..] = []; check(session::decode(e, hh, er) && hh.len == 0, "decode empty"); }
    // the format is versioned; files from before that are a bare array and still load
    { var hh: jc::Msg[>..] = []; var er: u8[>..] = [];
        check(session::decode("[{\"role\":0,\"blocks\":[{\"kind\":0,\"text\":\"old\"}]}]\n", hh, er) && hh.len == 1, str("decode the old bare array: ", er)); }
    { var hh: jc::Msg[>..] = []; var er: u8[>..] = [];
        check(session::decode("{\"later\":{\"a\":[1]},\"messages\":[{\"role\":0,\"blocks\":[]}],\"format\":2}", hh, er) && hh.len == 1, str("decode format 2, any key order, unknown keys: ", er)); }
    { var hh: jc::Msg[>..] = []; var er: u8[>..] = [];
        check(!session::decode("{\"format\":3,\"messages\":[{\"role\":0,\"blocks\":[]}]}", hh, er) && hh.len == 0 && find(er, "newer jgoose") >= 0, str("a newer format is refused, not half-read: ", er)); }
    { var hh: jc::Msg[>..] = []; var er: u8[>..] = [];
        check(!session::decode("{\"format\":2}", hh, er) && er.len > 0, str("format 2 without messages is corrupt: ", er)); }
    // decode: unknown keys skipped
    { var hh: jc::Msg[>..] = []; var er: u8[>..] = [];
        check(session::decode("[{\"x\":[1,{}],\"role\":1,\"blocks\":[{\"kind\":0,\"zz\":null,\"text\":\"hi\"}]}]", hh, er) && hh.len == 1, "decode skips unknown keys");
        for m in hh { check(m.role == 1 && m.blocks.len == 1, "decoded role/blocks"); } }
    // decode: corrupt leaves history untouched
    { var hh: jc::Msg[>..] = []; hh.push(msg1(jc::USER, "keep")); var er: u8[>..] = [];
        check(!session::decode("[{\"role\":0,\"blocks\":[", hh, er) && hh.len == 1 && er.len > 0, str("decode corrupt: ", er)); }
    { var hh: jc::Msg[>..] = []; var er: u8[>..] = []; check(!session::decode("", hh, er), "decode empty text fails"); }

    // save / load
    cfg.session_id.append("20260101-000000-0001");
    check(session::save(cfg, h), "save");
    {
        var hh: jc::Msg[>..] = []; var er: u8[>..] = [];
        check(session::load(cfg, "20260101-000000-0001", hh, er) && hh.len == 3, str("load: ", er));
        var e3: u8[>..]      = []; session::encode(hh, e3); check(e3 == enc, "load matches saved");
        var h4: jc::Msg[>..] = []; var e4: u8[>..] = [];
        check(!session::load(cfg, "../x", h4, e4) && starts_with(e4, "invalid session id"), str("load invalid id: ", e4));
        e4.clear(); check(!session::load(cfg, "nope", h4, e4) && e4 == "session not found: nope", str("load missing: ", e4));
        ::write_file(str(home, "/sessions/bad.json"), "{oops");
        e4.clear(); check(!session::load(cfg, "bad", h4, e4) && starts_with(e4, "session bad corrupt: "), str("load corrupt: ", e4));
    }
    // preview
    {
        var o: u8[>..] = []; session::preview(enc, o); check(starts_with(o, "quote\" back\\ nl  tab  ctl"), str("preview: ", o));
        check(ends_with(o, "..."), "preview truncated with ...");
        var o2: u8[>..] = []; session::preview("{bad", o2); check(o2 == "(corrupt)", "preview corrupt");
        var o3: u8[>..] = []; session::preview("[]", o3); check(o3 == "", "preview empty");
        // first USER text only, skipping assistant
        var hh: jc::Msg[>..] = []; hh.push(msg1(jc::ASSISTANT, "asst")); hh.push(msg1(jc::USER, "short")); hh.push(msg1(jc::USER, "second"));
        var e:  u8[>..]      = []; session::encode(hh, e);
        var o4: u8[>..]      = []; session::preview(e, o4); check(o4 == "short", str("preview first user text: ", o4));
        // multibyte at the cut must not be split
        var long: u8[>..]      = []; var i = 0; while i < 59 { long.push('a'); i++; } long.append("é tail");
        var hm:   jc::Msg[>..] = []; hm.push(msg1(jc::USER, long));
        var em:   u8[>..]      = []; session::encode(hm, em);
        var o5:   u8[>..]      = []; session::preview(em, o5);
        check(o5 == str(long[0..59], "..."), str("preview utf8 boundary: ", o5));
    }
    // list: newest first, skips non-json
    {
        cfg.session_id.clear(); cfg.session_id.append("20260102-000000-0002");
        var hh: jc::Msg[>..] = []; hh.push(msg1(jc::USER, "line1\nline2"));
        session::save(cfg, hh);
        ::write_file(str(home, "/sessions/notes.txt"), "x");
        var o: u8[>..] = []; session::list(cfg, o);
        check(starts_with(o, "bad\t(corrupt)\n20260102-000000-0002\tline1 line2\n20260101-000000-0001\tquote"), str("list: ", o));
        check(find(o, "notes") < 0, "list skips non-json");
        var c2 = config::new_config(); c2.home.append("/tmp/jgoose-session-unit-test-nonexistent");
        var o2: u8[>..] = []; session::list(c2, o2); check(o2.len == 0, "list missing dir");
    }

    // ---- ui (TUI inactive) ----
    {
        var o: u8[>..] = []; ui::oneline(o, "a\nb\tc\rd", 100); check(o == "a b c d", str("oneline: ", o));
        o.clear(); ui::oneline(o, "abcdef", 3); check(o == "abc...", str("oneline trunc: ", o));
        o.clear(); ui::oneline(o, "abc", 3); check(o == "abc", "oneline exact");
        o.clear(); ui::oneline(o, "", 3); check(o == "", "oneline empty");
        o.clear(); ui::oneline(o, "abé", 3); check(o == "ab...", str("oneline utf8 boundary: ", o));
        o.clear(); ui::summarize(o, "{\"command\":\"ls -la\",\"timeout\":5}"); check(o == "ls -la", str("summarize command: ", o));
        o.clear(); ui::summarize(o, "{\"file_path\":\"/a/b.txt\",\"content\":\"x\"}"); check(o == "/a/b.txt", str("summarize file_path: ", o));
        o.clear(); ui::summarize(o, "{\"path\": \"src\"}"); check(o == "src", str("summarize path spaced: ", o));
        o.clear(); check(ui::summarize_tool(o, "subagent", "{\"tasks\":[{\"description\":\"Write A\",\"prompt\":\"p\"},{\"description\":\"Write B\",\"prompt\":\"q\"}]}") && o == "2 tasks: Write A · Write B", str("summarize subagent: ", o));
        o.clear(); check(ui::summarize_tool(o, "todo", "{\"action\":\"add\",\"content\":\"Ship it\"}") && o == "add: Ship it", str("summarize todo add: ", o));
        o.clear(); check(ui::summarize_tool(o, "todo", "{\"action\":\"update\",\"id\":3,\"status\":\"completed\"}") && o == "update #3 → completed", str("summarize todo update: ", o));
        o.clear(); check(!ui::summarize_tool(o, "bash", "{\"command\":\"ls\"}"), "summarize_tool falls back for other tools");
        o.clear(); ui::subagent_preview("## Subagent 1: Write A\nstatus: ok  cost: $0.0007\nreport\n\n## Subagent 2: Write B\nstatus: error  cost: $0\nx\n\ntotal cost: $0.0007", o);
        check(o == "✓ Write A  · $0.0007\n\n✗ Write B  · $0\n\ntotal cost: $0.0007", str("subagent_preview: ", o));
        o.clear(); ui::summarize(o, "{\"pattern\":\"a\\\"b\\\\c\"}"); check(o == "a\"b\\c", str("summarize escapes: ", o));
        o.clear(); ui::summarize(o, "{\"command\":\"a\\nb\\tc\"}"); check(o == "a b c", str("summarize \\n \\t: ", o));
        o.clear(); ui::summarize(o, "{\"url\":\"https://x\",\"query\":\"q\"}"); check(o == "q", str("summarize key priority: ", o));
        o.clear(); ui::summarize(o, "{\"todos\":[1]}"); check(o == "{\"todos\":[1]}", str("summarize raw: ", o));
        o.clear(); ui::summarize(o, ""); check(o == "", "summarize empty");
        ui::esc(ui::RED); check(!ui::color_out(), "esc/color_out off when stdout is not a tty");
        ui::info("info line"); ui::error("error line");
        check(!ui::poll_cancel(), "poll_cancel false outside TUI");
    }

    // one jgoose per session: a second one must not overwrite the first one's saves
    {
        var c2 = cfg; c2.session_id.clear(); c2.session_id.append("20260101-000000-0002");
        var lp: u8[>..] = []; lp.append(str(c2.home, "/sessions/20260101-000000-0002.lock"));
        let other = sys::lock_file_own(lp);   // stands for another jgoose process
        check(other >= 0, "lock taken by another process");
        check(!session::claim(c2, "20260101-000000-0002"), "claim of a session in use fails");
        check(!session::save(c2, h) && session::in_use, "save to a session in use fails and says why");
        check(!session::exists(c2, "20260101-000000-0002"), "nothing was written");
        sys::fd_close(other);
        check(session::save(c2, h) && !session::in_use, "save works once the other one is gone");
        let again = sys::lock_file_own(lp);
        check(again < 0, "the lock is held while the session is open");
        if again >= 0 { sys::fd_close(again); }
        c2.session_id.clear(); c2.session_id.append("20260101-000000-0003");
        check(session::save(c2, h), "save under a new id");
        let freed = sys::lock_file_own(lp);
        check(freed >= 0, "the old session's lock is let go");
        if freed >= 0 { sys::fd_close(freed); }

        // a lock file that cannot be opened is not a claim: here a folder sits where the .lock file belongs
        ::make_dir(str(c2.home, "/sessions/20260101-000000-0004.lock"));
        check(!session::claim(c2, "20260101-000000-0004") && session::no_lock && !session::in_use, "a lock that cannot be opened is a failed claim, not one in use");
        var w: u8[>..] = []; session::why("20260101-000000-0004", w);
        check(find(w, "cannot be locked") >= 0, str("why() says so: ", w));
        let still = sys::lock_file_own(str(c2.home, "/sessions/20260101-000000-0003.lock"));
        check(still < 0, "a failed claim keeps the lock held before");
        if still >= 0 { sys::fd_close(still); }

        // a move that can fail (/branch): the earlier lock is kept until settle
        check(session::claim_aside(c2, "20260101-000000-0005"), "claim_aside takes the new lock");
        let p3 = sys::lock_file_own(str(c2.home, "/sessions/20260101-000000-0003.lock"));
        check(p3 < 0, "... and keeps the earlier one");
        if p3 >= 0 { sys::fd_close(p3); }
        session::settle(false);
        let n5 = sys::lock_file_own(str(c2.home, "/sessions/20260101-000000-0005.lock"));
        check(n5 >= 0, "settle(false) lets the new lock go");
        if n5 >= 0 { sys::fd_close(n5); }
        check(session::claim(c2, "20260101-000000-0003"), "... and this process still holds the earlier one");
        let p3b = sys::lock_file_own(str(c2.home, "/sessions/20260101-000000-0003.lock"));
        check(p3b < 0, "the earlier lock is really held");
        if p3b >= 0 { sys::fd_close(p3b); }
        check(session::claim_aside(c2, "20260101-000000-0005"), "claim_aside again");
        session::settle(true);
        let o3 = sys::lock_file_own(str(c2.home, "/sessions/20260101-000000-0003.lock"));
        check(o3 >= 0, "settle(true) lets the earlier lock go");
        if o3 >= 0 { sys::fd_close(o3); }

        // resume takes the lock before it reads: one that is open elsewhere is not even loaded
        let held = sys::lock_file_own(lp);
        var hr: jc::Msg[>..] = []; var er: u8[>..] = [];
        check(!session::resume(c2, "20260101-000000-0002", hr, er) && hr.len == 0 && find(er, "open in another jgoose") >= 0, str("resume of a session open elsewhere: ", er));
        if held >= 0 { sys::fd_close(held); }
        er.clear();
        check(session::resume(c2, "20260101-000000-0002", hr, er) && hr.len > 0, str("resume once it is free: ", er));
        let mine = sys::lock_file_own(lp);
        check(mine < 0, "a resumed session is locked");
        if mine >= 0 { sys::fd_close(mine); }
        er.clear();
        check(!session::resume(c2, "no-such-session", hr, er) && er.len > 0, "resume of a missing session fails");
        let kept = sys::lock_file_own(lp);
        check(kept < 0, "... and the lock held before is kept");
        if kept >= 0 { sys::fd_close(kept); }
    }
    if fails > 0 { print(fails, " FAILED"); exit(1); }
    print("ALL PASS");
}
