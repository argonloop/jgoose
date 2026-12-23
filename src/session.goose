// Session persistence. OWNER: session-cli lane. Keep signatures stable.
namespace session;
import std;
import os;
import json;
import src.types;
import src.pqcrypto;
import src.sys;

fn pad2(out: u8[>..]&, v: i64) { format_int(out, v, 10, 2, '0'); }

// New id like "20261219-165500-ab12" (UTC). Appends to out.
fn new_id(out: u8[>..]&) {
    let t = ::time_ns() / 1000000000;
    let days = t / 86400; let secs = t % 86400;
    // civil from days (Howard Hinnant)
    let z = days + 719468;
    let era = z / 146097;
    let doe = z - era * 146097;
    let yoe = (doe - doe / 1460 + doe / 36524 - doe / 146096) / 365;
    let doy = doe - (365 * yoe + yoe / 4 - yoe / 100);
    let mp = (5 * doy + 2) / 153;
    let d = doy - (153 * mp + 2) / 5 + 1;
    let m = if mp < 10 { mp + 3 } else { mp - 9 };
    var y = yoe + era * 400; if m <= 2 { y++; }
    format_int(out, y, 10, 4, '0'); pad2(out, m); pad2(out, d); out.push('-');
    pad2(out, secs / 3600); pad2(out, (secs / 60) % 60); pad2(out, secs % 60); out.push('-');
    var r = rng { ::random_seed() };
    format_int(out, r.rand_int(65536), 16, 4, '0');
}

fn path_of(cfg: const jc::Config&, id: const u8[:], out: u8[>..]&) {
    out.append(cfg.home); out.append("/sessions/"); out.append(id); out.append(".json");
}

// True when id has a saved session file, plain or sealed.
fn exists(cfg: const jc::Config&, id: const u8[:]) -> bool {
    var p: u8[>..] = []; path_of(cfg, id, p);
    return ::file_exists(p) || ::file_exists(str(p, ".pqe"));
}

// One jgoose per session: the process that has a session open holds <home>/sessions/<id>.lock, so a second one
// resuming the same id is refused instead of the two overwriting each other's saves.
var lock_id: u8[>..] = [];   // session whose lock this process holds
var lock_fd: i32     = -1;
var in_use = false;             // the last claim or save failed because another jgoose has the session open

// Takes the lock of session id and lets go of the one held before. False if another process has it.
fn claim(cfg: const jc::Config&, id: const u8[:]) -> bool {
    in_use = false;
    if lock_fd >= 0 && lock_id == id { return true; }
    var p: u8[>..] = []; p.append(cfg.home); p.append("/sessions/"); p.append(id); p.append(".lock");
    let fd = sys::lock_file_own(p);
    if fd == -1 { in_use = true; return false; }
    if lock_fd >= 0 { sys::fd_close(lock_fd); lock_fd = -1; lock_id.clear(); }
    if fd >= 0 { lock_fd = fd; lock_id.append(id); }   // -2: no lock file possible here; the save itself reports that
    return true;
}

// Format 2: {"format":2,"messages":[...]}. Format 1 (before versioning) is the bare messages array; decode reads both.
let FORMAT: i64 = 2;

fn encode(history: const jc::Msg[:], out: u8[>..]&) {
    out.append("{\"format\":"); format(out, FORMAT); out.append(",\"messages\":[");
    var first = true;
    for m in history {
        if !first { out.append(",\n"); } first = false;
        out.push('{'); json::format_key(out, "role"); json::format_int(out, m.role);
        out.push(','); json::format_key(out, "blocks"); out.push('[');
        var fb = true;
        for b in m.blocks {
            if !fb { out.push(','); } fb = false;
            out.push('{');
            json::format_key(out, "kind"); json::format_int(out, b.kind); out.push(',');
            json::format_key(out, "is_error"); json::format_bool(out, b.is_error); out.push(',');
            json::format_key(out, "id"); json::format_string(out, b.id); out.push(',');
            json::format_key(out, "name"); json::format_string(out, b.name); out.push(',');
            json::format_key(out, "text"); json::format_string(out, b.text);
            out.push('}');
        }
        out.append("]}");
    }
    out.append("]}\n");
}

fn decode(text: const u8[:], history: jc::Msg[>..]&, err: u8[>..]&) -> bool {
    var r = json::reader(text);
    var msgs: jc::Msg[>..] = [];
    let t = trim(text);
    if t.len > 0 && t[0] == '{' {
        var fmt: i64 = 0; var seen = false;
        json::each_member(r) { key =>
            if key == "format" { fmt = json::read_int(r); }
            else if key == "messages" { seen = true; decode_msgs(r, msgs); }
            else { json::skip(r); }
        };
        if !json::finish(r) { err.append(json::message(r)); return false; }
        if fmt > FORMAT { err.append(str("written by a newer jgoose (session format ", fmt, ", this one reads up to ", FORMAT, ")")); return false; }
        if !seen { err.append("no messages"); return false; }
    } else {
        decode_msgs(r, msgs);
        if !json::finish(r) { err.append(json::message(r)); return false; }
    }
    for m in msgs { history.push(copy(m)); }
    return true;
}

fn decode_msgs(r: json::Reader&, msgs: jc::Msg[>..]&) {
    var scratch: u8[>..] = [];
    json::each_element(r) {
        var role:   i64            = 0;
        var blocks: jc::Block[>..] = [];
        json::each_member(r) { key =>
            if key == "role" { role = json::read_int(r); }
            else if key == "blocks" {
                json::each_element(r) {
                    var kind: i64     = 0; var is_error = false;
                    var id:   u8[>..] = []; var name: u8[>..] = []; var tx: u8[>..] = [];
                    json::each_member(r) { k =>
                        if k == "kind" { kind = json::read_int(r); }
                        else if k == "is_error" { is_error = json::read_bool(r); }
                        else if k == "id" { scratch.clear(); id.append(json::read_string(r, scratch)); }
                        else if k == "name" { scratch.clear(); name.append(json::read_string(r, scratch)); }
                        else if k == "text" { scratch.clear(); tx.append(json::read_string(r, scratch)); }
                        else { json::skip(r); }
                    };
                    blocks.push(jc::Block { kind: kind as u8, is_error: is_error, id: copy(id), name: copy(name), text: copy(tx) });
                };
            }
            else { json::skip(r); }
        };
        msgs.push(jc::Msg { role: role as u8, blocks: copy(blocks) });
    };
}

// Saves history to <cfg.home>/sessions/<cfg.session_id>.json, or .json.pqe (ML-KEM + AES-256-GCM)
// when keys exist or JGOOSE_ENCRYPT=1. Sealed files also get a detached ML-DSA signature (<file>.sig).
// Returns false if required encryption or the session write fails.
fn save(cfg: const jc::Config&, history: const jc::Msg[:]) -> bool {
    guard claim(cfg, cfg.session_id) else { return false; }
    var out: u8[>..] = []; encode(history, out);
    var p:   u8[>..] = []; path_of(cfg, cfg.session_id, p);
    let have_keys = pq::have_keys(cfg);
    var e: u8[>..] = [];
    if have_keys || (::env("JGOOSE_ENCRYPT", e) && e == "1") {
        if !have_keys {
            var m: u8[>..] = [];
            guard pq::init_keys(cfg, false, m) else { return false; }
        }
        var blob: u8[>..] = [];
        guard pq::seal(cfg, out, blob) else { return false; }
        let pe = str(p, ".pqe");
        guard ::write_file_atomic(pe, blob) else { return false; }
        pq::sign_file(cfg, blob, str(pe, ".sig"));
        if ::file_exists(p) { ::delete_file(p); ::delete_file(str(p, ".sig")); }   // no plaintext copy left behind
        return true;
    }
    return sys::write_swap(p, out) != 0;   // no fsync: rewritten every step, crash-safe
}

// Reads a session file (sealed .json.pqe preferred, else plain .json) and returns its JSON in text.
// Checks a detached .sig when present; a bad signature is reported in warn, the session still loads.
fn read_session(cfg: const jc::Config&, id: const u8[:], text: u8[>..]&, err: u8[>..]&, warn: u8[>..]&) -> bool {
    var p: u8[>..] = []; path_of(cfg, id, p);
    let pe = str(p, ".pqe");
    var raw: u8[>..] = [];
    let sealed = ::file_exists(pe);
    let file = if sealed { copy(pe) } else { copy(p) };
    guard ::read_file(file, raw) else { err.append(str("session not found: ", id)); return false; }
    var sig: u8[>..] = [];
    if ::read_file(str(file, ".sig"), sig) {
        let v = pq::verify(cfg, raw, sig);
        if v == 0 { warn.append(str("warning: session ", id, " has a BAD ML-DSA signature (modified outside jgoose?)")); }
    }
    if sealed {
        var e: u8[>..] = [];
        guard pq::open(cfg, raw, text, e) else { err.append(str("session ", id, ": ", e)); return false; }
    } else { text.append(raw); }
    return true;
}

// True for a plain session id: non-empty, no '/', '\\', '..', and not starting with '.' or '~'.
fn valid_id(id: const u8[:]) -> bool {
    guard id.len > 0 && id.len <= 128 && id[0] != '.' && id[0] != '~' else { return false; }
    guard find(id, "..") < 0 else { return false; }
    for c in id { guard c != '/' && c != '\\' && c != 0 else { return false; } }
    return true;
}

// Loads a session by id into history (appends). Returns false + err if missing/corrupt/invalid id.
fn load(cfg: const jc::Config&, id: const u8[:], history: jc::Msg[>..]&, err: u8[>..]&) -> bool {
    guard valid_id(id) else { err.append(str("invalid session id: ", id)); return false; }
    var text: u8[>..] = []; var warn: u8[>..] = [];
    guard read_session(cfg, id, text, err, warn) else { return false; }
    if warn.len > 0 { ::write_stderr(str(warn, "\n")); }
    var e: u8[>..] = [];
    guard decode(text, history, e) else { err.append(str("session ", id, " corrupt: ", e)); return false; }
    return true;
}

// First user text block of a session file, single line, truncated to 60 bytes.
fn preview(text: const u8[:], out: u8[>..]&) {
    var h: jc::Msg[>..] = []; var e: u8[>..] = [];
    guard decode(text, h, e) else { out.append("(corrupt)"); return; }
    var done = false;
    for m in h { guard !done && m.role == jc::USER; for b in m.blocks {
        guard !done && b.kind == jc::TEXT;
        done = true;
        var e = min(60, b.text.len);
        while e > 0 && e < b.text.len && (b.text[e] & 0xC0) == 0x80 { e--; }   // do not split a UTF-8 sequence
        for c in b.text[0..e] { out.push(if c == '\n' || c == '\t' || c == '\r' { ' ' } else { c }); }
        if b.text.len > 60 { out.append("..."); }
    } }
}

// Appends one line per saved session: "<id>\t<first user prompt, truncated>\n", newest first.
fn list(cfg: const jc::Config&, out: u8[>..]&) {
    var names: u8[>..] = [];
    let dir = str(cfg.home, "/sessions");
    guard ::list_dir(dir, names) else { return; }
    let parts = split(names, '\n');
    var i = parts.len - 1;
    while i >= 0 {   // ids start with a timestamp, so reverse bytewise order is newest first
        let n = parts[i]; i--;
        guard n.len > 5;
        let sealed = n.len > 9 && n[n.len - 9..n.len] == ".json.pqe";
        guard sealed || n[n.len - 5..n.len] == ".json";
        let id = n[0..n.len - (if sealed { 9 } else { 5 })];
        if !sealed && ::file_exists(str(dir, "/", n, ".pqe")) { continue; }   // listed via its sealed twin
        var text: u8[>..] = []; var e: u8[>..] = []; var w: u8[>..] = [];
        if !read_session(cfg, id, text, e, w) { out.append(id); out.append("\t(sealed, cannot decrypt)\n"); continue; }
        out.append(id); out.push('\t'); preview(text, out); out.push('\n');
    }
}
