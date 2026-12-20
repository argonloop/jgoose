// Earned permissions. After the same command was approved EARNED times in a row in a project, the question offers to
// always allow it there. A rule is one exact command in one directory, never a pattern.
// <home>/approvals: "<sha256 of directory + command> y|n" per answer (no command text, it may hold secrets).
// <home>/rules.jsonl: {"cwd":..,"command":..} per rule the user accepted. Tools and sandboxed commands cannot write either.
namespace rules;
import std;
import os;
import json;
import src.types;
import src.pqcrypto;

let EARNED: i64 = 5;
let KEEP:   i64 = 200000;   // bytes of approvals kept

fn file(cfg: const jc::Config&) -> u8[>..] { return str(cfg.home, "/rules.jsonl"); }
fn key(cfg: const jc::Config&, cmd: const u8[:], out: u8[>..]&) -> bool { return pq::available() && pq::sha256_hex(str(cfg.cwd, "\x00", cmd), out); }

fn note(cfg: const jc::Config&, cmd: const u8[:], yes: bool) {
    var k: u8[>..] = [];
    guard cmd.len > 0 && key(cfg, cmd, k) else { return; }
    let p = str(cfg.home, "/approvals");
    var t: u8[>..] = [];
    if ::read_file(p, t) && t.len > KEEP {
        let cut = t.len - KEEP / 2;
        let nl = find(t[cut..], "\n");
        ::write_file_atomic(p, t[cut + nl + 1..]);
    }
    ::append_file(p, str(k, if yes { " y\n" } else { " n\n" }));
}

// Approvals of this exact command here since it was last refused.
fn streak(cfg: const jc::Config&, cmd: const u8[:]) -> i64 {
    var k: u8[>..] = []; var t: u8[>..] = [];
    guard key(cfg, cmd, k) && ::read_file(str(cfg.home, "/approvals"), t) else { return 0; }
    var n: i64 = 0;
    each_split(t, '\n') { if it.len == k.len + 2 && starts_with(it, k) { if it[it.len - 1] == 'y' { n++; } else { n = 0; } } };
    return n;
}

// Calls F(cwd, command) for every rule.
fn each_rule<F>(cfg: const jc::Config&) {
    var t: u8[>..] = [];
    guard ::read_file(file(cfg), t) else { return; }
    for line in split(t, '\n') {
        guard line.len > 0;
        var r = json::reader(line); var sc: u8[>..] = []; var d: u8[>..] = []; var c: u8[>..] = [];
        json::each_member(r) { k =>
            sc.clear();
            if k == "cwd" { d.append(json::read_string(r, sc)); }
            else if k == "command" { c.append(json::read_string(r, sc)); }
            else { json::skip(r); }
        };
        if json::finish(r) && d.len > 0 && c.len > 0 { F(d, c); }
    }
}

fn has(cfg: const jc::Config&, cmd: const u8[:]) -> bool {
    var hit = false;
    each_rule(cfg) { d, c => if d == cfg.cwd && c == cmd { hit = true; } };
    return hit && cmd.len > 0;
}

fn line_of(d: const u8[:], c: const u8[:], out: u8[>..]&) {
    out.push('{'); json::format_key(out, "cwd"); json::format_string(out, d); out.push(',');
    json::format_key(out, "command"); json::format_string(out, c); out.append("}\n");
}
fn add(cfg: const jc::Config&, cmd: const u8[:]) -> bool {
    if has(cfg, cmd) { return true; }
    var l: u8[>..] = []; line_of(cfg.cwd, cmd, l);
    return ::append_file(file(cfg), l);
}

// Rules of the current project, numbered from 1.
fn list(cfg: const jc::Config&, out: u8[>..]&) {
    var n = 0;
    each_rule(cfg) { d, c => if d == cfg.cwd { n++; out.append(str(n, ". ", c, "\n")); } };
    if n == 0 { out.append(str("no rules for ", cfg.cwd, "\na command you approve ", EARNED, " times in a row can be allowed for good")); }
    else { out.append("/rules remove <n> deletes one"); }
}
fn remove(cfg: const jc::Config&, want: i64) -> bool {
    var n: i64 = 0; var hit = false; var o: u8[>..] = [];
    each_rule(cfg) { d, c =>
        var skip = false;
        if d == cfg.cwd { n++; if n == want { skip = true; hit = true; } }
        if !skip { line_of(d, c, o); }
    };
    return hit && ::write_file_atomic(file(cfg), o);
}
