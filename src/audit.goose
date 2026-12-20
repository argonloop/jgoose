// Tamper-evident audit log (O6). OWNER: crypto lane.
// <home>/audit/<session>.jsonl, one JSON line per tool call:
//   {"ts":..,"tool":"..","input_sha256":"..","output_sha256":"..","is_error":b,"prev":"<hex>","hash":"<hex>"}
// hash = SHA-256(prev || canonical) where canonical is the line without its ,"hash" member (ending in "}").
// prev of the first line is 64 zeros. With keys, <session>.head.sig is an ML-DSA signature of the last hash.
namespace audit;
import std;
import os;
import json;
import src.types;
import src.pqcrypto;

let GENESIS = "0000000000000000000000000000000000000000000000000000000000000000";

fn dir_of(cfg: const jc::Config&, out: u8[>..]&) { out.append(cfg.home); out.append("/audit"); }
fn path_of(cfg: const jc::Config&, session: const u8[:], out: u8[>..]&) { dir_of(cfg, out); out.push('/'); out.append(session); out.append(".jsonl"); }

// Last "hash" value in the log text, or GENESIS.
fn last_hash(text: const u8[:], out: u8[>..]&) {
    let key = "\"hash\":\"";
    var at = -1; var i = 0;
    loop { let f = find(text[i..text.len], key); guard f >= 0 else { break; } at = i + f; i = at + 1; }
    if at >= 0 && at + key.len + 64 <= text.len { out.append(text[at + key.len..at + key.len + 64]); }
    else { out.append(GENESIS); }
}

// Builds the canonical line (without hash) for one record.
fn canonical(ts: i64, tool: const u8[:], in_hex: const u8[:], out_hex: const u8[:], is_error: bool, prev: const u8[:], out: u8[>..]&) {
    out.push('{');
    json::format_key(out, "ts"); json::format_int(out, ts); out.push(',');
    json::format_key(out, "tool"); json::format_string(out, tool); out.push(',');
    json::format_key(out, "input_sha256"); json::format_string(out, in_hex); out.push(',');
    json::format_key(out, "output_sha256"); json::format_string(out, out_hex); out.push(',');
    json::format_key(out, "is_error"); json::format_bool(out, is_error); out.push(',');
    json::format_key(out, "prev"); json::format_string(out, prev);
    out.push('}');
}

// Appends one record for a finished tool call. Silently does nothing without SHA-256 (no OpenSSL 3.5).
fn record(cfg: const jc::Config&, tool: const u8[:], input: const u8[:], output: const u8[:], is_error: bool) {
    guard cfg.session_id.len > 0 && pq::available() else { return; }
    var d: u8[>..] = []; dir_of(cfg, d);
    ::make_dir(cfg.home); ::make_dir(d);
    var p:    u8[>..] = []; path_of(cfg, cfg.session_id, p);
    var text: u8[>..] = []; ::read_file(p, text);
    var prev: u8[>..] = []; last_hash(text, prev);
    var ih:   u8[>..] = []; var oh: u8[>..] = [];
    guard pq::sha256_hex(input, ih) && pq::sha256_hex(output, oh) else { return; }
    var line: u8[>..] = [];
    canonical(::time_ns() / 1000000, tool, ih, oh, is_error, prev, line);
    var h: u8[>..] = []; pq::sha256_hex(str(prev, line), h);
    line.pop();   // drop '}' and add the hash member
    line.append(",\"hash\":\""); line.append(h); line.append("\"}\n");
    ::append_file(p, line);
    pq::sign_file(cfg, h, str(p, ".head.sig"));
}

// Recomputes the chain. Appends a report to out. Returns true when intact.
fn verify_text(cfg: const jc::Config&, text: const u8[:], sig_path: const u8[:], out: u8[>..]&) -> bool {
    var prev: u8[>..] = []; prev.append(GENESIS);
    var n = 0;
    for line in split(text, '\n') {
        guard line.len > 0;
        n++;
        let hk = ",\"hash\":\"";
        let at = find(line, hk);
        guard at > 0 && line.len == at + hk.len + 64 + 2 else { out.append(str("broken at line ", n, ": malformed record\n")); return false; }
        let stored = line[at + hk.len..at + hk.len + 64];
        let canon = str(line[0..at], "}");
        // prev member must match the previous hash
        var r = json::reader(canon); var sc: u8[>..] = []; var pv: u8[>..] = [];
        json::each_member(r) { k => if k == "prev" { pv.append(json::read_string(r, sc)); } else { json::skip(r); } };
        guard json::finish(r) else { out.append(str("broken at line ", n, ": invalid JSON\n")); return false; }
        guard pv == prev else { out.append(str("broken at line ", n, ": prev does not match the previous hash (line removed or reordered)\n")); return false; }
        var h: u8[>..] = []; pq::sha256_hex(str(prev, canon), h);
        guard h == stored else { out.append(str("broken at line ", n, ": hash mismatch (record modified)\n")); return false; }
        prev.clear(); prev.append(h);
    }
    out.append(str(n, " records, chain intact, head ", prev[0..16], "\n"));
    var sig: u8[>..] = [];
    if n > 0 && ::read_file(sig_path, sig) {
        let v = pq::verify(cfg, prev, sig);
        if v == 0 { out.append("head signature: BAD (log truncated or re-hashed)\n"); return false; }
        out.append(if v == 1 { "head signature: valid (ML-DSA-65)\n" } else { "head signature: present, no public key to check\n" });
    } else if n > 0 { out.append("head signature: none (no keys)\n"); }
    return true;
}

fn verify(cfg: const jc::Config&, session: const u8[:], out: u8[>..]&) -> bool {
    guard pq::available() else { out.append("audit verify needs SHA-256 from OpenSSL >= 3.5\n"); return false; }
    var p:    u8[>..] = []; path_of(cfg, session, p);
    var text: u8[>..] = [];
    guard ::read_file(p, text) else { out.append(str("no audit log for session ", session, " (", p, ")\n")); return false; }
    return verify_text(cfg, text, str(p, ".head.sig"), out);
}

// Last n records, one short line each.
fn tail(cfg: const jc::Config&, session: const u8[:], n: i64, out: u8[>..]&) {
    var p:    u8[>..] = []; path_of(cfg, session, p);
    var text: u8[>..] = [];
    guard ::read_file(p, text) else { out.append(str("no audit log yet for session ", session, "\n")); return; }
    let lines = split(text, '\n');
    var count = 0; for l in lines { if l.len > 0 { count++; } }
    var i = 0;
    for l in lines {
        guard l.len > 0;
        i++;
        guard i > count - n;
        var r = json::reader(l); var sc: u8[>..] = [];
        var ts: i64 = 0; var tool: u8[>..] = []; var err = false; var h: u8[>..] = [];
        json::each_member(r) { k =>
            if k == "ts" { ts = json::read_int(r); }
            else if k == "tool" { tool.append(json::read_string(r, sc)); }
            else if k == "is_error" { err = json::read_bool(r); }
            else if k == "hash" { h.append(json::read_string(r, sc)); }
            else { json::skip(r); }
        };
        out.append(str("#", i, " ", ts, " ", tool, if err { " ERROR" } else { "" }, " ", h[0..min(16, h.len)], "\n"));
    }
    out.append(str(count, " records in ", p, "\n"));
}
