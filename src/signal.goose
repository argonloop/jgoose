// Signal link: drives this session from the user's phone through a signal-cli jsonRpc child.
// start() only launches the child; poll() does the handshake and collects messages, so the chat window never blocks.
// Does not import src.ui: ui::poll_cancel calls poll().
//
// Three ways to talk:
//   a group (default)            every session has its own Signal group with only the user in it; no prefix is needed
//   Note to Self                 when Signal refuses the group; only messages starting with "g " are for jgoose
//   JGOOSE_SIGNAL_OWNER=+NUMBER  the linked account is jgoose's own number; only messages from OWNER count
// JGOOSE_SIGNAL_ACCOUNT picks the account when several are linked, JGOOSE_SIGNAL_DIR the key directory.
// Phone numbers, IDs and message texts are never put into last_err.
namespace sig;
import std;
import os;
import json;
import src.types;
import src.sys;
import src.mcp_rpc;

let OFF:         i32 = 0;
let ACCOUNTS:    i32 = 1;   // waiting for listAccounts
let SUBSCRIBING: i32 = 2;   // waiting for subscribeReceive
let GROUPING:    i32 = 3;   // waiting for the new group of this session
let ON:          i32 = 4;

let ID_ACCOUNTS:  i64 = 1;
let ID_SUBSCRIBE: i64 = 2;
let ID_SEND:      i64 = 3;      // first id used for messages
let START_S:      f64 = 60.0;   // the handshake must be done by then
let WRITE_MS:     i64 = 2000;
let PART:         i64 = 1800;   // bytes of text in one message
let MARK = "🪿 ";               // starts every message jgoose sends

var state:      i32     = 0;
var h:          i32     = -1; // signal-cli process
var lock_fd:    i32     = -1; // one connected jgoose at a time
var buf:        u8[>..] = []; // output of the child up to the next line break
var inbox:      u8[>..] = []; // messages from the phone, each followed by 0x00
var account:    u8[>..] = []; // number or ACI of the linked account
var own:        u8[>..] = []; // every id of the linked account, one per line
var owner:      u8[>..] = []; // set: only this number may write to jgoose, and answers go to it
var group:      u8[>..] = []; // id of this session's group, empty: Note to Self or owner
var sid:        u8[>..] = []; // the session the link belongs to
var place:      u8[>..] = []; // end of the working directory, shown in the group name
var keys:       u8[>..] = []; // the Signal key directory
var group_req:  i64     = 0;  // request id of the updateGroup that is under way
var hello_id:   i64     = 0;  // request id of the first message to a saved group, 0 for a new one
var check_req:  i64     = 0;  // request id of the listGroups that checks the saved group, 0 when none is under way
var last_err:   u8[>..] = []; // why the link went off, or why a message was not sent
var since_ms:   i64     = 0;  // messages sent before this are ignored
var next_id:    i64     = 3;
var t0:         f64     = 0.0;
var working:    bool    = false; // a turn is running (set by tui::turn)
var stop_asked: bool    = false; // the phone asked to stop the running turn, until take_stop
var from_phone: bool    = false; // the running turn was started from the phone (set by tui::phone_turn)

// The approval question that is open on the phone.
let ASK_MAX: i64 = 5000;         // longer texts are approved on the laptop only
let NONE:    i32 = 0;
let YES:     i32 = 1;
let NO:      i32 = 2;
var ask_code:   u8[>..] = [];    // the code that answers it, empty when there is none or it was used
var ask_answer: i32     = 0;     // what the phone answered
var ask_first:  i64     = 0;     // request ids of the messages that carry the question: ask_first <= id < ask_last
var ask_last:   i64     = 0;     // 0: no question is open on the phone
var ask_left:   i64     = 0;     // parts of the question that signal-cli has not confirmed yet
var ask_held:   i32     = 0;     // an answer that came before all parts were confirmed
var used_codes: u8[>..] = [];    // 1 for every code that was given out since jgoose started

// ---- JSON access ----

// Member key of object text, when it is an object itself.
fn object_of(text: const u8[:], key: const u8[:], out: u8[>..]&) -> bool {
    out.clear();
    return mcprpc::raw_member(text, key, out) && out.len > 0 && out[0] == '{';
}

// Member key of object text, decoded, when it is a string that is not empty.
fn string_of(text: const u8[:], key: const u8[:], out: u8[>..]&) -> bool {
    out.clear();
    var raw: u8[>..] = [];
    guard mcprpc::raw_member(text, key, raw) && raw.len > 0 && raw[0] == '"' else { return false; }
    var doc: json::Node[>..] = []; var dec: u8[>..] = [];
    let root, perr = json::parse(raw, doc, dec);
    if perr.len > 0 { return false; }
    let s, ok = json::as_string(root);
    guard ok && s.len > 0 else { return false; }
    out.append(s);
    return true;
}

fn int_of(text: const u8[:], key: const u8[:]) -> i64 {
    var raw: u8[>..] = [];
    guard mcprpc::raw_member(text, key, raw) else { return -1; }
    let v, ok = parse_int(trim(raw));
    return if ok { v } else { -1 };
}

// ---- which messages are for jgoose ----

fn has_line(list: const u8[:], id: const u8[:]) -> bool {
    var hit = false;
    each_split(list, '\n') { if it.len > 0 && it == id { hit = true; } };
    return hit;
}

// True when one of the three address fields (source, sourceNumber, sourceUuid) names somebody in list.
fn names(text: const u8[:], prefix: const u8[:], list: const u8[:]) -> bool {
    var v: u8[>..] = [];
    if string_of(text, prefix, v) && has_line(list, v) { return true; }
    if string_of(text, str(prefix, "Number"), v) && has_line(list, v) { return true; }
    return string_of(text, str(prefix, "Uuid"), v) && has_line(list, v);
}

fn begins(s: const u8[:], p: const u8[:]) -> bool { return s.len >= p.len && s[0..p.len] == p; }

// The prompt in one "receive" notification. False for everything that is not addressed to jgoose by its user:
// other senders, other chats, other groups, old messages, replies of an agent, and Note to Self texts without "g ".
// With a group_id only the user's own messages in that group count.
fn accept(line: const u8[:], own_ids: const u8[:], owner_id: const u8[:], group_id: const u8[:], since: i64, out: u8[>..]&) -> bool {
    var params: u8[>..] = []; var res: u8[>..] = []; var env: u8[>..] = [];
    guard object_of(line, "params", params) else { return false; }
    // a manual subscription wraps the envelope in "result"
    if object_of(params, "result", res) { guard object_of(res, "envelope", env) else { return false; } }
    else { guard object_of(params, "envelope", env) else { return false; } }

    var body: u8[>..] = [];
    if owner_id.len > 0 {
        guard names(env, "source", owner_id) else { return false; }
        guard object_of(env, "dataMessage", body) else { return false; }
    } else {
        var sync: u8[>..] = [];
        guard names(env, "source", own_ids) else { return false; }
        guard object_of(env, "syncMessage", sync) else { return false; }
        guard object_of(sync, "sentMessage", body) else { return false; }
        if group_id.len == 0 { guard names(body, "destination", own_ids) else { return false; } }
    }
    var info: u8[>..] = [];
    let in_group = object_of(body, "groupInfo", info);
    if group_id.len > 0 {
        var g: u8[>..] = [];
        guard in_group && string_of(info, "groupId", g) else { return false; }
        if g[..] != group_id { return false; }
    } else if in_group { return false; }
    if int_of(body, "timestamp") < since { return false; }
    var msg: u8[>..] = [];
    guard string_of(body, "message", msg) else { return false; }
    if begins(msg, "🪿") || begins(msg, "🤖") { return false; }
    var from = 0;
    if begins(msg, "g ") || begins(msg, "G ") { from = 2; }
    else if owner_id.len == 0 && group_id.len == 0 { return false; }
    let text = trim(msg[from..msg.len]);
    guard text.len > 0 else { return false; }
    for c in text { if c != 0 { out.push(c); } }   // 0x00 separates messages in the inbox
    return out.len > 0;
}

// What a message from the phone is. Slash commands, shell lines and memory lines work on the laptop only.
let PROMPT:  i32 = 0;
let STOP:    i32 = 1;
let STATUS:  i32 = 2;
let HELP:    i32 = 3;
let REFUSED: i32 = 4;
fn kind_of(text: const u8[:]) -> i32 {
    var w: u8[>..] = []; w.append(trim(text));
    guard w.len > 0 else { return PROMPT; }
    if w[0] == '/' || w[0] == '!' || w[0] == '#' { return REFUSED; }
    to_lower(w[0..]);
    if w == "stop" { return STOP; }
    if w == "status" { return STATUS; }
    if w == "help" { return HELP; }
    return PROMPT;
}

// "yes 1234" or "no 1234": YES or NO, with the digits in code. A bare yes or no leaves code empty. NONE for other texts.
fn answer_of(text: const u8[:], code: u8[>..]&) -> i32 {
    var w: u8[>..] = []; w.append(trim(text));
    guard w.len > 0 else { return NONE; }
    to_lower(w[0..]);
    let head, rest, _h = split_once(w[..], ' ');
    guard head == "yes" || head == "no" else { return NONE; }
    let c = trim(rest);
    if c.len > 0 {
        guard c.len == 4 else { return NONE; }
        for d in c { if d < '0' || d > '9' { return NONE; } }
        code.append(c);
    }
    return if head == "yes" { YES } else { NO };
}

fn clear_ask() { ask_code.clear(); ask_answer = NONE; ask_first = 0; ask_last = 0; ask_left = 0; ask_held = NONE; }

// Sends an approval question to the phone: what is asked and the full text to approve. False when only the laptop can
// answer it. A question that was opened must be closed with close_ask.
fn ask(question: const u8[:], body: const u8[:]) -> bool {
    clear_ask();
    guard state == ON && from_phone && !stop_asked else { return false; }
    if question.len + body.len > ASK_MAX {   // nobody approves a part they could not see
        send(str("Approval needed on the laptop. The text is too long to send whole (", question.len + body.len, " bytes)."));
        return false;
    }
    var b: u8[>..] = []; b.resize(4, 0);
    if !::random_bytes(b[0..]) { send("Approval needed on the laptop."); return false; }
    var v: i64 = 0;
    for c in b { v = v * 256 + c; }
    v = v % 10000;
    if used_codes.len == 0 { used_codes.resize(10000, 0); }
    var tries = 0;
    while tries < 10000 && used_codes[v] != 0 { v = (v + 1) % 10000; tries++; }   // a late answer to an earlier question must not fit this one
    if tries == 10000 { send("Approval needed on the laptop."); return false; }
    used_codes[v] = 1;
    var code: u8[>..] = []; format_int(code, v, 10, 4, '0');
    let p = if owner.len > 0 || group.len > 0 { "" } else { "g " };
    let first = next_id;
    if !send(str(question, "\n\n", body, "\n\nReply \"", p, "yes ", code, "\" to allow this once, or \"", p, "no ", code, "\".")) { return false; }
    ask_first = first; ask_last = next_id;
    ask_left = ask_last - ask_first;
    ask_code.append(code);
    return true;
}

// Ends the question and tells the phone how it was answered. The code is worthless from here on.
fn close_ask(approved: bool) {
    guard ask_last > 0 else { return; }
    let by_phone = ask_answer != NONE;
    clear_ask();
    if stop_asked { return; }   // the stop has its own reply
    send(str(if approved { "Approved" } else { "Denied" }, if by_phone { "." } else { " on the laptop." }));
}

// Handles one accepted message: prompts go to the inbox, the rest is answered at once, also during a turn.
fn take(msg: const u8[:]) {
    var code: u8[>..] = [];
    let ans = answer_of(msg, code);
    if ans != NONE && (code.len > 0 || ask_code.len > 0) {   // never a prompt, also when it comes too late
        if ask_code.len == 0 { send("No question is open for that code. Nothing was approved."); }
        else if code.len == 0 { send("Add the code from the question. Nothing was approved."); }
        else if code[..] != ask_code[..] { send("That code does not fit the open question. Nothing was approved."); }
        else if ask_left > 0 { if ask_held != NO { ask_held = ans; } }   // counts once every part is confirmed, see handle; a no stays
        else { ask_answer = ans; ask_code.clear(); }   // tv::pick takes the answer, close_ask replies
        return;
    }
    let kind = kind_of(msg);
    if kind == PROMPT {
        inbox.append(msg); inbox.push(0);
        if working { send("Queued. It runs after the current turn."); }
        return;
    }
    if kind == STOP {
        let waiting = inbox.len > 0;
        inbox.clear();   // what was sent before the stop must not start afterwards
        let running = working;
        send(if running { "Stopping." } else if waiting { "Waiting messages dropped." } else { "Nothing is running." });
        if running { stop_asked = true; }   // after send: the stop counts even if the reply fails
        return;
    }
    if kind == STATUS { send(if working { "Working on a turn." } else { "Ready." }); return; }
    if kind == HELP {
        let p = if owner.len > 0 || group.len > 0 { "" } else { "g " };
        send(str(p, "<text>: send a prompt\n", p, "stop: stop the running turn\n", p, "status: is jgoose working?\n", p, "yes <code> or ", p, "no <code>: answer an approval question\n", p, "help: this list"));
        return;
    }
    send("Not run: lines starting with /, ! or # work on the laptop only.");
}

// True once after the phone asked to stop the running turn.
fn take_stop() -> bool {
    let s = stop_asked;
    stop_asked = false;
    return s;
}

// Takes the oldest message from the phone. False when there is none.
fn next(out: u8[>..]&) -> bool {
    guard inbox.len > 0 else { return false; }
    var i = 0;
    while inbox[i] != 0 { i++; }
    out.append(inbox[..i]);
    var rest: u8[>..] = []; rest.append(inbox[i + 1..]);
    inbox.clear(); inbox.append(rest);
    return true;
}

// ---- sending ----

// Length of the first part of s: at most max bytes, at a line break if one is near, never inside a UTF-8 character.
fn cut(s: const u8[:], max_len: i64) -> i64 {
    if s.len <= max_len { return s.len; }
    var e = max_len;
    while e > 0 && (s[e] & 0xC0) == 0x80 { e--; }
    if e == 0 { return max_len; }   // not UTF-8
    var n = e;
    while n > max_len / 2 { if s[n - 1] == '\n' { return n; } n--; }
    return e;
}

fn request(id: i64, method: const u8[:], params: const u8[:]) -> bool {
    var m: u8[>..] = [];
    m.append(str("{\"jsonrpc\":\"2.0\",\"id\":", id, ",\"method\":"));
    json::format_string(m, method);
    if params.len > 0 { m.append(",\"params\":"); m.append(params); }
    m.append("}\n");
    return sys::proc_write_within(h, m, WRITE_MS) == 0;
}

// Params of one message. Without an owner and a group it goes to Note to Self.
fn send_params(acct: const u8[:], owner_id: const u8[:], group_id: const u8[:], text: const u8[:], out: u8[>..]&) {
    out.push('{');
    json::format_key(out, "account"); json::format_string(out, acct); out.push(',');
    if owner_id.len > 0 { json::format_key(out, "recipient"); out.push('['); json::format_string(out, owner_id); out.push(']'); }
    else if group_id.len > 0 { json::format_key(out, "groupId"); json::format_string(out, group_id); }
    else { json::format_key(out, "noteToSelf"); out.append("true"); }
    out.push(','); json::format_key(out, "message"); json::format_string(out, str(MARK, text));
    out.push('}');
}

// Sends text to the phone, in parts if it is long. True when signal-cli took all of it; a delivery error that
// signal-cli reports later ends up in last_err.
fn send(text: const u8[:]) -> bool {
    guard state == ON else { return false; }
    let t = trim(text);
    var at = 0;
    while at < t.len {
        let n = cut(t[at..t.len], PART);
        var p: u8[>..] = []; send_params(account, owner, group, t[at..at + n], p);
        let id = next_id; next_id++;
        if !request(id, "send", p) { fail("signal-cli does not take messages any more"); return false; }
        at += n;
    }
    return true;
}

// ---- the group of a session ----
// <key directory>/jgoose-groups has one line per group: session id, tab, group id. The last line of a session counts.

fn load_group(id: const u8[:], out: u8[>..]&) -> bool {
    out.clear();
    guard id.len > 0 else { return false; }
    var t: u8[>..] = [];
    ::read_file(str(keys, "/jgoose-groups"), t);
    each_split(t, '\n') {
        let a, b, _f = split_once(it, '\t');
        if a == id && b.len > 0 { out.clear(); out.append(b); }
    };
    return out.len > 0;
}

fn save_group() {
    guard sid.len > 0 else { return; }
    sys::append_private(str(keys, "/jgoose-groups"), str(sid, "\t", group, "\n"));
    var back: u8[>..] = [];
    if !load_group(sid, back) || back[..] != group[..] {
        last_err.clear(); last_err.append("the group could not be saved, so the next /signal on creates another one");
    }
}

// The last two parts of the working directory, or only the last one: Signal keeps group names short.
fn place_of(cwd: const u8[:], out: u8[>..]&) {
    out.clear();
    var one = 0; var two = 0; var slashes = 0;
    var i = cwd.len;
    while i > 0 && slashes < 2 {
        if cwd[i - 1] == '/' {
            slashes++;
            if slashes == 1 { one = i; } else { two = i; }
        }
        i--;
    }
    let from = if cwd.len - two <= 24 { two } else { one };
    let t = cwd[from..cwd.len];
    out.append(t[0..cut(t, 24)]);
}

// The first message in the chat.
fn greet() {
    var m: u8[>..] = []; m.append("Connected");
    if place.len > 0 { m.append(" to "); m.append(place); }
    if group.len > 0 { m.append(". Write your task here. \"stop\", \"status\" and \"help\" also work."); }
    else { m.append(". Start each message with \"g \", for example: g fix the tests"); }
    send(m);
}

// Asks Signal for a new group with only the user in it. handle() takes the reply.
fn create_group() {
    group.clear(); hello_id = 0; check_req = 0;
    var name: u8[>..] = []; name.append("jgoose");
    if place.len > 0 { name.append(": "); name.append(place); }
    var p: u8[>..] = [];
    p.push('{');
    json::format_key(p, "account"); json::format_string(p, account); p.push(',');
    json::format_key(p, "name"); json::format_string(p, name); p.push(',');
    json::format_key(p, "setPermissionAddMember"); json::format_string(p, "only-admins");
    p.push('}');
    group_req = next_id; next_id++;
    t0 = ::time();
    state = GROUPING;
    if !request(group_req, "updateGroup", p) { fail("signal-cli stopped while creating the group"); }
}

// Opens the chat of session sid: its saved group, or a new one.
fn open_chat() {
    var g: u8[>..] = [];
    if !load_group(sid, g) { create_group(); return; }
    group.clear(); group.append(g);
    check_req = 0;
    state = ON;
    hello_id = next_id;   // when this message is refused, check_group looks whether the group is gone
    greet();
}

// The first message to the saved group failed. That can be temporary, so ask signal-cli whether the user is still in the
// group. handle() takes the reply; until then the saved group stays in use.
fn check_group(code: i64) {
    hello_id = 0;
    last_err.clear(); last_err.append(str("a message to the phone was not sent (error ", code, ")"));
    var p: u8[>..] = []; p.push('{'); json::format_key(p, "account"); json::format_string(p, account); p.push('}');
    check_req = next_id; next_id++;
    if !request(check_req, "listGroups", p) { fail("signal-cli stopped while checking the group"); }
}

// True when the listGroups result (an array) shows that the user is not in group id any more. False when it is no list.
fn group_gone(list: const u8[:], id: const u8[:]) -> bool {
    guard list.len > 0 && list[0] == '[' else { return false; }
    var gone = true;
    var r = json::reader(list);
    json::each_element(r) {
        let a = r.pos; json::skip(r);
        let e = trim(list[a..r.pos]);
        var g: u8[>..] = []; var member: u8[>..] = [];
        if string_of(e, "id", g) && g[..] == id {
            mcprpc::raw_member(e, "isMember", member);
            gone = trim(member) == "false";
        }
    };
    return gone;
}

// Moves the link to the session that is open now, and to its group unless an owner is set. Call it only while no turn is
// running, and before next(): a message written for the old session must not run in the new one.
fn follow(cfg: const jc::Config&) {
    guard state != OFF && sid != cfg.session_id else { return; }
    let dropped = inbox.len > 0;
    inbox.clear();
    guard state == ON else { return; }   // still connecting: the rest follows once the link is on
    if owner.len > 0 { send("The laptop switched to another session. New messages go to that one."); }
    else if group.len > 0 { send("The laptop switched to another session. Messages here are ignored until this one is open again."); }
    if dropped && state == ON { send("Waiting messages were dropped."); }
    guard state == ON else { return; }   // a failed send ends the link
    sid.clear(); sid.append(cfg.session_id);
    place_of(cfg.cwd, place);
    since_ms = (::time() * 1000.0) as i64;
    if owner.len == 0 { open_chat(); }
}

// ---- connection ----

fn stop() {
    if h >= 0 {
        sys::proc_close_stdin(h);   // signal-cli saves its state and exits
        var rest: u8[>..] = [];
        var i = 0;
        while i < 20 && sys::proc_read(h, 100, rest) == 1 { i++; }
        sys::proc_kill(h); sys::proc_close(h);
        h = -1;
    }
    if lock_fd >= 0 { sys::fd_close(lock_fd); lock_fd = -1; }
    state = OFF;
    buf.clear(); inbox.clear(); account.clear(); own.clear(); owner.clear();
    group.clear(); sid.clear(); place.clear(); keys.clear();
    group_req = 0; hello_id = 0; check_req = 0;
    clear_ask();   // an open question can still be answered on the laptop
}

fn fail(why: const u8[:]) {
    var w: u8[>..] = []; w.append(why);
    stop();
    last_err.clear(); last_err.append(w);
}

// Starts connecting. False with the reason in err when that is not possible; later failures are in last_err.
fn start(cfg: const jc::Config&, err: u8[>..]&) -> bool {
    if state != OFF { return true; }
    last_err.clear();
    var dir: u8[>..] = [];
    if !::env("JGOOSE_SIGNAL_DIR", dir) || dir.len == 0 { dir.clear(); dir.append(cfg.home); dir.append("/signal"); }
    guard ::is_dir(dir) else { err.append("Signal is not linked yet"); return false; }
    let fd = sys::lock_file_own(str(dir, "/jgoose.lock"));
    if fd == -1 { err.append("another jgoose session is connected to Signal; use /signal off there first"); return false; }
    if fd < 0 { err.append("the lock file in the Signal key directory cannot be opened"); return false; }
    lock_fd = fd;
    owner.clear(); ::env("JGOOSE_SIGNAL_OWNER", owner);
    keys.clear(); keys.append(dir);
    sid.clear(); sid.append(cfg.session_id);
    place_of(cfg.cwd, place);
    group.clear(); group_req = 0; hello_id = 0;
    // No -a: the phone number then stays out of the process list.
    var cmd: u8[>..] = [];
    cmd.append("exec signal-cli --config "); mcprpc::shell_quote(cmd, dir);
    cmd.append(" jsonRpc --receive-mode manual --ignore-attachments --ignore-stories --ignore-avatars --ignore-stickers 2>/dev/null");
    h = sys::proc_open(cmd, "", 0);
    if h < 0 { stop(); err.append("signal-cli could not be started"); return false; }
    t0 = ::time();
    since_ms = (t0 * 1000.0) as i64;
    next_id = ID_SEND;
    stop_asked = false;
    state = ACCOUNTS;
    if !request(ID_ACCOUNTS, "listAccounts", "") { stop(); err.append("signal-cli exited at once; is it installed?"); return false; }
    return true;
}

// Picks the account from the listAccounts result (an array): the wanted one, or the only one.
fn pick_account(list: const u8[:], want: const u8[:], acct: u8[>..]&, ids: u8[>..]&) -> bool {
    guard list.len > 0 && list[0] == '[' else { return false; }
    var hits = 0;
    var r = json::reader(list);
    json::each_element(r) {
        let a = r.pos; json::skip(r);
        let e = trim(list[a..r.pos]);
        var number: u8[>..] = []; var aci: u8[>..] = []; var uuid: u8[>..] = [];
        string_of(e, "number", number); string_of(e, "aci", aci); string_of(e, "uuid", uuid);
        let named = number.len > 0 || aci.len > 0;
        if named && (want.len == 0 || number[..] == want || aci[..] == want) {
            hits++;
            acct.clear(); acct.append(if number.len > 0 { number[..] } else { aci[..] });
            ids.clear();
            ids.append(number); ids.push('\n'); ids.append(aci); ids.push('\n'); ids.append(uuid); ids.push('\n');
        }
    };
    return hits == 1;
}

// One line of signal-cli output.
fn handle(line: const u8[:]) {
    guard line.len > 0 && line[0] == '{' else { return; }
    var method: u8[>..] = [];
    if string_of(line, "method", method) {
        if method[..] != "receive" || state < SUBSCRIBING { return; }   // messages can arrive before the subscribe reply
        if owner.len == 0 && state != ON { return; }                    // the chat of this session is not known yet
        var msg: u8[>..] = [];
        if accept(line, own, owner, group, since_ms, msg) { take(msg); }
        return;
    }
    let id = mcprpc::msg_id(line);
    var e: u8[>..] = [];
    let bad = object_of(line, "error", e);
    let code = if bad { int_of(e, "code") } else { 0 };   // the error text can hold a phone number, the code cannot
    if id == ID_ACCOUNTS && state == ACCOUNTS {
        if bad { fail(str("signal-cli could not list its accounts (error ", code, ")")); return; }
        var list: u8[>..] = []; mcprpc::raw_member(line, "result", list);
        var want: u8[>..] = []; ::env("JGOOSE_SIGNAL_ACCOUNT", want);
        if !pick_account(list, want, account, own) {
            fail("no single matching Signal account is linked; link one, or name it in JGOOSE_SIGNAL_ACCOUNT"); return;
        }
        var p: u8[>..] = []; p.push('{'); json::format_key(p, "account"); json::format_string(p, account); p.push('}');
        state = SUBSCRIBING;
        if !request(ID_SUBSCRIBE, "subscribeReceive", p) { fail("signal-cli stopped while connecting"); }
        return;
    }
    if id == ID_SUBSCRIBE && state == SUBSCRIBING {
        if bad { fail(str("signal-cli could not receive messages (error ", code, ")")); return; }
        if owner.len > 0 { state = ON; } else { open_chat(); }
        return;
    }
    if id == group_req && state == GROUPING {
        var res: u8[>..] = []; var g: u8[>..] = [];
        let made = !bad && object_of(line, "result", res) && string_of(res, "groupId", g);
        group_req = 0;
        state = ON;
        if made { group.clear(); group.append(g); save_group(); }
        else {   // group stays empty: Note to Self
            last_err.clear();
            last_err.append(if bad { str("Signal did not create a group (error ", code, ")") } else { str("signal-cli did not name the new group") });
        }
        greet();
        return;
    }
    if id == hello_id && hello_id > 0 && bad && state == ON { check_group(code); return; }
    if id == check_req && check_req > 0 && state == ON {
        check_req = 0;
        var groups: u8[>..] = []; mcprpc::raw_member(line, "result", groups);
        if !bad && group_gone(groups, group) { last_err.clear(); create_group(); }
        return;
    }
    if !bad && id >= ask_first && id < ask_last {   // a part of the question has arrived
        if ask_left > 0 { ask_left--; }
        if ask_left == 0 && ask_held != NONE { ask_answer = ask_held; ask_held = NONE; ask_code.clear(); }
        return;
    }
    if id >= ID_SEND && bad {
        last_err.clear(); last_err.append(str("a message to the phone was not sent (error ", code, ")"));
        if id >= ask_first && id < ask_last {   // a part of the question is missing on the phone
            clear_ask();
            send("The question could not be sent whole. Answer it on the laptop.");
        }
    }
}

// Reads what signal-cli has printed, without waiting. Call it often: while idle, in questions and during a turn.
fn poll() {
    guard h >= 0 else { return; }
    let rc = sys::proc_read(h, 0, buf);
    loop {
        let nl = find(buf, "\n");   // handle() can stop the link, which empties buf
        if nl < 0 { break; }
        var line: u8[>..] = []; line.append(trim(buf[..nl]));
        var rest: u8[>..] = []; rest.append(buf[nl + 1..]);
        buf.clear(); buf.append(rest);
        handle(line);
    }
    guard h >= 0 else { return; }
    if rc != 1 {
        let code = sys::proc_exit_code(h);
        if code == 127 { fail("signal-cli is not installed (brew install signal-cli)"); }
        else { fail(str("signal-cli exited (code ", code, ")")); }
        return;
    }
    if state != ON && ::time() - t0 > START_S { fail("signal-cli did not connect within 60 seconds"); }
}

// One line for /signal status. Never shows a number.
fn status(out: u8[>..]&) {
    if state == ON && group.len > 0 {
        out.append("Signal: connected, write in the group \"jgoose");
        if place.len > 0 { out.append(": "); out.append(place); }
        out.append("\"");
    }
    else if state == ON { out.append(if owner.len > 0 { "Signal: connected, own number" } else { "Signal: connected, Note to Self (start messages with \"g \")" }); }
    else if state == OFF { out.append("Signal: off"); }
    else { out.append("Signal: connecting"); }
    if last_err.len > 0 { out.append("; "); out.append(last_err); }
}
