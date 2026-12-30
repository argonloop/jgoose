// Unit tests for src/signal.goose: message filter, splitting, and the connection against a fake signal-cli.
// No real account is used: the test stops if the fake is not the signal-cli that would run.
// Run from repo root: ./tests/signal_unit_test
import std;
import os;
import src.types;
import src.sys;
import src.signal;

let ME:    const u8[:] = "+15550100123";
let OTHER: const u8[:] = "+15550199999";
let OWN:   const u8[:] = "+15550100123\n11111111-2222-4333-8444-555555555555\n";
let DIR:   const u8[:] = "/tmp/jgoose-signal-unit-test";

var fails = 0;
fn check(ok: bool, what: const u8[:], got: const u8[:]) {
    if ok { print("ok   ", what); } else { print("FAIL ", what, ": ", got); fails++; }
}

// A message the account src sent to dest, as a linked device sees it. msg is JSON-escaped text, extra more members.
fn note(src: const u8[:], dest: const u8[:], ts: i64, msg: const u8[:], extra: const u8[:]) -> u8[>..] {
    return str("{\"jsonrpc\":\"2.0\",\"method\":\"receive\",\"params\":{\"subscription\":0,\"result\":{\"envelope\":{\"source\":\"", src,
               "\",\"syncMessage\":{\"sentMessage\":{\"destination\":\"", dest, "\",\"timestamp\":", ts, ",\"message\":\"", msg, "\"", extra, "}}}}}}");
}
// A normal message from src.
fn direct(src: const u8[:], ts: i64, msg: const u8[:]) -> u8[>..] {
    return str("{\"jsonrpc\":\"2.0\",\"method\":\"receive\",\"params\":{\"envelope\":{\"source\":\"", src,
               "\",\"dataMessage\":{\"timestamp\":", ts, ",\"message\":\"", msg, "\"}}}}");
}

fn verdict(line: const u8[:], owner: const u8[:]) -> u8[>..] {
    var out: u8[>..] = [];
    if !sig::accept(line, OWN, owner, "", 1000, out) { return str("ignored"); }
    return str("got: ", out);
}
fn expect(line: const u8[:], owner: const u8[:], want: const u8[:], what: const u8[:]) {
    let v = verdict(line, owner);
    check(v == want, what, v);
}

// A message the account src sent to group gid, as a linked device sees it: a group message has no destination.
fn group_note(src: const u8[:], gid: const u8[:], ts: i64, msg: const u8[:]) -> u8[>..] {
    return str("{\"jsonrpc\":\"2.0\",\"method\":\"receive\",\"params\":{\"subscription\":0,\"result\":{\"envelope\":{\"source\":\"", src,
               "\",\"syncMessage\":{\"sentMessage\":{\"destination\":null,\"timestamp\":", ts, ",\"message\":\"", msg,
               "\",\"groupInfo\":{\"groupId\":\"", gid, "\",\"type\":\"DELIVER\"}}}}}}}");
}
// The same as expect, for a session whose group is G1=.
fn expect_group(line: const u8[:], want: const u8[:], what: const u8[:]) {
    var out: u8[>..] = [];
    var v:   u8[>..] = [];
    if sig::accept(line, OWN, "", "G1=", 1000, out) { v.append("got: "); v.append(out); } else { v.append("ignored"); }
    check(v == want, what, v);
}

fn test_group_filter() {
    expect_group(group_note(ME, "G1=", 2000, "fix the tests"), "got: fix the tests", "group: no prefix needed");
    expect_group(group_note(ME, "G1=", 2000, "g fix it"), "got: fix it", "group: a prefix does no harm");
    expect_group(group_note(ME, "G2=", 2000, "fix it"), "ignored", "group: another group");
    expect_group(group_note(OTHER, "G1=", 2000, "fix it"), "ignored", "group: another sender");
    expect_group(group_note(ME, "G1=", 999, "fix it"), "ignored", "group: old message");
    expect_group(group_note(ME, "G1=", 2000, "🪿 done"), "ignored", "group: own reply");
    expect_group(note(ME, ME, 2000, "g hi", ""), "ignored", "group: Note to Self does not count");
    expect_group(direct(OTHER, 2000, "fix it"), "ignored", "group: direct message from another person");
    expect(group_note(ME, "G1=", 2000, "g hi"), "", "ignored", "Note to Self mode: a group does not count");

    check(!sig::group_gone("[{\"id\":\"G1=\",\"isMember\":true}]", "G1="), "group gone: no, still a member", "");
    check(sig::group_gone("[{\"id\":\"G2=\",\"isMember\":true},{\"id\":\"G1=\",\"isMember\":false}]", "G1="), "group gone: yes, not a member any more", "");
    check(sig::group_gone("[{\"id\":\"G2=\",\"isMember\":true}]", "G1="), "group gone: yes, not in the list", "");
    check(!sig::group_gone("", "G1=") && !sig::group_gone("{}", "G1="), "group gone: unknown without a list", "");

    var p: u8[>..] = [];
    sig::place_of("/home/me/lab/jgoose", p);
    check(p == "lab/jgoose", "group name: last two folders", p);
    sig::place_of("/home/averyveryverylongparent/proj", p);
    check(p == "proj", "group name: only the last folder when two are too long", p);
}

fn test_filter() {
    expect(note(ME, ME, 2000, "g fix the tests", ""), "", "got: fix the tests", "note to self with g");
    expect(note(ME, ME, 1000, "G stop", ""), "", "got: stop", "capital G, sent exactly at the start");
    expect(note(ME, ME, 2000, "g a\\nb \\\"c\\\"", ""), "", "got: a\nb \"c\"", "JSON escapes are decoded");
    expect(note(ME, ME, 2000, "g a\\u0000b", ""), "", "got: ab", "0x00 cannot split a message");
    expect(note("11111111-2222-4333-8444-555555555555", ME, 2000, "g hi", ""), "", "got: hi", "account named by its ACI");
    expect(note(ME, ME, 2000, "fix the tests", ""), "", "ignored", "no prefix");
    expect(note(ME, ME, 2000, "git status", ""), "", "ignored", "a word starting with g");
    expect(note(ME, ME, 2000, "g   ", ""), "", "ignored", "prefix without text");
    expect(note(ME, ME, 999, "g hi", ""), "", "ignored", "sent before the start");
    expect(note(OTHER, ME, 2000, "g hi", ""), "", "ignored", "wrong sender");
    expect(note(ME, OTHER, 2000, "g hi", ""), "", "ignored", "sent to somebody else");
    expect(note(ME, ME, 2000, "g hi", ",\"groupInfo\":{\"groupId\":\"x\"}"), "", "ignored", "group");
    expect(note(ME, ME, 2000, "🪿 done", ""), "", "ignored", "own reply");
    expect(note(ME, ME, 2000, "🤖 done", ""), "", "ignored", "jcode reply");
    expect(direct(OTHER, 2000, "g hi"), "", "ignored", "message from another person");
    expect("{\"method\":\"receive\"}", "", "ignored", "no params");
    expect("{not json", "", "ignored", "malformed");

    // jgoose has its own number
    expect(direct(OTHER, 2000, "fix it"), OTHER, "got: fix it", "owner needs no prefix");
    expect(direct("+15550177777", 2000, "fix it"), OTHER, "ignored", "own number: wrong sender");
    expect(direct(OTHER, 999, "fix it"), OTHER, "ignored", "own number: old message");
    expect(direct(OTHER, 2000, "🤖 done"), OTHER, "ignored", "own number: agent reply");
    expect(note(ME, ME, 2000, "g hi", ""), OTHER, "ignored", "own number: note to self does not count");
}

fn test_cut() {
    check(sig::cut("abc", 10) == 3, "cut: short text stays whole", "");
    check(sig::cut("aéb", 2) == 1, "cut: not inside a character", "");
    check(sig::cut("aaaa\nbbbb\ncc", 8) == 5, "cut: at a line break", "");
    var s: u8[>..] = []; s.push('x');
    var i = 0;
    while i < 1000 { s.append("ė🪿"); i++; }
    var at = 0; var parts = 0; var good = true;
    while at < s.len && parts < 100 {
        let n = sig::cut(s[at..s.len], sig::PART);
        if n <= 0 || n > sig::PART || (s[at] & 0xC0) == 0x80 { good = false; break; }
        at += n; parts++;
    }
    check(good && at == s.len && parts == 4, "cut: long text in whole characters", str(parts, " parts, ", at, " of ", s.len, " bytes"));
}

fn test_kinds() {
    check(sig::kind_of("fix the tests") == sig::PROMPT, "kind: prompt", "");
    check(sig::kind_of(" Stop ") == sig::STOP && sig::kind_of("STATUS") == sig::STATUS && sig::kind_of("help") == sig::HELP, "kind: words in any case", "");
    check(sig::kind_of("stop the server") == sig::PROMPT, "kind: a sentence starting with stop is a prompt", "");
    check(sig::kind_of("/clear") == sig::REFUSED && sig::kind_of("!ls") == sig::REFUSED && sig::kind_of(" # note") == sig::REFUSED, "kind: laptop-only lines", "");

    // The link is off here, so no reply is sent.
    var m: u8[>..] = [];
    sig::take("!ls"); sig::take("/clear"); sig::take("#note"); sig::take("status"); sig::take("help");
    check(!sig::next(m), "take: only prompts reach the inbox", m);
    m.clear();
    sig::working = false;
    sig::take("one"); sig::take("stop");
    let idle = sig::take_stop();
    check(!idle && !sig::next(m), "take: stop while idle drops waiting prompts, cancels nothing", m);
    m.clear();
    sig::working = true;
    sig::take("two"); sig::take("stop"); sig::take("three");
    let first = sig::take_stop();
    let again = sig::take_stop();
    check(first && !again, "take: stop during a turn is reported once", "");
    check(sig::next(m) && m == "three", "take: a prompt sent after stop stays", m);
    sig::working = false;
}

fn test_account() {
    let two = "[{\"number\":\"+15550100123\",\"aci\":\"A1\"},{\"number\":null,\"aci\":\"B2\"}]";
    var a: u8[>..] = []; var ids: u8[>..] = [];
    check(!sig::pick_account(two, "", a, ids), "account: two linked, none named", a);
    a.clear(); ids.clear();
    check(sig::pick_account(two, "B2", a, ids) && a == "B2", "account: named by ACI, no number", a);
    a.clear(); ids.clear();
    check(!sig::pick_account("[]", "", a, ids), "account: none linked", a);
}

// Number of messages in the inbox.
fn inbox_count() -> i64 { return count(sig::inbox) { c => c == 0 }; }

// Which texts count as an answer to an approval question.
fn test_answers() {
    var c: u8[>..] = [];
    check(sig::answer_of(" Yes 0420 ", c) == sig::YES && c == "0420", "answer: yes with a code", c);
    c.clear();
    check(sig::answer_of("no 1234", c) == sig::NO && c == "1234", "answer: no with a code", c);
    c.clear();
    check(sig::answer_of("yes", c) == sig::YES && c.len == 0, "answer: yes without a code", c);
    c.clear();
    check(sig::answer_of("yes please", c) == sig::NONE && sig::answer_of("no 12345", c) == sig::NONE && sig::answer_of("yes 12a4", c) == sig::NONE
          && sig::answer_of("yesterday", c) == sig::NONE, "answer: other texts are not answers", c);
}

// What signal-cli answers to request id: sent, or an error.
fn sent_reply(id: i64, ok: bool) {
    if ok { sig::handle(str("{\"jsonrpc\":\"2.0\",\"result\":{\"timestamp\":1},\"id\":", id, "}")); }
    else { sig::handle(str("{\"jsonrpc\":\"2.0\",\"error\":{\"code\":-1,\"message\":\"x\"},\"id\":", id, "}")); }
}
// Confirms every part of the open question.
fn confirm_ask() {
    var id = sig::ask_first;
    let end = sig::ask_last;
    while id < end { sent_reply(id, true); id++; }
}

// Approval questions. The link must be on.
fn test_ask() {
    sig::from_phone = false;
    check(!sig::ask("Run this?", "ls"), "ask: a laptop turn does not ask the phone", "");
    sig::from_phone = true;

    let opened = sig::ask("Run this?", "ls -la");
    var code: u8[>..] = []; code.append(sig::ask_code);
    check(opened && code.len == 4, "ask: a question gets a code of 4 digits", code);
    guard code.len == 4 else { sig::from_phone = false; return; }
    let wrong = str(if code[0] == '0' { "1" } else { "0" }, code[1..]);
    sig::take(str("yes ", wrong)); sig::take("yes");
    check(sig::ask_answer == sig::NONE, "ask: a wrong or missing code approves nothing", "");
    sig::take(str("yes ", code));
    check(sig::ask_answer == sig::NONE, "ask: an answer does not count before the question is confirmed", "");
    confirm_ask();
    check(sig::ask_answer == sig::YES, "ask: the right code approves", "");
    sig::take(str("no ", code));
    check(sig::ask_answer == sig::YES && sig::ask_code.len == 0, "ask: a code works once", "");
    sig::close_ask(true);

    let second = sig::ask("Run this?", "rm x");
    var code2: u8[>..] = []; code2.append(sig::ask_code);
    sig::take(str("yes ", code));
    check(second && code2 != code && sig::ask_answer == sig::NONE, "ask: the code of an earlier question does not fit", "");
    confirm_ask();
    sig::take(str("no ", code2));
    check(sig::ask_answer == sig::NO, "ask: no denies", "");
    sig::close_ask(false);

    let third = sig::ask("Run this?", "ls");
    var code3: u8[>..] = []; code3.append(sig::ask_code);
    sig::close_ask(true);   // answered on the laptop
    sig::take(str("yes ", code3));
    check(third && sig::ask_answer == sig::NONE, "ask: too late after the laptop answered", "");

    var big: u8[>..] = [];
    var i = 0; while i <= sig::ASK_MAX { big.push('b'); i++; }
    check(!sig::ask("Run this?", big) && sig::ask_code.len == 0, "ask: a text too long to send stays on the laptop", "");

    let fourth = sig::ask("Run this?", "ls");
    var code4: u8[>..] = []; code4.append(sig::ask_code);
    let failed = str("{\"jsonrpc\":\"2.0\",\"error\":{\"code\":-1,\"message\":\"x\"},\"id\":", sig::ask_first, "}");
    sig::handle(failed);
    sig::take(str("yes ", code4));
    check(fourth && sig::ask_last == 0 && sig::ask_answer == sig::NONE, "ask: a question that was not delivered cannot be answered", "");

    // a question in two parts: the answer comes first, then the second part is confirmed and the first one fails
    var two: u8[>..] = [];
    i = 0; while i < 3000 { two.push('c'); i++; }
    let fifth = sig::ask("Run this?", two);
    var code5: u8[>..] = []; code5.append(sig::ask_code);
    let part = sig::ask_first;
    check(fifth && sig::ask_left == 2, "ask: a long question has two parts to confirm", str(sig::ask_left));
    sig::take(str("yes ", code5));
    sent_reply(part + 1, true);
    check(sig::ask_answer == sig::NONE, "ask: one confirmed part of two is not enough", "");
    sent_reply(part, false);
    check(sig::ask_answer == sig::NONE && sig::ask_held == sig::NONE && sig::ask_last == 0, "ask: a failed part drops the answer that was held", "");

    // both answers come before the question is confirmed: the no wins in either order
    let no_first = sig::ask("Run this?", "ls");
    var code6: u8[>..] = []; code6.append(sig::ask_code);
    sig::take(str("no ", code6)); sig::take(str("yes ", code6));
    confirm_ask();
    check(no_first && sig::ask_answer == sig::NO, "ask: a yes does not replace a no that is held", "");
    sig::close_ask(false);
    let yes_first = sig::ask("Run this?", "ls");
    var code7: u8[>..] = []; code7.append(sig::ask_code);
    sig::take(str("yes ", code7)); sig::take(str("no ", code7));
    confirm_ask();
    check(yes_first && sig::ask_answer == sig::NO, "ask: a no replaces a yes that is held", "");
    sig::close_ask(false);

    // only one code was never given out: it is the next one, and after it only the laptop can approve
    i = 0; while i < 10000 { sig::used_codes[i] = 1; i++; }
    sig::used_codes[1234] = 0;
    let sixth = sig::ask("Run this?", "ls");
    check(sixth && sig::ask_code == "1234", "ask: a code is never given out twice", sig::ask_code);
    sig::close_ask(false);
    check(!sig::ask("Run this?", "ls") && sig::ask_code.len == 0, "ask: without an unused code only the laptop can approve", sig::ask_code);
    sig::used_codes.clear();

    var m: u8[>..] = [];
    check(!sig::next(m), "ask: answers never become prompts", m);
    sig::from_phone = false;
}

// Polls until the link is on or off, at most 10 seconds.
fn settle() {
    var i = 0;
    while i < 200 && sig::state != sig::ON && sig::state != sig::OFF { sig::poll(); ::sleep_ms(50); i++; }
}

// Number of requests the fake got that contain both texts.
fn count_req(a: const u8[:], b: const u8[:]) -> i64 {
    var req: u8[>..] = []; ::read_file(str(DIR, "/requests"), req);
    var n = 0;
    each_split(req, '\n') { if find(it, a) >= 0 && find(it, b) >= 0 { n++; } };
    return n;
}
// Waits until there are n of them, at most 5 seconds.
fn wait_req(a: const u8[:], b: const u8[:], n: i64) -> bool {
    var i = 0;
    while i < 100 && count_req(a, b) < n { ::sleep_ms(50); i++; }
    return count_req(a, b) == n;
}

// The group of a session. Uses the fake signal-cli of test_link, which names new groups G1=, G2=, ...
fn test_group() {
    let LATE = 9999999999999;
    let TO1: const u8[:] = "\"groupId\":\"G1=\"";
    let TO2: const u8[:] = "\"groupId\":\"G2=\"";
    let TO3: const u8[:] = "\"groupId\":\"G3=\"";
    ::delete_file(str(DIR, "/requests"));
    sys::setenv("FAKE_MODE", "group");
    var cfg = jc::Config { provider: "", model: "", api_key: "", base_url: "", max_tokens: 0, cwd: "/home/me/lab/jgoose", home: "", session_id: "S1",
                           auto_approve: false, mode: jc::MODE_NORMAL, verbose: false };
    var err: u8[>..] = [];
    check(sig::start(cfg, err), "group: start", err);
    settle();
    var st: u8[>..] = []; sig::status(st);
    check(sig::state == sig::ON && sig::group == "G1=", "group: created", st);
    check(find(st, "\"jgoose: lab/jgoose\"") >= 0, "group: status names the chat", st);
    check(count_req("\"name\":\"jgoose: lab/jgoose\"", "\"setPermissionAddMember\":\"only-admins\"") == 1, "group: name and permission in the request", "");
    check(wait_req("🪿 Connected to lab/jgoose", TO1, 1), "group: first message", "");

    var m: u8[>..] = [];
    sig::handle(note(ME, ME, LATE, "g elsewhere", ""));
    sig::handle(group_note(ME, "G1=", LATE, "fix it"));
    check(sig::next(m) && m == "fix it", "group: prompt without a prefix", m);
    m.clear();
    check(!sig::next(m), "group: Note to Self is left alone", m);
    sig::from_phone = true;
    let asked = sig::ask("Run this?", "ls");
    sig::close_ask(false);
    sig::from_phone = false;
    check(asked && wait_req("Reply \\\"yes ", TO1, 1), "group: approval question without a prefix", "");

    // another session gets its own group, and nothing written for the old one runs there
    sig::handle(group_note(ME, "G1=", LATE, "old task"));
    cfg.session_id.clear(); cfg.session_id.append("S2");
    sig::follow(cfg);
    settle();
    m.clear();
    check(sig::state == sig::ON && sig::group == "G2=", "group: a new session gets a new group", sig::group);
    check(!sig::next(m), "group: waiting messages of the old session are dropped", m);
    sig::handle(group_note(ME, "G1=", LATE, "too late"));
    m.clear();
    check(!sig::next(m), "group: the old chat is ignored", m);
    check(wait_req("switched to another session", TO1, 1) && wait_req("Waiting messages were dropped", TO1, 1), "group: the old chat is told", "");
    check(wait_req("🪿 Connected", TO2, 1), "group: first message in the second chat", "");

    // back to the first session, then a new connection: both use the saved group
    cfg.session_id.clear(); cfg.session_id.append("S1");
    sig::follow(cfg);
    check(sig::state == sig::ON && sig::group == "G1=", "group: going back uses the saved group", sig::group);
    check(wait_req("🪿 Connected", TO1, 2), "group: first message after going back", "");
    sig::stop();
    err.clear();
    check(sig::start(cfg, err), "group: start again", err);
    settle();
    check(sig::group == "G1=" && wait_req("🪿 Connected", TO1, 3) && count_req("updateGroup", "updateGroup") == 2, "group: a new connection makes no new group", sig::group);
    sig::stop();

    // the first message fails, but the user is still in the group
    sys::setenv("FAKE_MODE", "flaky");
    err.clear();
    check(sig::start(cfg, err), "group error: start", err);
    var i = 0;
    while i < 200 && (count_req("listGroups", "listGroups") < 1 || sig::check_req != 0) { sig::poll(); ::sleep_ms(50); i++; }
    check(sig::state == sig::ON && sig::group == "G1=" && sig::check_req == 0, "group error: the saved group is kept", sig::group);
    check(count_req("listGroups", "listGroups") == 1 && count_req("updateGroup", "updateGroup") == 2, "group error: membership is checked, no new group is made", "");
    check(find(sig::last_err, "not sent (error -1)") >= 0, "group error: the failed message is reported", sig::last_err);
    sig::stop();

    // the user is not in the saved group any more
    sys::setenv("FAKE_MODE", "gone");
    err.clear();
    check(sig::start(cfg, err), "group gone: start", err);
    i = 0;
    while i < 200 && sig::group != "G3=" { sig::poll(); ::sleep_ms(50); i++; }
    check(sig::state == sig::ON && sig::group == "G3=", "group gone: a new one is made", sig::group);
    check(wait_req("🪿 Connected", TO3, 1), "group gone: first message in the new one", "");
    var g: u8[>..] = [];
    check(sig::load_group("S1", g) && g == "G3=", "group gone: the new one is saved", g);
    sig::stop();

    // jgoose has its own number: no group, but a waiting prompt must not run in another session either
    sys::setenv("FAKE_MODE", "group");
    sys::setenv("JGOOSE_SIGNAL_OWNER", OTHER);
    err.clear();
    check(sig::start(cfg, err), "owner: start", err);
    settle();
    check(sig::state == sig::ON && sig::group.len == 0, "owner: connected without a group", sig::group);
    sig::handle(direct(OTHER, LATE, "old task"));
    let had = inbox_count();
    cfg.session_id.clear(); cfg.session_id.append("S2");
    sig::follow(cfg);
    m.clear();
    check(had == 1 && !sig::next(m), "owner: waiting messages of the old session are dropped", m);
    check(sig::state == sig::ON && sig::sid == "S2" && sig::group.len == 0, "owner: the link follows the session without a group", sig::sid);
    check(wait_req("switched to another session", "\"recipient\":[", 1) && wait_req("Waiting messages were dropped", "\"recipient\":[", 1), "owner: the phone is told", "");
    sig::handle(direct(OTHER, LATE, "new task"));
    m.clear();
    check(sig::next(m) && m == "new task", "owner: new messages run in the new session", m);
    check(count_req("updateGroup", "updateGroup") == 3, "owner: no group is created", "");
    sig::stop();
    sys::setenv("JGOOSE_SIGNAL_OWNER", "");

    var o: u8[>..] = [];
    sys::run(str("ls -l ", DIR, "/keys/jgoose-groups | cut -c1-10"), "", 5000, o);
    check(trim(o) == "-rw-------", "group: only the user can read the saved ids", o);
}

fn test_link() {
    var o: u8[>..] = [];
    sys::run(str("rm -rf ", DIR, " && mkdir -p ", DIR, "/bin ", DIR, "/keys"), "", 5000, o);
    let fake = """
        #!/bin/sh
        echo "$*" >> "$FAKE_DIR/args"
        while read -r line; do
            printf '%s\n' "$line" >> "$FAKE_DIR/requests"
            id=${line#*'"id":'}; id=${id%%,*}
            case "$line" in
                *listAccounts*) echo '{"jsonrpc":"2.0","result":[{"number":"+15550100123","aci":"A1"}],"id":1}' ;;
                *subscribeReceive*)
                    if [ "$FAKE_MODE" = crash ]; then exit 3; fi
                    echo '{"jsonrpc":"2.0","result":0,"id":2}' ;;
                *listGroups*)
                    member=true; if [ "$FAKE_MODE" = gone ]; then member=false; fi
                    echo '{"jsonrpc":"2.0","result":[{"id":"G1=","name":"jgoose","isMember":'"$member"'}],"id":'"$id"'}' ;;
                *updateGroup*)
                    if [ "$FAKE_MODE" = senderr ]; then
                        echo '{"jsonrpc":"2.0","error":{"code":-1,"message":"No group for +15550100123"},"id":'"$id"'}'
                        cat "$FAKE_DIR/event1"; sleep 1; cat "$FAKE_DIR/event2"
                    else
                        n=$(grep -c updateGroup "$FAKE_DIR/requests")
                        echo '{"jsonrpc":"2.0","result":{"groupId":"G'"$n"'=","timestamp":1},"id":'"$id"'}'
                    fi ;;
                *'"groupId":"G1="'*)
                    if [ "$FAKE_MODE" = gone ] || [ "$FAKE_MODE" = flaky ]; then echo '{"jsonrpc":"2.0","error":{"code":-1,"message":"Not a member"},"id":'"$id"'}'; fi ;;
                *noteToSelf*)
                    if [ "$FAKE_MODE" = senderr ]; then echo '{"jsonrpc":"2.0","error":{"code":-1,"message":"Failed to send to +15550100123"},"id":'"$id"'}'; fi ;;
            esac
        done
    """;
    ::write_file(str(DIR, "/bin/signal-cli"), str(trim(fake), "\n"));
    // one message that arrives in two pieces, then a second one
    let ev = note(ME, ME, 9999999999999, "g first ė", "");
    ::write_file(str(DIR, "/event1"), ev[..40]);
    ::write_file(str(DIR, "/event2"), str(ev[40..], "\n", note(ME, ME, 9999999999999, "g second", ""), "\n"));
    var path: u8[>..] = []; ::env("PATH", path);
    sys::setenv("PATH", str(DIR, "/bin:", path));
    sys::setenv("FAKE_DIR", DIR);
    sys::setenv("FAKE_MODE", "senderr");
    sys::setenv("JGOOSE_SIGNAL_DIR", str(DIR, "/keys"));
    sys::setenv("JGOOSE_SIGNAL_ACCOUNT", "");
    sys::setenv("JGOOSE_SIGNAL_OWNER", "");
    o.clear(); sys::run(str("chmod +x ", DIR, "/bin/signal-cli; command -v signal-cli"), "", 5000, o);
    if trim(o) != str(DIR, "/bin/signal-cli") { check(false, "fake signal-cli is first in PATH; connection tests not run", o); return; }

    let cfg = jc::Config { provider: "", model: "", api_key: "", base_url: "", max_tokens: 0, cwd: "", home: "", session_id: "",
                           auto_approve: false, mode: jc::MODE_NORMAL, verbose: false };
    var err: u8[>..] = [];
    check(!sig::send("x"), "link: nothing is sent while off", "");
    check(sig::start(cfg, err), "link: start", err);
    check(sys::lock_file_own(str(DIR, "/keys/jgoose.lock")) == -1, "link: the lock is held", "");
    settle();
    var st: u8[>..] = []; sig::status(st);
    check(sig::state == sig::ON, "link: connected", st);
    check(sig::group.len == 0 && find(st, "Note to Self") >= 0 && find(st, "did not create a group (error -1)") >= 0 && find(st, "5550100123") < 0,
          "link: Note to Self when the group is refused", st);

    var i = 0;
    while i < 100 && inbox_count() < 2 { sig::poll(); ::sleep_ms(50); i++; }
    var m: u8[>..] = [];
    check(sig::next(m) && m == "first ė", "link: message in two pieces", m);
    m.clear();
    check(sig::next(m) && m == "second", "link: messages stay in order", m);
    m.clear();
    check(!sig::next(m), "link: inbox is empty", m);

    var long: u8[>..] = [];
    i = 0; while i < 4000 { long.push('a'); i++; }
    check(sig::send(long), "link: send", sig::last_err);
    i = 0; while i < 100 && find(sig::last_err, "not sent") < 0 { sig::poll(); ::sleep_ms(50); i++; }
    check(find(sig::last_err, "not sent (error -1)") >= 0 && find(sig::last_err, "5550100123") < 0, "link: send error without the number", sig::last_err);
    test_ask();
    sig::working = true;
    sig::take("status"); sig::take("later"); sig::take("!ls"); sig::take("stop");
    sig::working = false;
    let asked = sig::take_stop();
    check(asked, "link: stop from the phone", "");
    check(wait_req("🪿 Stopping.", "noteToSelf", 1), "link: the last reply arrived before the link is stopped", "");
    sig::stop();
    check(sig::state == sig::OFF && sig::h == -1, "link: stopped", "");
    let fd = sys::lock_file_own(str(DIR, "/keys/jgoose.lock"));
    check(fd >= 0, "link: the lock is free again", "");
    if fd >= 0 { sys::fd_close(fd); }

    var req: u8[>..] = []; ::read_file(str(DIR, "/requests"), req);
    var sends = 0;
    each_split(req, '\n') { if find(it, "\"noteToSelf\":true") >= 0 && find(it, "🪿 a") >= 0 { sends++; } };
    check(sends == 3, "link: long text in three marked parts", str(sends));
    check(find(req, "🪿 Working on a turn.") >= 0 && find(req, "🪿 Queued.") >= 0 && find(req, "🪿 Not run:") >= 0 && find(req, "🪿 Stopping.") >= 0,
          "link: replies to status, prompt, shell line and stop", "");
    check(find(req, "🪿 Approved.") >= 0 && find(req, "🪿 Denied.") >= 0 && find(req, "🪿 Approved on the laptop.") >= 0,
          "ask: the phone is told how a question was answered", "");
    check(find(req, "🪿 That code does not fit") >= 0 && find(req, "🪿 Add the code") >= 0 && find(req, "🪿 No question is open") >= 0,
          "ask: replies to wrong, missing and late codes", "");
    check(find(req, "too long to send whole") >= 0 && find(req, "could not be sent whole") >= 0 && find(req, "bbbbbbbb") < 0,
          "ask: the phone is told when only the laptop can answer", "");
    var args: u8[>..] = []; ::read_file(str(DIR, "/args"), args);
    check(find(args, "--receive-mode manual") >= 0 && find(args, "5550100123") < 0, "link: number not in the arguments", args);

    test_group();

    sys::setenv("FAKE_MODE", "crash");
    err.clear();
    check(sig::start(cfg, err), "crash: start", err);
    settle();
    check(sig::state == sig::OFF && find(sig::last_err, "code 3") >= 0, "crash: reported, link off", sig::last_err);

    sys::setenv("JGOOSE_SIGNAL_DIR", str(DIR, "/none"));
    err.clear();
    check(!sig::start(cfg, err) && find(err, "not linked") >= 0, "not linked: refused", err);
    o.clear(); sys::run(str("rm -rf ", DIR), "", 5000, o);
}

fn main() {
    test_filter();
    test_group_filter();
    test_cut();
    test_kinds();
    test_answers();
    test_account();
    test_link();
    if fails == 0 { print("ALL PASS"); } else { print(fails, " FAILED"); exit(1); }
}
