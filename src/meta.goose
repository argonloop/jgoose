// What a session started from and what it cost: <home>/sessions/<id>.meta (JSON). Used by replay, background jobs
// and the injection guard. Never holds prompts or answers.
namespace meta;
import std;
import os;
import json;
import src.types;
import src.sys;

struct M { head: u8[..64] = "", dirty: bool = false, cwd: u8[..1024] = "", model: u8[..160] = "", until: u8[..2048] = "",
           cost: f64 = 0.0, secs: f64 = 0.0, taint: u8[..256] = "" }

var cur:       M       = M {};
var sid:       u8[>..] = [];   // session cur belongs to
var base_cost: f64     = 0.0;  // cost of this session before this process
var base_secs: f64     = 0.0;
var t0:        f64     = 0.0;

fn path_of(cfg: const jc::Config&, id: const u8[:], out: u8[>..]&) { out.append(str(cfg.home, "/sessions/", id, ".meta")); }

fn put<D>(dst: D&, s: const u8[:], cap: i64) { dst.clear(); if s.len <= cap { dst.append(s); } }

fn load(cfg: const jc::Config&, id: const u8[:], m: M&) -> bool {
    var p: u8[>..] = []; path_of(cfg, id, p);
    var t: u8[>..] = [];
    guard ::read_file(p, t) else { return false; }
    var r = json::reader(t); var sc: u8[>..] = [];
    json::each_member(r) { k =>
        sc.clear();
        if k == "head" { put(m.head, json::read_string(r, sc), 64); }
        else if k == "dirty" { m.dirty = json::read_bool(r); }
        else if k == "cwd" { put(m.cwd, json::read_string(r, sc), 1024); }
        else if k == "model" { put(m.model, json::read_string(r, sc), 160); }
        else if k == "until" { put(m.until, json::read_string(r, sc), 2048); }
        else if k == "cost_usd" { m.cost = json::read_number(r); }
        else if k == "seconds" { m.secs = json::read_number(r); }
        else if k == "untrusted" { put(m.taint, json::read_string(r, sc), 256); }
        else { json::skip(r); }
    };
    return json::finish(r);
}

fn save(cfg: const jc::Config&) {
    guard sid.len > 0 else { return; }
    var o: u8[>..] = []; o.push('{');
    json::format_key(o, "head"); json::format_string(o, cur.head); o.push(',');
    json::format_key(o, "dirty"); json::format_bool(o, cur.dirty); o.push(',');
    json::format_key(o, "cwd"); json::format_string(o, cur.cwd); o.push(',');
    json::format_key(o, "model"); json::format_string(o, cur.model); o.push(',');
    json::format_key(o, "until"); json::format_string(o, cur.until); o.push(',');
    json::format_key(o, "cost_usd"); format_flt(o, cur.cost, 6); o.push(',');
    json::format_key(o, "seconds"); format_flt(o, cur.secs, 1); o.push(',');
    json::format_key(o, "untrusted"); json::format_string(o, cur.taint); o.append("}\n");
    var p: u8[>..] = []; path_of(cfg, sid, p);
    ::write_file_atomic(p, o);
}

// Start of a turn. The first one of a session records the commit it starts from. spent = this process' cost so far.
fn begin(cfg: const jc::Config&, model: const u8[:], until: const u8[:], spent: f64) {
    if sid != cfg.session_id {
        sid.clear(); sid.append(cfg.session_id);
        cur = M {};
        if !load(cfg, sid, cur) {
            put(cur.cwd, cfg.cwd, 1024);
            var o: u8[>..] = [];
            if sys::run(str(sys::GIT, " rev-parse HEAD 2>/dev/null && ", sys::GIT, " -c core.fsmonitor=false status --porcelain 2>/dev/null | head -1"), cfg.cwd, 5000, o) == 0 {
                let h, rest, _f = split_once(o, '\n');
                put(cur.head, trim(h), 64);
                cur.dirty = trim(rest).len > 0;
            }
        }
        base_cost = cur.cost - spent; base_secs = cur.secs;
        t0 = ::time();
    } else { base_secs = cur.secs; t0 = ::time(); }
    put(cur.model, model, 160);
    put(cur.until, until, 2048);
}

fn update(cfg: const jc::Config&, spent: f64) {
    cur.cost = base_cost + spent;
    cur.secs = base_secs + (::time() - t0);
    save(cfg);
}
