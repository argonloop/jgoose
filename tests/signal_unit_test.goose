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
    if !sig::accept(line, OWN, owner, 1000, out) { return str("ignored"); }
    return str("got: ", out);
}
fn expect(line: const u8[:], owner: const u8[:], want: const u8[:], what: const u8[:]) {
    let v = verdict(line, owner);
    check(v == want, what, v);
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
    check(sig::ask_answer == sig::YES, "ask: the right code approves", "");
    sig::take(str("no ", code));
    check(sig::ask_answer == sig::YES && sig::ask_code.len == 0, "ask: a code works once", "");
    sig::close_ask(true);

    let second = sig::ask("Run this?", "rm x");
    var code2: u8[>..] = []; code2.append(sig::ask_code);
    sig::take(str("yes ", code));
    check(second && code2 != code && sig::ask_answer == sig::NONE, "ask: the code of an earlier question does not fit", "");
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

    var m: u8[>..] = [];
    check(!sig::next(m), "ask: answers never become prompts", m);
    sig::from_phone = false;
}

// Polls until the link is on or off, at most 10 seconds.
fn settle() {
    var i = 0;
    while i < 200 && sig::state != sig::ON && sig::state != sig::OFF { sig::poll(); ::sleep_ms(50); i++; }
}

fn test_link() {
    var o: u8[>..] = [];
    sys::run(str("rm -rf ", DIR, " && mkdir -p ", DIR, "/bin ", DIR, "/keys"), "", 5000, o);
    let fake = """
        #!/bin/sh
        echo "$*" >> "$FAKE_DIR/args"
        while read -r line; do
            echo "$line" >> "$FAKE_DIR/requests"
            case "$line" in
                *listAccounts*) echo '{"jsonrpc":"2.0","result":[{"number":"+15550100123","aci":"A1"}],"id":1}' ;;
                *subscribeReceive*)
                    if [ "$FAKE_MODE" = crash ]; then exit 3; fi
                    echo '{"jsonrpc":"2.0","result":0,"id":2}'
                    cat "$FAKE_DIR/event1"; sleep 1; cat "$FAKE_DIR/event2" ;;
                *noteToSelf*)
                    if [ "$FAKE_MODE" = senderr ]; then echo '{"jsonrpc":"2.0","error":{"code":-1,"message":"Failed to send to +15550100123"},"id":3}'; fi ;;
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
    i = 0; while i < 100 && sig::last_err.len == 0 { sig::poll(); ::sleep_ms(50); i++; }
    check(find(sig::last_err, "not sent (error -1)") >= 0 && find(sig::last_err, "5550100123") < 0, "link: send error without the number", sig::last_err);
    test_ask();
    sig::working = true;
    sig::take("status"); sig::take("later"); sig::take("!ls"); sig::take("stop");
    sig::working = false;
    let asked = sig::take_stop();
    check(asked, "link: stop from the phone", "");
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
    test_cut();
    test_kinds();
    test_answers();
    test_account();
    test_link();
    if fails == 0 { print("ALL PASS"); } else { print(fails, " FAILED"); exit(1); }
}
